//! The account QR with Quantum storage keys through the entry point that native
//! code calls after a protected read.

use super::fixture_tests::{InstalledSelection, install_base_selection, public_bip39_vault};
use super::pq_tests::{
    self, HIDDEN, assert_retired, completes, enable, open_hidden_vault, take, wallet,
};

use super::*;
use crate::{
    pq_transparent_api::AFTER_PQ_DERIVATION, pq_transparent_policy::POLICY,
    vault_pq_transparent_signing_policy_set as set_policy,
};
use serde_json::Value;
use vault_protocol::{
    AccountExport, UrMessageType,
    pq_keys::{ACCOUNT_QR_PQ_KEYS, AccountPqKeys},
};
use vault_store::{
    native_vault::{
        VaultDraft,
        pq_transparent::{PqError, VaultPqError},
    },
    passphrase::NativePassphrase,
};

// Account disclosure now needs the actual selected native slot, including its
// stored label and device-local metadata key, rather than only a viewing mock.
fn install_testnet() -> InstalledSelection {
    use crate::viewing_api::wallet_selection as selection;
    use vault_store::multi_wallet::*;
    let root = RootRecord::generate().unwrap();
    let mut document = VaultDocument::empty(&root).unwrap();
    let clock = Clock {
        boot: [1; 16],
        milliseconds: 0,
    };
    let mut budget = AttemptBudget::fresh(root.store_id(), clock);
    let reserved = budget.begin(AttemptKind::Duplicate, clock, &root).unwrap();
    let persisted = reserved.checkpoint().to_vec();
    let mut attempt = budget.acknowledge_reserved(reserved, &persisted).unwrap();
    let plain =
        WalletPlaintext::from_material(public_bip39_vault(NetworkId::Mainnet), "Public fixture", 0)
            .unwrap();
    let opened = document
        .add_opened(
            &Passcode::from_digits(b"123456").unwrap(),
            plain,
            &mut attempt,
        )
        .unwrap();
    budget.complete(attempt, clock).unwrap();
    let write = document.prepare_write(&root).unwrap();
    let stored = write.bytes().to_vec();
    let committed = write.acknowledge(&stored).unwrap();
    let switch = selection::begin_switch().unwrap();
    assert_eq!(
        selection::commit_switch(switch, opened, &committed),
        VaultNativeStatus::Ok
    );
    // Reuse the reviewed network fixture transition once a real slot is active.
    let payload = Zeroizing::new(
        public_bip39_vault(NetworkId::Mainnet)
            .protected_payload()
            .unwrap()
            .to_vec(),
    );
    // SAFETY: The immutable fixture generation lives through the call.
    assert_eq!(
        unsafe { crate::vault_network_bind_current([1u8; 32].as_ptr(), 32) },
        VaultNativeStatus::Ok
    );
    let switch = crate::viewing_api::network::begin_with_verified_fixture(
        NetworkId::Testnet as u32,
        &[1; 32],
    );
    assert_eq!(switch.status, VaultNativeStatus::Ok);
    if switch.requires_read != 0 {
        // The by-value ABI owns a zeroizing copy; the caller keeps its token until commit.
        // SAFETY: The test-owned public record remains readable for this call.
        assert_eq!(
            unsafe {
                crate::vault_network_switch_prepare(
                    switch.token.clone(),
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
    }
    assert_eq!(
        crate::vault_network_switch_commit(switch.token),
        VaultNativeStatus::Ok
    );
    let snapshot = crate::viewing_api::snapshot().unwrap();
    InstalledSelection {
        material: public_bip39_vault(NetworkId::Testnet),
        payload,
        generation: snapshot.generation,
        account_commitment: snapshot
            .identity
            .signing_account()
            .account_context()
            .account_commitment(),
        hidden_context: None,
    }
}

/// The account QR after an unused protected read of the record for it, as native
/// code calls it.
fn account_qr(payload: &[u8]) -> Result<Value, VaultNativeStatus> {
    crate::pq_transparent_api::grant_reveal_for_test(6, payload);
    ungranted_account_qr(payload)
}

fn ungranted_account_qr(payload: &[u8]) -> Result<Value, VaultNativeStatus> {
    // SAFETY: The test-owned record remains readable for this call.
    let result = unsafe { crate::vault_custody_pq_account_qr(payload.as_ptr(), payload.len()) };
    if result.status != VaultNativeStatus::Ok {
        assert!(result.response.data.is_null() && result.response.len == 0);
        return Err(result.status);
    }
    Ok(serde_json::from_slice(&take(result.response)).unwrap())
}

/// The account export that the account QR without keys carries, from kind 1.
fn shielded_export() -> Vec<u8> {
    let result = crate::export_api::export_for_test(1);
    assert_eq!(result.status, VaultNativeStatus::Ok);
    take(result.response)
}

fn passphrase(value: &str) -> NativePassphrase {
    NativePassphrase::from_utf8(Zeroizing::new(value.as_bytes().to_vec())).unwrap()
}

/// The keys derived again from the same seed and passphrase, outside the entry point.
fn derived(passphrase: Option<&str>) -> AccountPqKeys {
    let material = public_bip39_vault(NetworkId::Testnet);
    let passphrase = passphrase.map(self::passphrase);
    let identity = match &passphrase {
        Some(passphrase) => material.process_viewing_identity_with_passphrase(passphrase),
        None => material.process_viewing_identity(),
    }
    .unwrap();
    material
        .pq_account_keys(passphrase.as_ref(), &identity)
        .unwrap()
}

/// The account a QR carries, from the bytes whose display was shown.
fn decoded(bytes: &[u8]) -> AccountExport {
    let Message::AccountExport(account) =
        Message::decode_for_ur_type(UrMessageType::Account.as_str(), bytes).unwrap()
    else {
        panic!("an account")
    };
    account
}

/// The canonical account QR bytes that `shown` displays: the shielded export with
/// `keys` as key 23. The whole display must be exactly theirs.
fn shown_bytes(shown: &Value, shielded: &[u8], keys: AccountPqKeys) -> Vec<u8> {
    let bytes = Message::AccountExport(decoded(shielded).with_pq_keys(Some(keys)))
        .encode()
        .unwrap();
    let expected: Value =
        serde_json::from_slice(&crate::display::account_bytes_display(&bytes).unwrap()).unwrap();
    assert_eq!(*shown, expected);
    bytes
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
fn the_account_qr_carries_keys_0_and_1_and_nothing_is_kept() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let shown = account_qr(&selection.payload).unwrap();
    assert_eq!(shown["ok"], true);
    assert_eq!(shown["kind"], "account");
    assert_eq!(shown["network"], "testnet");
    assert_eq!(shown["quantumStorage"], true);
    assert_eq!(shown["frames"].as_array().unwrap().len(), 2);
    let coarser = shown["coarserFrames"].as_array().unwrap();
    assert_eq!(coarser[0].as_array().unwrap().len(), 4);
    assert_eq!(coarser[1].as_array().unwrap().len(), 8);
    let shielded = shielded_export();
    let bytes = shown_bytes(&shown, &shielded, derived(None));
    let account = decoded(&bytes);
    // The same account as the account QR without keys, which keeps its bytes.
    assert_eq!(account, decoded(&shielded));
    assert_eq!(
        Message::AccountExport(account.clone().with_pq_keys(None))
            .encode()
            .unwrap(),
        shielded
    );
    assert_eq!(bytes.len(), shielded.len() + 10 + 42 * 2);
    let keys = account.pq_keys.as_ref().unwrap();
    assert_eq!(ACCOUNT_QR_PQ_KEYS, 2);
    assert_eq!(keys.public_keys(), wallet().public_keys(0, 2).unwrap());
    // Every call derives again and gives the same QR.
    assert_eq!(account_qr(&selection.payload).unwrap(), shown);
    assert_retired();
}

/// The account QR without keys keeps its exact bytes and display while the
/// setting is on.
#[test]
fn the_account_qr_without_keys_is_unchanged_with_the_setting_on() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let off = shielded_export();
    enable(true);
    let shielded = shielded_export();
    assert_eq!(shielded, off);
    // The record is the canonical Mainnet one; Testnet derives its own account.
    let expected = Message::AccountExport(
        public_bip39_vault(NetworkId::Testnet)
            .process_viewing_identity()
            .unwrap()
            .account_export()
            .unwrap()
            .with_display_name(Some("Public fixture".to_owned()))
            .unwrap(),
    )
    .encode()
    .unwrap();
    assert_eq!(shielded, expected);
    assert!(decoded(&shielded).pq_keys.is_none());
    let display: Value =
        serde_json::from_slice(&crate::display::account_bytes_display(&shielded).unwrap()).unwrap();
    assert!(display.get("quantumStorage").is_none());
}

#[test]
fn only_a_read_for_the_account_qr_reveals_it_once() {
    use crate::pq_transparent_api::grant_reveal_for_test as grant;
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let refused = Err(VaultNativeStatus::BindingMismatch);
    grant(5, &selection.payload);
    assert_eq!(ungranted_account_qr(&selection.payload), refused);
    grant(6, &selection.payload);
    assert!(ungranted_account_qr(&selection.payload).is_ok());
    assert_eq!(ungranted_account_qr(&selection.payload), refused);
    assert_retired();
}

#[test]
fn the_setting_off_refuses_before_the_record_is_read() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let disabled = Err(VaultNativeStatus::PqTransparentSigningDisabled);
    assert_eq!(account_qr(&selection.payload), disabled);
    assert_eq!(account_qr(&[0; 80]), disabled);
    // Also without the read that a reveal needs.
    assert_eq!(ungranted_account_qr(&selection.payload), disabled);
    // Only a malformed buffer comes first.
    assert_eq!(account_qr(&[0; 79]), Err(VaultNativeStatus::InvalidInput));
    // SAFETY: A null pointer is refused before it is read.
    let null = unsafe { crate::vault_custody_pq_account_qr(std::ptr::null(), 80) };
    assert_eq!(null.status, VaultNativeStatus::InvalidInput);
    // Off again after it was on.
    enable(true);
    account_qr(&selection.payload).unwrap();
    enable(false);
    assert_eq!(account_qr(&selection.payload), disabled);
}

#[test]
fn mainnet_is_refused() {
    let _guard = crate::lock_process_owner_for_test();
    // Mainnet selected, where every process starts.
    let selection = install_base_selection();
    assert_eq!(
        account_qr(&selection.payload),
        Err(VaultNativeStatus::PqTransparentSigningDisabled)
    );
    enable(true);
    assert_eq!(
        account_qr(&selection.payload),
        Err(VaultNativeStatus::Unavailable)
    );
    // The seed owner refuses Mainnet material too.
    let identity = selection.material.process_viewing_identity().unwrap();
    assert_eq!(
        selection
            .material
            .pq_account_keys(None, &identity)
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
        account_qr(&other_vault()),
        Err(VaultNativeStatus::BindingMismatch)
    );
    assert_eq!(account_qr(&[0; 80]), Err(VaultNativeStatus::InvalidInput));
    // The seed owner refuses an identity that the seed does not give.
    let material = public_bip39_vault(NetworkId::Testnet);
    let identity = material.process_viewing_identity().unwrap();
    assert_eq!(
        material
            .pq_account_keys(Some(&passphrase(HIDDEN)), &identity)
            .unwrap_err(),
        VaultPqError::IdentityMismatch
    );
    account_qr(&selection.payload).unwrap();
}

#[test]
fn a_hidden_vault_carries_its_own_account_and_keys() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    let standard = account_qr(&selection.payload).unwrap();
    let standard = shown_bytes(&standard, &shielded_export(), derived(None));
    open_hidden_vault(&selection);
    let shown = account_qr(&selection.payload).unwrap();
    let shielded = shielded_export();
    let bytes = shown_bytes(&shown, &shielded, derived(Some(HIDDEN)));
    let hidden = decoded(&bytes);
    assert_eq!(hidden, decoded(&shielded));
    assert_eq!(
        hidden.account_commitment,
        pq_tests::testnet_account(Some(HIDDEN))
    );
    let standard = decoded(&standard);
    assert_ne!(hidden.account_commitment, standard.account_commitment);
    let (hidden, standard) = (
        hidden.pq_keys.as_ref().unwrap().public_keys(),
        standard.pq_keys.as_ref().unwrap().public_keys(),
    );
    assert_ne!(hidden, standard);
    assert!(hidden.iter().all(|key| !standard.contains(key)));
    assert_eq!(
        hidden,
        vault_test_host::pq_wallet::PqWallet::public(HIDDEN)
            .unwrap()
            .public_keys(0, 2)
            .unwrap()
    );
}

/// The result of one call during which `hook` runs between derivation and the final checks.
fn changed_during_derivation(payload: &[u8], hook: fn()) -> Result<Value, VaultNativeStatus> {
    enable(true);
    AFTER_PQ_DERIVATION.set(Some(hook));
    let result = account_qr(payload);
    assert!(AFTER_PQ_DERIVATION.take().is_none());
    result
}

#[test]
fn a_change_during_derivation_refuses_the_account_qr() {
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

/// A wallet that pays to the keys of the QR can spend those coins through the vault.
fn spend_from_qr_keys(selection: &InstalledSelection, passphrase: &str) {
    let shown = account_qr(&selection.payload).unwrap();
    let bytes = shown_bytes(&shown, &shielded_export(), derived(Some(passphrase)));
    let account = decoded(&bytes);
    let keys = account.pq_keys.as_ref().unwrap();
    let wallet = vault_test_host::pq_wallet::PqWallet::public(passphrase).unwrap();
    for (index, key) in (0..).zip(keys.public_keys()) {
        let mut spend = wallet.payment().unwrap();
        spend.inputs[0] = wallet.input(index).unwrap();
        spend.inputs[0].exported_key = Some(*key);
        let unsigned = wallet.build(&spend).unwrap();
        let payment = vault_protocol::pq_transparent::PqTransparentRequest::new(
            vault_protocol::RequestId::new([0x52 + index as u8; 32]),
            NetworkId::Testnet,
            account.account_commitment,
            &unsigned.pczt,
            &unsigned
                .funding
                .iter()
                .map(Vec::as_slice)
                .collect::<Vec<_>>(),
        )
        .unwrap();
        let (reviewed, response) = pq_tests::sign(&payment, selection).unwrap();
        let (_, response) = pq_tests::displayed(response);
        completes(&unsigned, &response, &wallet);
        assert_eq!(
            crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
            VaultNativeStatus::Ok
        );
        assert_retired();
    }
}

#[test]
fn keys_taken_from_the_qr_sign_as_key_origins() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    enable(true);
    spend_from_qr_keys(&selection, "");
    open_hidden_vault(&selection);
    spend_from_qr_keys(&selection, HIDDEN);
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
        grant(6, &selection.payload);
        // SAFETY: Invalid lengths and null are refused before dereferencing;
        // the test-owned record remains readable for every accepted length.
        let result = unsafe { crate::vault_custody_pq_account_qr(pointer, len) };
        assert_eq!(result.status, VaultNativeStatus::InvalidInput);
        assert!(result.response.data.is_null() && result.response.len == 0);
        assert_eq!(
            ungranted_account_qr(&selection.payload).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
    }
    // A new protected read still authorizes exactly one valid call.
    grant(6, &selection.payload);
    assert!(ungranted_account_qr(&selection.payload).is_ok());
    assert_eq!(
        ungranted_account_qr(&selection.payload).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    assert_retired();
}
