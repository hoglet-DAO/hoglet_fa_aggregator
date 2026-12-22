module hoglet_agg::hoglet_adapter {
    use std::error;
    use std::option;
    use std::signer;
    use std::vector;
    use supra_framework::coin;
    use supra_framework::fungible_asset::{Self, Metadata, FungibleAsset};
    use supra_framework::object::{Self, Object};
    use supra_framework::primary_fungible_store;
    use supra_framework::supra_coin::SupraCoin;
    use supra_framework::timestamp;
    use spike_amm::amm_router;
    use spike_amm::coin_wrapper;
    use spike_amm::flash_loan_router;
    use hoglet_agg::types;

    /// Executes a single-hop exact-in FA swap through Hoglet AMM.
    ///
    /// Supported representations:
    /// - Native SUPRA FA (the paired metadata of `SupraCoin`) on either side.
    /// - Pure native FAs (neither Hoglet internal wrappers nor paired Coin metadata).
    ///
    /// Hoglet pools list pure native FAs or its internal wrappers, and wrapping an
    /// arbitrary `Coin<X>` is friend-only, so internal wrappers and non-SUPRA paired
    /// Coin metadata are rejected instead of leaking into the route.
    public fun swap_fa(
        sender: &signer,
        fa_in: FungibleAsset,
        token_out: address,
        to: address,
    ): FungibleAsset {
        let in_meta = fungible_asset::asset_metadata(&fa_in);
        let in_is_supra = is_supra_fa(in_meta);
        let out_meta: Object<Metadata> = object::address_to_object<Metadata>(token_out);
        let out_is_supra = is_supra_fa(out_meta);

        if (in_is_supra && !out_is_supra) {
            assert_pure_native_fa(out_meta);
            swap_supra_fa_to_fa(sender, fa_in, out_meta)
        } else if (!in_is_supra && out_is_supra) {
            assert_pure_native_fa(in_meta);
            swap_fa_to_supra_fa(sender, fa_in, token_out)
        } else if (!in_is_supra && !out_is_supra) {
            assert_pure_native_fa(in_meta);
            assert_pure_native_fa(out_meta);
            // `amm_router::swap` is the composable in-memory path; it does not check
            // `is_wrapper` internally, so the representation checks above guard it.
            amm_router::swap(sender, fa_in, out_meta, to)
        } else {
            abort error::invalid_argument(types::e_identical_tokens())
        }
    }

    fun swap_supra_fa_to_fa(
        sender: &signer,
        fa_in: FungibleAsset,
        out_meta: Object<Metadata>,
    ): FungibleAsset {
        let sender_addr = signer::address_of(sender);
        let amount_in = fungible_asset::amount(&fa_in);
        let in_addr = object::object_address(&fungible_asset::asset_metadata(&fa_in));
        let out_addr = object::object_address(&out_meta);

        // Convert paired SUPRA FA -> Coin<SupraCoin>, then let the router entry
        // wrap it into BWSUP internally. Routing through the entry also keeps any
        // pre-existing BWSUP balance untouched: the wrapper deposit/withdraw pair
        // nets to the old balance while the coin deposit is consumed exactly once.
        let coin_in = flash_loan_router::native_fa_to_coin<SupraCoin>(fa_in);
        if (!coin::is_account_registered<SupraCoin>(sender_addr)) {
            coin::register<SupraCoin>(sender);
        };
        coin::deposit(sender_addr, coin_in);

        let bal_before = primary_fungible_store::balance(sender_addr, out_meta);
        amm_router::swap_exact_coin_for_tokens_beta<SupraCoin>(
            sender,
            amount_in,
            0, // min_out enforced globally by aggregator
            make_path(in_addr, out_addr),
            sender_addr,
            timestamp::now_seconds(),
        );

        let bal_after = primary_fungible_store::balance(sender_addr, out_meta);
        assert!(bal_after > bal_before, error::invalid_state(types::e_zero_hop_output()));
        primary_fungible_store::withdraw(sender, out_meta, bal_after - bal_before)
    }

    fun swap_fa_to_supra_fa(
        sender: &signer,
        fa_in: FungibleAsset,
        out_addr: address,
    ): FungibleAsset {
        let sender_addr = signer::address_of(sender);
        let in_meta = fungible_asset::asset_metadata(&fa_in);
        let in_addr = object::object_address(&in_meta);

        if (!coin::is_account_registered<SupraCoin>(sender_addr)) {
            coin::register<SupraCoin>(sender);
        };
        let supra_before = coin::balance<SupraCoin>(sender_addr);

        let in_before = primary_fungible_store::balance(sender_addr, in_meta);
        primary_fungible_store::deposit(sender_addr, fa_in);
        let in_after = primary_fungible_store::balance(sender_addr, in_meta);
        assert!(in_after > in_before, error::invalid_argument(types::e_zero_amount_in()));
        let actual_in = in_after - in_before;

        let path = make_path(in_addr, out_addr);
        amm_router::swap_exact_tokens_for_supra(
            sender,
            actual_in,
            0, // min_out enforced globally by aggregator
            path,
            sender_addr,
            timestamp::now_seconds(),
        );

        let supra_after = coin::balance<SupraCoin>(sender_addr);
        assert!(supra_after > supra_before, error::invalid_state(types::e_zero_hop_output()));
        let coin_out = coin::withdraw<SupraCoin>(sender, supra_after - supra_before);
        flash_loan_router::coin_to_native_fa<SupraCoin>(coin_out)
    }

    fun assert_pure_native_fa(meta: Object<Metadata>) {
        assert!(
            !coin_wrapper::is_wrapper(meta),
            error::invalid_argument(types::e_internal_wrapper_forbidden())
        );
        let paired = coin::paired_coin(meta);
        assert!(
            option::is_none(&paired),
            error::invalid_argument(types::e_unsupported_hoglet_token())
        );
    }

    fun is_supra_fa(meta: Object<Metadata>): bool {
        let paired_opt = coin::paired_metadata<SupraCoin>();
        if (option::is_some(&paired_opt)) {
            let paired = option::destroy_some(paired_opt);
            meta == paired
        } else {
            false
        }
    }

    fun make_path(a: address, b: address): vector<address> {
        let p = vector::empty<address>();
        vector::push_back(&mut p, a);
        vector::push_back(&mut p, b);
        p
    }
}
