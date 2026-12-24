//! Which of the account's Orchard and Ironwood addresses one transaction uses.

use std::cell::OnceCell;

use orchard::{
    Address,
    keys::{FullViewingKey, IncomingViewingKey, Scope},
};

/// Gives the answer of [`FullViewingKey::scope_for_address`] for every address of one
/// transaction. That method derives both incoming viewing keys again on each call, which
/// costs more than the comparison. Here the first address derives them and the rest reuse
/// them. Both keys erase themselves when this drops with the transaction's checks.
pub(crate) struct AccountScopes<'a> {
    fvk: &'a FullViewingKey,
    keys: OnceCell<[(Scope, IncomingViewingKey); 2]>,
}

impl<'a> AccountScopes<'a> {
    pub(crate) fn new(fvk: &'a FullViewingKey) -> Self {
        Self {
            fvk,
            keys: OnceCell::new(),
        }
    }

    pub(crate) fn scope_of(&self, address: &Address) -> Option<Scope> {
        self.keys
            .get_or_init(|| {
                [Scope::External, Scope::Internal].map(|scope| (scope, self.fvk.to_ivk(scope)))
            })
            .iter()
            .find(|(_, key)| key.address(address.diversifier()) == *address)
            .map(|(scope, _)| *scope)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use orchard::keys::SpendingKey;

    fn viewing_key(seed: u8) -> FullViewingKey {
        FullViewingKey::from(
            &SpendingKey::from_zip32_seed(&[seed; 32], 1, zip32::AccountId::ZERO).unwrap(),
        )
    }

    #[test]
    fn scopes_match_the_full_viewing_key() {
        let (own, other) = (viewing_key(1), viewing_key(2));
        let scopes = AccountScopes::new(&own);
        for index in [0u32, 1, 7, u32::MAX] {
            for scope in [Scope::External, Scope::Internal] {
                let address = own.address_at(index, scope);
                assert_eq!(scopes.scope_of(&address), Some(scope));
                assert_eq!(own.scope_for_address(&address), Some(scope));

                let foreign = other.address_at(index, scope);
                assert_eq!(scopes.scope_of(&foreign), None);
                assert_eq!(own.scope_for_address(&foreign), None);

                // Another account's address that reuses this account's diversifier.
                let mimic = other.address(address.diversifier(), scope);
                assert_eq!(scopes.scope_of(&mimic), None);
                assert_eq!(own.scope_for_address(&mimic), None);
            }
        }
    }
}
