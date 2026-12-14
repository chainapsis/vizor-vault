//! The Quantum-Safe receive address through the entry point that native code calls
//! after a protected read.

use super::fixture_tests::{install_base_selection, public_bip39_vault};
use super::pq_tests::{HIDDEN, assert_retired, enable, open_hidden_vault, take};
use super::tests::install_one_time_testnet_selection as install_testnet;
use super::*;
use crate::{
    pq_transparent_api::AFTER_PQ_DERIVATION, pq_transparent_policy::POLICY,
    vault_pq_transparent_signing_policy_set as set_policy,
};
use qrcode::{Color, EcLevel, QrCode};
use serde_json::Value;
use vault_store::{
    native_vault::{
        VaultDraft,
        pq_transparent::{PqError, VaultPqError},
    },
    passphrase::NativePassphrase,
};

/// The address of the public test mnemonic without a passphrase, from the fixture
/// that `vault-pq` pins against the test wallet.
fn public_receive_address() -> String {
    let fixture: Value = serde_json::from_str(include_str!(
        "../../../../fixtures/mobile/pq-public-vault-testnet.json"
    ))
    .unwrap();
    fixture["receiveAddress"].as_str().unwrap().to_owned()
}

/// The address after an unused protected read of the record for it, as native code
/// calls it.
fn address(payload: &[u8]) -> Result<Value, VaultNativeStatus> {
    crate::pq_transparent_api::grant_reveal_for_test(5, payload);
    ungranted_address(payload)
}

fn ungranted_address(payload: &[u8]) -> Result<Value, VaultNativeStatus> {
    // SAFETY: The test-owned record remains readable for this call.
    let result =
        unsafe { crate::vault_custody_pq_receive_address(payload.as_ptr(), payload.len()) };
    if result.status != VaultNativeStatus::Ok {
        assert!(result.response.data.is_null() && result.response.len == 0);
        return Err(result.status);
    }
    Ok(serde_json::from_slice(&take(result.response)).unwrap())
}

/// The address derived again from the same seed and passphrase, outside the entry point.
fn derived(passphrase: Option<&str>) -> String {
    let material = public_bip39_vault(NetworkId::Testnet);
    let passphrase = passphrase.map(|value| {
        NativePassphrase::from_utf8(Zeroizing::new(value.as_bytes().to_vec())).unwrap()
    });
    let identity = match &passphrase {
        Some(passphrase) => material.process_viewing_identity_with_passphrase(passphrase),
        None => material.process_viewing_identity(),
    }
    .unwrap();
    material
        .pq_receive_address(passphrase.as_ref(), &identity)
        .unwrap()
}

/// A protected record is always the canonical Mainnet one; the network is derived later.
fn other_vault() -> Zeroizing<Vec<u8>> {
    let draft = VaultDraft::generate_for_network(NetworkId::Mainnet).unwrap();
    let words = draft.word_indices().unwrap();
    let material = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet)
        .unwrap()
        .complete_restore()
        .unwrap();
    Zeroizing::new(material.protected_payload().unwrap().to_vec())
}

#[test]
fn the_address_of_key_zero_is_shown_and_nothing_is_kept() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let shown = address(&selection.payload).unwrap();
    assert_eq!(shown["ok"], true);
    assert_eq!(shown["kind"], "pqReceiveAddress");
    assert_eq!(shown["network"], "testnet");
    let text = shown["address"].as_str().unwrap();
    assert!(text.starts_with("tutest1"));
    assert_eq!(text, public_receive_address());
    assert_eq!(text, derived(None));
    // The QR is the address itself.
    let qr = QrCode::with_error_correction_level(text, EcLevel::M).unwrap();
    assert_eq!(shown["frame"]["size"], qr.width());
    let modules: String = qr
        .into_colors()
        .into_iter()
        .map(|color| if color == Color::Dark { '1' } else { '0' })
        .collect();
    assert_eq!(shown["frame"]["modules"], modules);
    // Every call derives again and gives the same address.
    assert_eq!(address(&selection.payload).unwrap(), shown);
    assert_retired();
}

#[test]
fn the_record_alone_reveals_no_address() {
    use crate::pq_transparent_api::{
        grant_reveal_for_test as grant, note_protected_read, reveal_read_for_test as reveal_read,
    };
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let refused = Err(VaultNativeStatus::BindingMismatch);
    // Without an unused protected read for the address, a copy of the record
    // reveals nothing.
    note_protected_read(None, &[]);
    assert_eq!(ungranted_address(&selection.payload), refused);
    // A read reveals once: a copy kept after the reveal reveals nothing more.
    grant(5, &selection.payload);
    assert!(ungranted_address(&selection.payload).is_ok());
    assert_eq!(ungranted_address(&selection.payload), refused);
    // A read for the account QR reveals no address, and is used up by trying.
    grant(6, &selection.payload);
    assert_eq!(ungranted_address(&selection.payload), refused);
    assert_eq!(ungranted_address(&selection.payload), refused);
    // A read of another record, or any later read, withdraws the grant.
    grant(5, &other_vault());
    assert_eq!(ungranted_address(&selection.payload), refused);
    grant(5, &selection.payload);
    note_protected_read(
        Some(reveal_read(
            1,
            std::time::Instant::now() + std::time::Duration::from_secs(60),
        )),
        &selection.payload,
    );
    assert_eq!(ungranted_address(&selection.payload), refused);
    // So does the read's deadline.
    note_protected_read(
        Some(reveal_read(5, std::time::Instant::now())),
        &selection.payload,
    );
    assert_eq!(ungranted_address(&selection.payload), refused);
    assert_retired();
}

#[test]
fn a_grant_is_used_up_by_any_refusal_and_ends_with_the_session() {
    use crate::pq_transparent_api::grant_reveal_for_test as grant;
    let _guard = crate::lock_process_owner_for_test();
    let refused = Err(VaultNativeStatus::BindingMismatch);
    let selection = install_testnet();
    // The setting is refused first, as documented, whether or not a read left a grant.
    assert_eq!(
        ungranted_address(&selection.payload),
        Err(VaultNativeStatus::PqTransparentSigningDisabled)
    );
    // A reveal refused before its grant is checked, here for the setting, still uses it.
    grant(5, &selection.payload);
    assert_eq!(
        ungranted_address(&selection.payload),
        Err(VaultNativeStatus::PqTransparentSigningDisabled)
    );
    enable(true);
    assert_eq!(ungranted_address(&selection.payload), refused);
    // A grant from before Lock reveals nothing once the same vault is unlocked again.
    grant(5, &selection.payload);
    assert_eq!(
        crate::viewing_api::wallet_selection::lock(),
        VaultNativeStatus::Ok
    );
    crate::install_viewing_for_test(&selection.payload);
    enable(true);
    assert_eq!(ungranted_address(&selection.payload), refused);
    // A read in the new session reveals.
    grant(5, &selection.payload);
    assert!(ungranted_address(&selection.payload).is_ok());
    assert_retired();
}

#[test]
fn the_setting_off_refuses_before_the_record_is_read() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let disabled = Err(VaultNativeStatus::PqTransparentSigningDisabled);
    assert_eq!(address(&selection.payload), disabled);
    assert_eq!(address(&[0; 80]), disabled);
    // Also without the read that a reveal needs.
    assert_eq!(ungranted_address(&selection.payload), disabled);
    // Only a malformed buffer comes first.
    assert_eq!(address(&[0; 79]), Err(VaultNativeStatus::InvalidInput));
    // SAFETY: A null pointer is refused before it is read.
    let null = unsafe { crate::vault_custody_pq_receive_address(std::ptr::null(), 80) };
    assert_eq!(null.status, VaultNativeStatus::InvalidInput);
}

#[test]
fn mainnet_is_refused() {
    let _guard = crate::lock_process_owner_for_test();
    // Mainnet selected, where every process starts.
    let selection = install_base_selection();
    assert_eq!(
        address(&selection.payload),
        Err(VaultNativeStatus::PqTransparentSigningDisabled)
    );
    enable(true);
    // Not a custody signal: an ordinary read's 11 means its record is bound to
    // another network, while this only means Mainnet is selected.
    assert_eq!(
        address(&selection.payload),
        Err(VaultNativeStatus::Unavailable)
    );
    // The seed owner refuses Mainnet material too.
    let identity = selection.material.process_viewing_identity().unwrap();
    assert_eq!(
        selection
            .material
            .pq_receive_address(None, &identity)
            .unwrap_err(),
        VaultPqError::Request(PqError::WrongNetwork)
    );
}

#[test]
fn the_record_of_another_vault_is_refused() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    assert_eq!(
        address(&other_vault()),
        Err(VaultNativeStatus::BindingMismatch)
    );
    assert_eq!(address(&[0; 80]), Err(VaultNativeStatus::InvalidInput));
    // The seed owner refuses an identity that the seed does not give.
    let material = public_bip39_vault(NetworkId::Testnet);
    let identity = material.process_viewing_identity().unwrap();
    let passphrase =
        NativePassphrase::from_utf8(Zeroizing::new(HIDDEN.as_bytes().to_vec())).unwrap();
    assert_eq!(
        material
            .pq_receive_address(Some(&passphrase), &identity)
            .unwrap_err(),
        VaultPqError::IdentityMismatch
    );
    assert_eq!(
        address(&selection.payload).unwrap()["address"],
        public_receive_address()
    );
}

#[test]
fn a_hidden_vault_shows_its_own_address() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    open_hidden_vault(&selection);
    let shown = address(&selection.payload).unwrap();
    let hidden = shown["address"].as_str().unwrap();
    assert!(hidden.starts_with("tutest1"));
    assert_ne!(hidden, public_receive_address());
    assert_eq!(hidden, derived(Some(HIDDEN)));
}

/// The result of one call during which `hook` runs between derivation and the final checks.
fn changed_during_derivation(payload: &[u8], hook: fn()) -> Result<Value, VaultNativeStatus> {
    enable(true);
    AFTER_PQ_DERIVATION.set(Some(hook));
    let result = address(payload);
    assert!(AFTER_PQ_DERIVATION.take().is_none());
    result
}

#[test]
fn a_change_during_derivation_refuses_the_address() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let disabled = Err(VaultNativeStatus::PqTransparentSigningDisabled);
    let off = || POLICY.reset_for_test();
    assert_eq!(changed_during_derivation(&selection.payload, off), disabled);
    // Off and on again is a different opt-in.
    let toggled = || {
        assert_eq!(set_policy(0), VaultNativeStatus::Ok);
        assert_eq!(set_policy(1), VaultNativeStatus::Ok);
    };
    assert_eq!(
        changed_during_derivation(&selection.payload, toggled),
        disabled
    );
    // Lock comes last: it ends the selection.
    let lock = || {
        crate::vault_viewing_invalidate();
    };
    assert_eq!(
        changed_during_derivation(&selection.payload, lock),
        Err(VaultNativeStatus::ViewingStale)
    );
}

thread_local! {
    static LOCK_DURING_DERIVATION: std::cell::Cell<Option<VaultNativeStatus>> =
        const { std::cell::Cell::new(None) };
}

#[test]
fn lock_waits_for_a_derivation_in_progress() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    // The seed is live inside the derivation, so Lock cannot report it done yet.
    let lock = || LOCK_DURING_DERIVATION.set(Some(crate::vault_viewing_invalidate()));
    assert_eq!(
        changed_during_derivation(&selection.payload, lock),
        Err(VaultNativeStatus::ViewingStale)
    );
    assert_eq!(
        LOCK_DURING_DERIVATION.take(),
        Some(VaultNativeStatus::Pending)
    );
    // Once the call has returned, nothing holds the seed and Lock finishes.
    assert_eq!(crate::vault_viewing_invalidate(), VaultNativeStatus::Ok);
}

#[test]
fn argument_refusals_consume_the_reveal_grant_once() {
    use crate::pq_transparent_api::grant_reveal_for_test as grant;
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let oversized = vec![0; selection.payload.len() + 1];
    for (pointer, len) in [
        (std::ptr::null(), selection.payload.len()),
        (selection.payload.as_ptr(), 0),
        (selection.payload.as_ptr(), selection.payload.len() - 1),
        (oversized.as_ptr(), oversized.len()),
    ] {
        grant(5, &selection.payload);
        // SAFETY: Invalid lengths and null are refused before dereferencing;
        // the test-owned record remains readable for every accepted length.
        let result = unsafe { crate::vault_custody_pq_receive_address(pointer, len) };
        assert_eq!(result.status, VaultNativeStatus::InvalidInput);
        assert!(result.response.data.is_null() && result.response.len == 0);
        assert_eq!(
            ungranted_address(&selection.payload).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
    }
    // A new protected read still authorizes exactly one valid call.
    grant(5, &selection.payload);
    assert!(ungranted_address(&selection.payload).is_ok());
    assert_eq!(
        ungranted_address(&selection.payload).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    assert_retired();
}
