module hoglet_agg::config {
    use std::error;
    use std::signer;
    use std::vector;
    use supra_framework::event;
    use hoglet_agg::types;

    // Hard caps: protocol 100 bps (1.00%), integrator/referral 200 bps (2.00%)
    const MAX_FEE_BPS: u64 = 100;
    const MAX_INTEGRATOR_FEE_BPS: u64 = 200;
    const BPS_DENOMINATOR: u128 = 10000;

    /// Global configuration stored under `@hoglet_agg`.
    struct AggregatorConfig has key {
        admin: address,
        pending_admin: address,
        fee_recipient: address,
        fee_bps: u64,
        paused: bool,
        /// Per-DEX kill switch; any `dex_id` in this vector is temporarily blocked.
        disabled_dexes: vector<u8>,
    }

    #[event]
    struct ConfigFeeUpdated has drop, store {
        fee_bps: u64,
        fee_recipient: address,
    }

    #[event]
    struct ConfigPauseUpdated has drop, store {
        paused: bool,
    }

    #[event]
    struct ConfigDexStatusUpdated has drop, store {
        dex_id: u8,
        enabled: bool,
    }

    #[event]
    struct AdminProposed has drop, store {
        current_admin: address,
        pending_admin: address,
    }

    #[event]
    struct AdminTransferred has drop, store {
        previous_admin: address,
        new_admin: address,
    }

    /// Initializes the aggregator config under the deployer (`@hoglet_agg`) with `@HOGL` as admin.
    fun init_module(deployer: &signer) {
        let admin = @HOGL;
        move_to(deployer, AggregatorConfig {
            admin,
            pending_admin: @0x0,
            fee_recipient: admin,
            fee_bps: 0,
            paused: false,
            disabled_dexes: vector::empty<u8>(),
        });
    }

    // =========================================================================
    // ADMIN ENTRY FUNCTIONS
    // =========================================================================

    public entry fun set_paused(admin: &signer, paused: bool) acquires AggregatorConfig {
        let cfg = borrow_global_mut<AggregatorConfig>(@hoglet_agg);
        assert!(signer::address_of(admin) == cfg.admin, error::permission_denied(types::e_not_admin()));
        cfg.paused = paused;
        event::emit(ConfigPauseUpdated { paused });
    }

    public entry fun set_fee(
        admin: &signer,
        fee_bps: u64,
        fee_recipient: address,
    ) acquires AggregatorConfig {
        let cfg = borrow_global_mut<AggregatorConfig>(@hoglet_agg);
        assert!(signer::address_of(admin) == cfg.admin, error::permission_denied(types::e_not_admin()));
        assert!(fee_bps <= MAX_FEE_BPS, error::invalid_argument(types::e_fee_too_high()));
        assert!(fee_recipient != @0x0, error::invalid_argument(types::e_zero_address()));
        cfg.fee_bps = fee_bps;
        cfg.fee_recipient = fee_recipient;
        event::emit(ConfigFeeUpdated { fee_bps, fee_recipient });
    }

    public entry fun set_dex_enabled(
        admin: &signer,
        dex_id: u8,
        enabled: bool,
    ) acquires AggregatorConfig {
        let cfg = borrow_global_mut<AggregatorConfig>(@hoglet_agg);
        assert!(signer::address_of(admin) == cfg.admin, error::permission_denied(types::e_not_admin()));
        let (found, idx) = vector::index_of(&cfg.disabled_dexes, &dex_id);
        if (enabled && found) {
            vector::remove(&mut cfg.disabled_dexes, idx);
        } else if (!enabled && !found) {
            vector::push_back(&mut cfg.disabled_dexes, dex_id);
        };
        event::emit(ConfigDexStatusUpdated { dex_id, enabled });
    }

    /// Two-step admin transfer: step 1.
    public entry fun propose_admin(admin: &signer, new_admin: address) acquires AggregatorConfig {
        let cfg = borrow_global_mut<AggregatorConfig>(@hoglet_agg);
        let current = signer::address_of(admin);
        assert!(current == cfg.admin, error::permission_denied(types::e_not_admin()));
        assert!(new_admin != @0x0, error::invalid_argument(types::e_zero_address()));
        cfg.pending_admin = new_admin;
        event::emit(AdminProposed { current_admin: current, pending_admin: new_admin });
    }

    /// Two-step admin transfer: step 2.
    public entry fun accept_admin(new_admin: &signer) acquires AggregatorConfig {
        let cfg = borrow_global_mut<AggregatorConfig>(@hoglet_agg);
        let caller = signer::address_of(new_admin);
        assert!(caller == cfg.pending_admin, error::permission_denied(types::e_not_pending_admin()));
        let previous = cfg.admin;
        cfg.admin = caller;
        cfg.pending_admin = @0x0;
        event::emit(AdminTransferred { previous_admin: previous, new_admin: caller });
    }

    // =========================================================================
    // GUARDS & FEE CALCULATION
    // =========================================================================

    public fun assert_not_paused() acquires AggregatorConfig {
        let cfg = borrow_global<AggregatorConfig>(@hoglet_agg);
        assert!(!cfg.paused, error::unavailable(types::e_paused()));
    }

    public fun assert_dex_enabled(dex_id: u8) acquires AggregatorConfig {
        let cfg = borrow_global<AggregatorConfig>(@hoglet_agg);
        assert!(
            !vector::contains(&cfg.disabled_dexes, &dex_id),
            error::unavailable(types::e_dex_disabled())
        );
    }

    /// Returns `(fee_amount, fee_recipient)` using wide `u128` multiplication before division.
    public fun compute_fee(amount_out: u64): (u64, address) acquires AggregatorConfig {
        let cfg = borrow_global<AggregatorConfig>(@hoglet_agg);
        if (cfg.fee_bps == 0 || amount_out == 0) {
            return (0, cfg.fee_recipient)
        };
        let fee = (((amount_out as u128) * (cfg.fee_bps as u128) / BPS_DENOMINATOR) as u64);
        (fee, cfg.fee_recipient)
    }

    /// Validates cap/recipient and returns the optional caller-supplied integrator/referral fee.
    /// The recipient is only required (non-zero) when `integrator_fee_bps > 0`.
    public fun compute_integrator_fee(
        amount_out: u64,
        integrator_fee_bps: u64,
        integrator_recipient: address,
    ): u64 {
        if (integrator_fee_bps == 0) {
            return 0
        };
        assert!(integrator_fee_bps <= MAX_INTEGRATOR_FEE_BPS, error::invalid_argument(types::e_fee_too_high()));
        assert!(integrator_recipient != @0x0, error::invalid_argument(types::e_zero_address()));
        if (amount_out == 0) {
            return 0
        };
        (((amount_out as u128) * (integrator_fee_bps as u128) / BPS_DENOMINATOR) as u64)
    }

    #[test_only]
    public fun init_for_test(admin: &signer) {
        if (!exists<AggregatorConfig>(@hoglet_agg)) {
            init_module(admin);
        };
    }

    // =========================================================================
    // VIEWS
    // =========================================================================

    #[view]
    public fun get_config(): (address, address, address, u64, bool, vector<u8>) acquires AggregatorConfig {
        let cfg = borrow_global<AggregatorConfig>(@hoglet_agg);
        (
            cfg.admin,
            cfg.pending_admin,
            cfg.fee_recipient,
            cfg.fee_bps,
            cfg.paused,
            cfg.disabled_dexes,
        )
    }

    #[view]
    public fun max_fee_bps(): u64 {
        MAX_FEE_BPS
    }

    #[view]
    public fun max_integrator_fee_bps(): u64 {
        MAX_INTEGRATOR_FEE_BPS
    }

    #[view]
    public fun is_dex_enabled(dex_id: u8): bool acquires AggregatorConfig {
        let cfg = borrow_global<AggregatorConfig>(@hoglet_agg);
        !vector::contains(&cfg.disabled_dexes, &dex_id)
    }
}
