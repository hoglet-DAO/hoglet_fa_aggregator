module hoglet_agg::aggregator {
    use std::error;
    use std::signer;
    use std::vector;
    use supra_framework::coin;
    use supra_framework::fungible_asset::{Self, Metadata, FungibleAsset};
    use supra_framework::object::{Self, Object};
    use supra_framework::primary_fungible_store;
    use supra_framework::supra_account;
    use supra_framework::timestamp;
    use spike_amm::flash_loan_router;
    use hoglet_agg::config;
    use hoglet_agg::types::{Self, RouteStep};
    use hoglet_agg::hoglet_adapter;
    use hoglet_agg::atmos_adapter;
    use hoglet_agg::dexlyn_clmm_adapter;

    // =========================================================================
    // COMPOSABLE FA-NATIVE CORE
    // =========================================================================

    /// Executes an exact-in multi-hop swap route passing `FungibleAsset` in memory
    /// between adapters. An adapter may use an atomic sender-store shim to bridge a
    /// DEX router entry point, but it must leave pre-existing balances unchanged.
    ///
    /// Protocol and optional integrator/referral fees are deducted once at exit
    /// (both calculated on `gross_out`), and `min_out` is enforced against the
    /// net output received by `to`.
    /// Pass `integrator_fee_bps = 0, integrator_recipient = @0x0` when unused.
    public fun execute_route_fa(
        sender: &signer,
        fa_in: FungibleAsset,
        route: vector<RouteStep>,
        min_out: u64,
        integrator_fee_bps: u64,
        integrator_recipient: address,
        deadline: u64,
        to: address,
    ): FungibleAsset {
        config::assert_not_paused();
        assert!(to != @0x0, error::invalid_argument(types::e_zero_address()));
        assert!(
            deadline >= timestamp::now_seconds(),
            error::invalid_argument(types::e_expired())
        );

        let amount_in = fungible_asset::amount(&fa_in);
        assert!(amount_in > 0, error::invalid_argument(types::e_zero_amount_in()));

        let start_addr = object::object_address(&fungible_asset::asset_metadata(&fa_in));
        let hops = vector::length(&route);
        let (out_fa, out_addr) = execute_route_raw(sender, fa_in, &route, to);

        let (net_out_fa, net_out, fee_amount, integrator_fee_amount) =
            apply_exit_fees_and_check_min(
                out_fa,
                min_out,
                integrator_fee_bps,
                integrator_recipient,
            );

        types::emit_swap_aggregated(
            signer::address_of(sender),
            to,
            start_addr,
            out_addr,
            amount_in,
            net_out,
            fee_amount,
            integrator_fee_amount,
            integrator_recipient,
            hops,
        );

        net_out_fa
    }

    /// Executes 1..`MAX_SPLITS` parallel exact-in routes from the same input FA,
    /// merging all outputs into the same output metadata before applying exit
    /// fees once and enforcing `min_out` on the combined net output.
    public fun execute_split_fa(
        sender: &signer,
        fa_in: FungibleAsset,
        split_amounts: vector<u64>,
        routes: vector<vector<RouteStep>>,
        min_out: u64,
        integrator_fee_bps: u64,
        integrator_recipient: address,
        deadline: u64,
        to: address,
    ): FungibleAsset {
        config::assert_not_paused();
        assert!(to != @0x0, error::invalid_argument(types::e_zero_address()));
        assert!(
            deadline >= timestamp::now_seconds(),
            error::invalid_argument(types::e_expired())
        );

        let total_in = fungible_asset::amount(&fa_in);
        assert!(total_in > 0, error::invalid_argument(types::e_zero_amount_in()));

        let num_splits = vector::length(&routes);
        assert!(num_splits > 0, error::invalid_argument(types::e_empty_splits()));
        assert!(num_splits <= types::max_splits(), error::invalid_argument(types::e_too_many_splits()));
        assert!(
            vector::length(&split_amounts) == num_splits,
            error::invalid_argument(types::e_split_amounts_mismatch())
        );

        // Sum in u128 to prevent u64 overflow and ensure every split is non-zero.
        let sum: u128 = 0;
        let k = 0;
        while (k < num_splits) {
            let amt = *vector::borrow(&split_amounts, k);
            assert!(amt > 0, error::invalid_argument(types::e_zero_amount_in()));
            sum = sum + (amt as u128);
            k = k + 1;
        };
        assert!(sum == (total_in as u128), error::invalid_argument(types::e_split_sum_mismatch()));

        let start_addr = object::object_address(&fungible_asset::asset_metadata(&fa_in));
        let remaining_in = fa_in;

        // Execute split 0 first to anchor the merged output asset and metadata.
        let first_amt = *vector::borrow(&split_amounts, 0);
        let first_in = fungible_asset::extract(&mut remaining_in, first_amt);
        let first_route = vector::borrow(&routes, 0);
        let (merged_out, expected_out_addr) = execute_route_raw(sender, first_in, first_route, to);

        let i = 1;
        while (i < num_splits) {
            let split_amt = *vector::borrow(&split_amounts, i);
            let split_in = fungible_asset::extract(&mut remaining_in, split_amt);
            let route = vector::borrow(&routes, i);
            let (split_out, out_addr) = execute_route_raw(sender, split_in, route, to);
            assert!(
                out_addr == expected_out_addr,
                error::invalid_argument(types::e_split_output_token_mismatch())
            );
            fungible_asset::merge(&mut merged_out, split_out);
            i = i + 1;
        };

        fungible_asset::destroy_zero(remaining_in);

        let (net_out_fa, net_out, fee_amount, integrator_fee_amount) =
            apply_exit_fees_and_check_min(
                merged_out,
                min_out,
                integrator_fee_bps,
                integrator_recipient,
            );

        types::emit_swap_split_aggregated(
            signer::address_of(sender),
            to,
            start_addr,
            expected_out_addr,
            total_in,
            net_out,
            fee_amount,
            integrator_fee_amount,
            integrator_recipient,
            num_splits,
        );

        net_out_fa
    }

    // =========================================================================
    // SINGLE-PATH ENTRY FUNCTIONS (FA-NATIVE & COIN BOUNDARIES)
    //
    // Supra Move entry functions cannot accept custom struct vectors, so routes
    // are passed as 3 minimal parallel vectors: `(dex_ids, pools, token_outs)`.
    // CLMM direction (`a2b`) and price bounds are derived on-chain inside the adapter.
    // =========================================================================

    /// Entry point for pure FA -> FA exact-in multi-hop swaps.
    public entry fun swap_exact_in(
        sender: &signer,
        amount_in: u64,
        min_out: u64,
        token_in: address,
        dex_ids: vector<u8>,
        pools: vector<address>,
        token_outs: vector<address>,
        integrator_fee_bps: u64,
        integrator_recipient: address,
        deadline: u64,
        to: address,
    ) {
        let in_meta: Object<Metadata> = object::address_to_object<Metadata>(token_in);
        let fa_in = primary_fungible_store::withdraw(sender, in_meta, amount_in);
        let route = build_route(token_in, dex_ids, pools, token_outs);
        let fa_out = execute_route_fa(
            sender, fa_in, route, min_out, integrator_fee_bps, integrator_recipient, deadline, to,
        );
        deposit_fa(to, fa_out);
    }

    /// Entry point for Coin<CoinIn> -> FA swaps (single wrap on entry).
    public entry fun swap_exact_coin_in<CoinIn>(
        sender: &signer,
        amount_in: u64,
        min_out: u64,
        dex_ids: vector<u8>,
        pools: vector<address>,
        token_outs: vector<address>,
        integrator_fee_bps: u64,
        integrator_recipient: address,
        deadline: u64,
        to: address,
    ) {
        let coin_in = coin::withdraw<CoinIn>(sender, amount_in);
        let fa_in = flash_loan_router::coin_to_native_fa<CoinIn>(coin_in);
        let token_in = object::object_address(&fungible_asset::asset_metadata(&fa_in));
        let route = build_route(token_in, dex_ids, pools, token_outs);
        let fa_out = execute_route_fa(
            sender, fa_in, route, min_out, integrator_fee_bps, integrator_recipient, deadline, to,
        );
        deposit_fa(to, fa_out);
    }

    /// Entry point for FA -> Coin<CoinOut> swaps (single unwrap on exit).
    public entry fun swap_exact_in_to_coin<CoinOut>(
        sender: &signer,
        amount_in: u64,
        min_out: u64,
        token_in: address,
        dex_ids: vector<u8>,
        pools: vector<address>,
        token_outs: vector<address>,
        integrator_fee_bps: u64,
        integrator_recipient: address,
        deadline: u64,
        to: address,
    ) {
        let in_meta: Object<Metadata> = object::address_to_object<Metadata>(token_in);
        let fa_in = primary_fungible_store::withdraw(sender, in_meta, amount_in);
        let route = build_route(token_in, dex_ids, pools, token_outs);
        let fa_out = execute_route_fa(
            sender, fa_in, route, min_out, integrator_fee_bps, integrator_recipient, deadline, to,
        );
        let coin_out = flash_loan_router::native_fa_to_coin<CoinOut>(fa_out);
        supra_account::deposit_coins(to, coin_out);
    }

    /// Entry point for Coin<CoinIn> -> Coin<CoinOut> swaps (wrap on entry, unwrap on exit).
    public entry fun swap_exact_coin_for_coin<CoinIn, CoinOut>(
        sender: &signer,
        amount_in: u64,
        min_out: u64,
        dex_ids: vector<u8>,
        pools: vector<address>,
        token_outs: vector<address>,
        integrator_fee_bps: u64,
        integrator_recipient: address,
        deadline: u64,
        to: address,
    ) {
        let coin_in = coin::withdraw<CoinIn>(sender, amount_in);
        let fa_in = flash_loan_router::coin_to_native_fa<CoinIn>(coin_in);
        let token_in = object::object_address(&fungible_asset::asset_metadata(&fa_in));
        let route = build_route(token_in, dex_ids, pools, token_outs);
        let fa_out = execute_route_fa(
            sender, fa_in, route, min_out, integrator_fee_bps, integrator_recipient, deadline, to,
        );
        let coin_out = flash_loan_router::native_fa_to_coin<CoinOut>(fa_out);
        supra_account::deposit_coins(to, coin_out);
    }

    // =========================================================================
    // SPLIT-ROUTE ENTRY FUNCTIONS (2-3 PARALLEL PATHS)
    // =========================================================================

    /// Entry point for pure FA -> FA split swaps across parallel routes.
    public entry fun swap_exact_in_split(
        sender: &signer,
        min_out: u64,
        token_in: address,
        split_amounts: vector<u64>,
        dex_ids: vector<vector<u8>>,
        pools: vector<vector<address>>,
        token_outs: vector<vector<address>>,
        integrator_fee_bps: u64,
        integrator_recipient: address,
        deadline: u64,
        to: address,
    ) {
        let in_meta: Object<Metadata> = object::address_to_object<Metadata>(token_in);
        let fa_in = primary_fungible_store::withdraw(sender, in_meta, sum_split_amounts(&split_amounts));
        let routes = build_routes(token_in, dex_ids, pools, token_outs);
        let fa_out = execute_split_fa(
            sender,
            fa_in,
            split_amounts,
            routes,
            min_out,
            integrator_fee_bps,
            integrator_recipient,
            deadline,
            to,
        );
        deposit_fa(to, fa_out);
    }

    /// Entry point for Coin<CoinIn> -> FA split swaps (single wrap on entry).
    public entry fun swap_exact_coin_in_split<CoinIn>(
        sender: &signer,
        min_out: u64,
        split_amounts: vector<u64>,
        dex_ids: vector<vector<u8>>,
        pools: vector<vector<address>>,
        token_outs: vector<vector<address>>,
        integrator_fee_bps: u64,
        integrator_recipient: address,
        deadline: u64,
        to: address,
    ) {
        let coin_in = coin::withdraw<CoinIn>(sender, sum_split_amounts(&split_amounts));
        let fa_in = flash_loan_router::coin_to_native_fa<CoinIn>(coin_in);
        let token_in = object::object_address(&fungible_asset::asset_metadata(&fa_in));
        let routes = build_routes(token_in, dex_ids, pools, token_outs);
        let fa_out = execute_split_fa(
            sender,
            fa_in,
            split_amounts,
            routes,
            min_out,
            integrator_fee_bps,
            integrator_recipient,
            deadline,
            to,
        );
        deposit_fa(to, fa_out);
    }

    /// Entry point for FA -> Coin<CoinOut> split swaps (single unwrap on exit).
    public entry fun swap_exact_in_to_coin_split<CoinOut>(
        sender: &signer,
        min_out: u64,
        token_in: address,
        split_amounts: vector<u64>,
        dex_ids: vector<vector<u8>>,
        pools: vector<vector<address>>,
        token_outs: vector<vector<address>>,
        integrator_fee_bps: u64,
        integrator_recipient: address,
        deadline: u64,
        to: address,
    ) {
        let in_meta: Object<Metadata> = object::address_to_object<Metadata>(token_in);
        let fa_in = primary_fungible_store::withdraw(sender, in_meta, sum_split_amounts(&split_amounts));
        let routes = build_routes(token_in, dex_ids, pools, token_outs);
        let fa_out = execute_split_fa(
            sender,
            fa_in,
            split_amounts,
            routes,
            min_out,
            integrator_fee_bps,
            integrator_recipient,
            deadline,
            to,
        );
        let coin_out = flash_loan_router::native_fa_to_coin<CoinOut>(fa_out);
        supra_account::deposit_coins(to, coin_out);
    }

    /// Entry point for Coin<CoinIn> -> Coin<CoinOut> split swaps (wrap on entry, unwrap on exit).
    public entry fun swap_exact_coin_for_coin_split<CoinIn, CoinOut>(
        sender: &signer,
        min_out: u64,
        split_amounts: vector<u64>,
        dex_ids: vector<vector<u8>>,
        pools: vector<vector<address>>,
        token_outs: vector<vector<address>>,
        integrator_fee_bps: u64,
        integrator_recipient: address,
        deadline: u64,
        to: address,
    ) {
        let coin_in = coin::withdraw<CoinIn>(sender, sum_split_amounts(&split_amounts));
        let fa_in = flash_loan_router::coin_to_native_fa<CoinIn>(coin_in);
        let token_in = object::object_address(&fungible_asset::asset_metadata(&fa_in));
        let routes = build_routes(token_in, dex_ids, pools, token_outs);
        let fa_out = execute_split_fa(
            sender,
            fa_in,
            split_amounts,
            routes,
            min_out,
            integrator_fee_bps,
            integrator_recipient,
            deadline,
            to,
        );
        let coin_out = flash_loan_router::native_fa_to_coin<CoinOut>(fa_out);
        supra_account::deposit_coins(to, coin_out);
    }

    // =========================================================================
    // INTERNAL HELPERS
    // =========================================================================

    fun execute_route_raw(
        sender: &signer,
        fa_in: FungibleAsset,
        route: &vector<RouteStep>,
        to: address,
    ): (FungibleAsset, address) {
        let hops = vector::length(route);
        assert!(hops > 0, error::invalid_argument(types::e_empty_route()));
        assert!(hops <= types::max_hops(), error::invalid_argument(types::e_too_many_hops()));

        let start_meta = fungible_asset::asset_metadata(&fa_in);
        let expected_in = object::object_address(&start_meta);

        let current_fa = fa_in;
        let i = 0;
        while (i < hops) {
            let step = vector::borrow(route, i);
            let dex_id = types::dex_id(step);
            let step_in = types::token_in(step);
            let step_out = types::token_out(step);

            config::assert_dex_enabled(dex_id);
            assert!(step_in == expected_in, error::invalid_argument(types::e_invalid_route_link()));
            assert!(step_out != step_in, error::invalid_argument(types::e_identical_tokens()));

            let next_fa = dispatch_hop(sender, current_fa, step, to);
            assert!(
                fungible_asset::amount(&next_fa) > 0,
                error::invalid_state(types::e_zero_hop_output())
            );

            let actual_out = object::object_address(&fungible_asset::asset_metadata(&next_fa));
            assert!(
                actual_out == step_out,
                error::invalid_state(types::e_output_metadata_mismatch())
            );

            expected_in = step_out;
            current_fa = next_fa;
            i = i + 1;
        };

        (current_fa, expected_in)
    }

    fun apply_exit_fees_and_check_min(
        out_fa: FungibleAsset,
        min_out: u64,
        integrator_fee_bps: u64,
        integrator_recipient: address,
    ): (FungibleAsset, u64, u64, u64) {
        let gross_out = fungible_asset::amount(&out_fa);
        let (protocol_fee, protocol_recipient) = config::compute_fee(gross_out);
        let integrator_fee = config::compute_integrator_fee(
            gross_out,
            integrator_fee_bps,
            integrator_recipient,
        );

        if (protocol_fee > 0) {
            let fee_fa = fungible_asset::extract(&mut out_fa, protocol_fee);
            deposit_fa(protocol_recipient, fee_fa);
        };
        if (integrator_fee > 0) {
            let int_fee_fa = fungible_asset::extract(&mut out_fa, integrator_fee);
            deposit_fa(integrator_recipient, int_fee_fa);
        };

        let net_out = fungible_asset::amount(&out_fa);
        assert!(net_out >= min_out, error::invalid_state(types::e_slippage_exceeded()));
        (out_fa, net_out, protocol_fee, integrator_fee)
    }

    fun sum_split_amounts(split_amounts: &vector<u64>): u64 {
        let total = 0;
        let i = 0;
        let len = vector::length(split_amounts);
        while (i < len) {
            total = total + *vector::borrow(split_amounts, i);
            i = i + 1;
        };
        total
    }

    fun build_route(
        start_token_in: address,
        dex_ids: vector<u8>,
        pools: vector<address>,
        token_outs: vector<address>,
    ): vector<RouteStep> {
        let len = vector::length(&dex_ids);
        assert!(
            len == vector::length(&pools) && len == vector::length(&token_outs),
            error::invalid_argument(types::e_route_arrays_mismatch())
        );

        let route = vector::empty<RouteStep>();
        let current_in = start_token_in;
        let i = 0;
        while (i < len) {
            let out_addr = *vector::borrow(&token_outs, i);
            vector::push_back(
                &mut route,
                types::new_route_step(
                    *vector::borrow(&dex_ids, i),
                    *vector::borrow(&pools, i),
                    current_in,
                    out_addr,
                ),
            );
            current_in = out_addr;
            i = i + 1;
        };

        route
    }

    fun build_routes(
        start_token_in: address,
        dex_ids_list: vector<vector<u8>>,
        pools_list: vector<vector<address>>,
        token_outs_list: vector<vector<address>>,
    ): vector<vector<RouteStep>> {
        let num_splits = vector::length(&dex_ids_list);
        assert!(
            num_splits == vector::length(&pools_list)
                && num_splits == vector::length(&token_outs_list),
            error::invalid_argument(types::e_route_arrays_mismatch())
        );

        let routes = vector::empty<vector<RouteStep>>();
        let i = 0;
        while (i < num_splits) {
            let d = vector::pop_back(&mut dex_ids_list);
            let p = vector::pop_back(&mut pools_list);
            let o = vector::pop_back(&mut token_outs_list);
            vector::push_back(&mut routes, build_route(start_token_in, d, p, o));
            i = i + 1;
        };
        vector::reverse(&mut routes);
        routes
    }

    fun dispatch_hop(
        sender: &signer,
        fa_in: FungibleAsset,
        step: &RouteStep,
        to: address,
    ): FungibleAsset {
        let dex_id = types::dex_id(step);
        let pool_addr = types::pool(step);
        let token_out = types::token_out(step);

        if (dex_id == types::dex_hoglet()) {
            hoglet_adapter::swap_fa(sender, fa_in, token_out, to)
        } else if (dex_id == types::dex_atmos_stable()) {
            atmos_adapter::swap_fa_stable(sender, fa_in, pool_addr, token_out)
        } else if (dex_id == types::dex_atmos_weighted()) {
            atmos_adapter::swap_fa_weighted(sender, fa_in, pool_addr, token_out)
        } else if (dex_id == types::dex_dexlyn_clmm()) {
            dexlyn_clmm_adapter::swap_fa(sender, fa_in, pool_addr, token_out)
        } else {
            abort error::invalid_argument(types::e_unknown_dex())
        }
    }

    fun deposit_fa(recipient: address, asset: FungibleAsset) {
        let metadata = fungible_asset::asset_metadata(&asset);
        if (!primary_fungible_store::primary_store_exists(recipient, metadata)) {
            primary_fungible_store::create_primary_store(recipient, metadata);
        };
        primary_fungible_store::deposit(recipient, asset);
    }
}
