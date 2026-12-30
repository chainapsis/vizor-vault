use crate::{KeySwitchError as Error, ReceiveAddresses};

pub(crate) const DOMAIN: &[u8] = b"vizor-vault/account-shielded-pq-keys/v1\0";
// Fixed for v1, following Vault's Bonsai scheme and regular profile.
pub(crate) const SCHEME_PROFILE: [u8; 2] = [1, 0];

pub(crate) fn address_check(
    derived: &ReceiveAddresses,
    companion: &ReceiveAddresses,
) -> Result<(), Error> {
    if derived != companion {
        return Err(Error::AddressMismatch);
    }
    Ok(())
}
