module hoglet_agg::types {
    use supra_framework::event;

    // =========================================================================
    // CONSTANTS
    // =========================================================================

    const MAX_HOPS: u64 = 3;
    const MAX_SPLITS: u64 = 3;

    // DEX IDs (supWARs intentionally excluded)
    const DEX_HOGLET: u8 = 1;
    const DEX_ATMOS_STABLE: u8 = 2;
    const DEX_ATMOS_WEIGHTED: u8 = 3;
    const DEX_DEXLYN_CLMM: u8 = 4;

    // =========================================================================
    // ERROR CODES
    // =========================================================================

    const E_EXPIRED: u64 = 1;
    const E_ZERO_AMOUNT_IN: u64 = 2;
    const E_EMPTY_ROUTE: u64 = 3;
    const E_TOO_MANY_HOPS: u64 = 4;
    const E_UNKNOWN_DEX: u64 = 5;
    const E_INVALID_ROUTE_LINK: u64 = 6;
    const E_ZERO_HOP_OUTPUT: u64 = 7;
    const E_SLIPPAGE_EXCEEDED: u64 = 8;
    const E_OUTPUT_METADATA_MISMATCH: u64 = 9;
    const E_INVALID_CLMM_POOL_ASSETS: u64 = 10;
    const E_INSUFFICIENT_CLMM_PAY_INPUT: u64 = 11;
    const E_DEX_NOT_ENABLED: u64 = 12;
    const E_ROUTE_ARRAYS_MISMATCH: u64 = 13;
    const E_NOT_ADMIN: u64 = 14;
    const E_NOT_PENDING_ADMIN: u64 = 15;
    const E_FEE_TOO_HIGH: u64 = 16;
    const E_ZERO_ADDRESS: u64 = 17;
    const E_PAUSED: u64 = 18;
    const E_DEX_DISABLED: u64 = 19;
    const E_INTERNAL_WRAPPER_FORBIDDEN: u64 = 20;
    const E_EMPTY_SPLITS: u64 = 21;
    const E_TOO_MANY_SPLITS: u64 = 22;
    const E_SPLIT_AMOUNTS_MISMATCH: u64 = 23;
    const E_SPLIT_SUM_MISMATCH: u64 = 24;
    const E_SPLIT_OUTPUT_TOKEN_MISMATCH: u64 = 25;
    const E_IDENTICAL_TOKENS: u64 = 26;
    const E_UNSUPPORTED_HOGLET_TOKEN: u64 = 27;

    // =========================================================================
    // ROUTE MODEL
    // =========================================================================

    /// Minimal single hop executed inside the FA-native aggregator pipeline.
    /// CLMM direction (`a2b`) and price bounds are derived on-chain inside the adapter.
    struct RouteStep has copy, drop, store {
        dex_id: u8,
        pool: address,
        token_in: address,
        token_out: address,
    }

    // =========================================================================
    // EVENTS
    // =========================================================================

    #[event]
    struct SwapAggregated has drop, store {
        sender: address,
        recipient: address,
        token_in: address,
        token_out: address,
        amount_in: u64,
        amount_out: u64,
        fee_amount: u64,
        integrator_fee_amount: u64,
        integrator_recipient: address,
        hops: u64,
    }

    #[event]
    struct SwapSplitAggregated has drop, store {
        sender: address,
        recipient: address,
        token_in: address,
        token_out: address,
        amount_in: u64,
        amount_out: u64,
        fee_amount: u64,
        integrator_fee_amount: u64,
        integrator_recipient: address,
        splits: u64,
    }

    // =========================================================================
    // CONSTRUCTORS & ACCESSORS
    // =========================================================================

    public fun new_route_step(
        dex_id: u8,
        pool: address,
        token_in: address,
        token_out: address,
    ): RouteStep {
        RouteStep {
            dex_id,
            pool,
            token_in,
            token_out,
        }
    }

    public fun dex_id(step: &RouteStep): u8 { step.dex_id }
    public fun pool(step: &RouteStep): address { step.pool }
    public fun token_in(step: &RouteStep): address { step.token_in }
    public fun token_out(step: &RouteStep): address { step.token_out }

    // Constant getters
    public fun max_hops(): u64 { MAX_HOPS }
    public fun max_splits(): u64 { MAX_SPLITS }
    public fun dex_hoglet(): u8 { DEX_HOGLET }
    public fun dex_atmos_stable(): u8 { DEX_ATMOS_STABLE }
    public fun dex_atmos_weighted(): u8 { DEX_ATMOS_WEIGHTED }
    public fun dex_dexlyn_clmm(): u8 { DEX_DEXLYN_CLMM }

    // Error getters
    public fun e_expired(): u64 { E_EXPIRED }
    public fun e_zero_amount_in(): u64 { E_ZERO_AMOUNT_IN }
    public fun e_empty_route(): u64 { E_EMPTY_ROUTE }
    public fun e_too_many_hops(): u64 { E_TOO_MANY_HOPS }
    public fun e_unknown_dex(): u64 { E_UNKNOWN_DEX }
    public fun e_invalid_route_link(): u64 { E_INVALID_ROUTE_LINK }
    public fun e_zero_hop_output(): u64 { E_ZERO_HOP_OUTPUT }
    public fun e_slippage_exceeded(): u64 { E_SLIPPAGE_EXCEEDED }
    public fun e_output_metadata_mismatch(): u64 { E_OUTPUT_METADATA_MISMATCH }
    public fun e_invalid_clmm_pool_assets(): u64 { E_INVALID_CLMM_POOL_ASSETS }
    public fun e_insufficient_clmm_pay_input(): u64 { E_INSUFFICIENT_CLMM_PAY_INPUT }
    public fun e_dex_not_enabled(): u64 { E_DEX_NOT_ENABLED }
    public fun e_route_arrays_mismatch(): u64 { E_ROUTE_ARRAYS_MISMATCH }
    public fun e_not_admin(): u64 { E_NOT_ADMIN }
    public fun e_not_pending_admin(): u64 { E_NOT_PENDING_ADMIN }
    public fun e_fee_too_high(): u64 { E_FEE_TOO_HIGH }
    public fun e_zero_address(): u64 { E_ZERO_ADDRESS }
    public fun e_paused(): u64 { E_PAUSED }
    public fun e_dex_disabled(): u64 { E_DEX_DISABLED }
    public fun e_internal_wrapper_forbidden(): u64 { E_INTERNAL_WRAPPER_FORBIDDEN }
    public fun e_empty_splits(): u64 { E_EMPTY_SPLITS }
    public fun e_too_many_splits(): u64 { E_TOO_MANY_SPLITS }
    public fun e_split_amounts_mismatch(): u64 { E_SPLIT_AMOUNTS_MISMATCH }
    public fun e_split_sum_mismatch(): u64 { E_SPLIT_SUM_MISMATCH }
    public fun e_split_output_token_mismatch(): u64 { E_SPLIT_OUTPUT_TOKEN_MISMATCH }
    public fun e_identical_tokens(): u64 { E_IDENTICAL_TOKENS }
    public fun e_unsupported_hoglet_token(): u64 { E_UNSUPPORTED_HOGLET_TOKEN }

    public fun emit_swap_aggregated(
        sender: address,
        recipient: address,
        token_in: address,
        token_out: address,
        amount_in: u64,
        amount_out: u64,
        fee_amount: u64,
        integrator_fee_amount: u64,
        integrator_recipient: address,
        hops: u64,
    ) {
        event::emit(SwapAggregated {
            sender,
            recipient,
            token_in,
            token_out,
            amount_in,
            amount_out,
            fee_amount,
            integrator_fee_amount,
            integrator_recipient,
            hops,
        });
    }

    public fun emit_swap_split_aggregated(
        sender: address,
        recipient: address,
        token_in: address,
        token_out: address,
        amount_in: u64,
        amount_out: u64,
        fee_amount: u64,
        integrator_fee_amount: u64,
        integrator_recipient: address,
        splits: u64,
    ) {
        event::emit(SwapSplitAggregated {
            sender,
            recipient,
            token_in,
            token_out,
            amount_in,
            amount_out,
            fee_amount,
            integrator_fee_amount,
            integrator_recipient,
            splits,
        });
    }
}
