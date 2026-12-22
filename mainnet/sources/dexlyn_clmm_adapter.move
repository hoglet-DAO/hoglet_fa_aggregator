module hoglet_agg::dexlyn_clmm_adapter {
    use std::error;
    use std::signer;
    use std::string;
    use supra_framework::fungible_asset::{Self, Metadata, FungibleAsset};
    use supra_framework::object::{Self, Object};
    use supra_framework::primary_fungible_store;
    use dexlyn_clmm::pool;
    use dexlyn_clmm::tick_math;
    use hoglet_agg::types;

    /// Executes a single-hop exact-in FA swap on Dexlyn CLMM using
    /// `pool::flash_swap` + `pool::repay_flash_swap`.
    /// Direction (`a2b`) is derived on-chain from `pool::get_pool_assets`,
    /// avoiding redundant caller calldata. Any unspent input is refunded to `sender`.
    public fun swap_fa(
        sender: &signer,
        fa_in: FungibleAsset,
        pool_address: address,
        token_out: address,
    ): FungibleAsset {
        let sender_addr = signer::address_of(sender);
        let amount_in = fungible_asset::amount(&fa_in);
        let in_addr = object::object_address(&fungible_asset::asset_metadata(&fa_in));
        let out_meta: Object<Metadata> = object::address_to_object<Metadata>(token_out);

        let (asset_a, asset_b) = pool::get_pool_assets(pool_address);
        let a2b = if (in_addr == asset_a && token_out == asset_b) {
            true
        } else if (in_addr == asset_b && token_out == asset_a) {
            false
        } else {
            abort error::invalid_argument(types::e_invalid_clmm_pool_assets())
        };

        let price_limit = if (a2b) {
            tick_math::min_sqrt_price() + 1
        } else {
            tick_math::max_sqrt_price() - 1
        };

        let (out_a, out_b, receipt) = pool::flash_swap(
            pool_address,
            sender_addr,
            string::utf8(b""),
            a2b,
            true, // by_amount_in (exact-in)
            amount_in,
            price_limit,
        );

        let pay_amount = pool::swap_pay_amount(&receipt);
        assert!(
            pay_amount <= amount_in,
            error::invalid_state(types::e_insufficient_clmm_pay_input())
        );

        let pay_fa = fungible_asset::extract(&mut fa_in, pay_amount);
        if (a2b) {
            pool::repay_flash_swap(pay_fa, fungible_asset::zero(out_meta), receipt);
            fungible_asset::destroy_zero(out_a);
            refund_leftover(sender_addr, fa_in);
            out_b
        } else {
            pool::repay_flash_swap(fungible_asset::zero(out_meta), pay_fa, receipt);
            fungible_asset::destroy_zero(out_b);
            refund_leftover(sender_addr, fa_in);
            out_a
        }
    }

    fun refund_leftover(recipient: address, leftover: FungibleAsset) {
        if (fungible_asset::amount(&leftover) > 0) {
            let metadata = fungible_asset::asset_metadata(&leftover);
            if (!primary_fungible_store::primary_store_exists(recipient, metadata)) {
                primary_fungible_store::create_primary_store(recipient, metadata);
            };
            primary_fungible_store::deposit(recipient, leftover);
        } else {
            fungible_asset::destroy_zero(leftover);
        };
    }
}
