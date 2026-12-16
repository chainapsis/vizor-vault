//! Observer operations require two full viewing keys and no diversifier key.
use sapling::{PaymentAddress, SaplingIvk, keys::FullViewingKey};
use zip32::Scope;

#[derive(Clone)]
pub struct SaplingViews {
    pub(super) external: FullViewingKey,
    pub(super) internal: FullViewingKey,
}

impl SaplingViews {
    pub fn fvk(&self) -> &FullViewingKey {
        &self.external
    }
    pub fn to_internal_fvk(&self) -> FullViewingKey {
        self.internal.clone()
    }
    pub fn to_ivk(&self, scope: Scope) -> SaplingIvk {
        match scope {
            Scope::External => self.external.vk.ivk(),
            Scope::Internal => self.internal.vk.ivk(),
        }
    }

    /// Match the entire receiver. Never infer issuance from its diversifier.
    pub fn scope_for_address(&self, address: &PaymentAddress) -> Option<Scope> {
        let d = *address.diversifier();
        let external = self.external.vk.to_payment_address(d).as_ref() == Some(address);
        let internal = self.internal.vk.to_payment_address(d).as_ref() == Some(address);
        match (external, internal) {
            (true, false) => Some(Scope::External),
            (false, true) => Some(Scope::Internal),
            _ => None,
        }
    }
}

impl crate::AccountContext {
    /// Return the actual valid diversifier index, which may exceed start.
    /// A scoped account never fabricates an index for a scanned receiver.
    pub fn sapling_receive_from(
        &self,
        start: zip32::DiversifierIndex,
    ) -> Option<(zip32::DiversifierIndex, PaymentAddress)> {
        self.local_sapling_dfvk()?.find_address(start)
    }

    /// Local recovery of external receivers and the designated change address.
    /// Ownership alone does not establish issuance history.
    pub fn sapling_receiver_index(
        &self,
        address: &PaymentAddress,
    ) -> Option<(zip32::DiversifierIndex, Scope)> {
        let local = self.local_sapling_dfvk()?;
        match self.sapling_views().scope_for_address(address)? {
            Scope::External => local
                .decrypt_diversifier(address)
                .filter(|(_, scope)| *scope == Scope::External),
            Scope::Internal => {
                let (index, change) = local.change_address();
                (&change == address).then_some((index, Scope::Internal))
            }
        }
    }
}
