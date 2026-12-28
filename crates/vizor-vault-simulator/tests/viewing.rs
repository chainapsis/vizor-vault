//! The standalone restore ABI has no selected wallet document. Exercise it
//! in its own process, separate from the shell's document-based install.
use vizor_vault_mobile::*;

#[test]
fn standalone_restore_installs_viewing() {
    let mut words = [0u8; 48];
    words[47] = 102;
    // SAFETY: The public vector contains 24 initialized big-endian indices.
    let draft = unsafe { vault_custody_restore(words.as_ptr(), words.len()) };
    assert_eq!(draft.status, VaultNativeStatus::Ok);
    let record = vault_custody_complete_restore(draft.lease);
    let begin = vault_viewing_install_begin();
    // SAFETY: Borrow the ABI-owned record until prepare returns, then return
    // that same allocation to the ABI exactly once before committing.
    let status = unsafe {
        let status = vault_custody_viewing_install_prepare(
            begin.install.clone(),
            record.response.data,
            record.response.len,
        );
        vault_mobile_free(record.response);
        status
    };
    assert_eq!(record.status, VaultNativeStatus::Ok);
    assert_eq!(begin.status, VaultNativeStatus::Ok);
    assert_eq!(status, VaultNativeStatus::Ok);
    assert_eq!(
        vault_viewing_install_commit(begin.install),
        VaultNativeStatus::Ok
    );
    // SAFETY: The synthetic custody generation lives for this call.
    assert_eq!(
        unsafe { vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_viewing_status(), VaultNativeStatus::Ok);
}
