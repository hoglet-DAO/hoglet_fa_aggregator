module hoglet_agg::atmos_adapter {
    use supra_framework::fungible_asset::{Metadata, FungibleAsset};
    use supra_framework::object::{Self, Object};
    use atmos_swap::liquidity_pool::{Self, Pool};

    /// Executes a single-hop exact-in FA swap on an Atmos stable pool.
    public fun swap_fa_stable(
        sender: &signer,
        fa_in: FungibleAsset,
        pool_address: address,
        token_out: address,
    ): FungibleAsset {
        let pool_obj: Object<Pool> = object::address_to_object<Pool>(pool_address);
        let out_meta: Object<Metadata> = object::address_to_object<Metadata>(token_out);
        liquidity_pool::swap_exact_in_stable(sender, pool_obj, fa_in, out_meta)
    }

    /// Executes a single-hop exact-in FA swap on an Atmos weighted pool.
    public fun swap_fa_weighted(
        sender: &signer,
        fa_in: FungibleAsset,
        pool_address: address,
        token_out: address,
    ): FungibleAsset {
        let pool_obj: Object<Pool> = object::address_to_object<Pool>(pool_address);
        let out_meta: Object<Metadata> = object::address_to_object<Metadata>(token_out);
        liquidity_pool::swap_exact_in_weighted(sender, pool_obj, fa_in, out_meta)
    }
}
