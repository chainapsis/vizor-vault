//! The account QR with Quantum storage keys through the entry point that native
//! code calls after a protected read.

use super::fixture_tests::{InstalledSelection, public_bip39_vault};
use super::pq_tests::{self, HIDDEN, assert_retired, open_hidden_vault, take, wallet};

use super::*;
use crate::pq_transparent_api::AFTER_PQ_DERIVATION;

use vizor_vault_core::bonsai::PqError;
use vizor_vault_protocol::{
    AccountExport, MessageKind,
    pq_keys::{ACCOUNT_QR_PQ_KEYS, AccountPqKeys},
};
use vizor_vault_store::{
    native_vault::{VaultDraft, pq_transparent::VaultPqError},
    passphrase::NativePassphrase,
};

// Account disclosure now needs the actual selected native slot, including its
// stored label and device-local metadata key, rather than only a viewing mock.
fn install_testnet() -> InstalledSelection {
    install_account(NetworkId::Testnet)
}

fn install_account(network: NetworkId) -> InstalledSelection {
    use crate::viewing_api::wallet_selection as selection;
    use vizor_vault_store::multi_wallet::*;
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
    if network == NetworkId::Testnet {
        switch_account_network(network, &payload);
    }
    let snapshot = crate::viewing_api::snapshot().unwrap();
    InstalledSelection {
        material: public_bip39_vault(network),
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

fn switch_account_network(network: NetworkId, payload: &[u8]) {
    let switch = crate::viewing_api::network::begin_with_verified_fixture(network as u32, &[1; 32]);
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
    assert_eq!(crate::selected_network(), network);
}

/// The account QR after an unused protected read of the record for it, as native
/// code calls it.
fn account_qr(payload: &[u8]) -> Result<Vec<u8>, VaultNativeStatus> {
    crate::pq_transparent_api::grant_reveal_for_test(6, payload);
    ungranted_account_qr(payload)
}

fn ungranted_account_qr(payload: &[u8]) -> Result<Vec<u8>, VaultNativeStatus> {
    // SAFETY: The test-owned record remains readable for this call.
    let result = unsafe { crate::vault_custody_pq_account_qr(payload.as_ptr(), payload.len()) };
    if result.status != VaultNativeStatus::Ok {
        assert!(result.response.data.is_null() && result.response.len == 0);
        return Err(result.status);
    }
    Ok(take(result.response))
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
        Message::decode_for_kind(MessageKind::Account, bytes).unwrap()
    else {
        panic!("an account")
    };
    account
}

/// The canonical account QR bytes that `shown` displays: the shielded export with
/// `keys` as key 23. The whole display must be exactly theirs.
fn shown_bytes(shown: &[u8], shielded: &[u8], keys: AccountPqKeys) -> Zeroizing<Vec<u8>> {
    let bytes = Message::AccountExport(decoded(shielded).with_pq_keys(Some(keys)))
        .encode_zeroizing()
        .unwrap();
    let expected = crate::display::account_bytes_display(&bytes).unwrap();
    assert!(shown == expected);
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
fn both_account_modes_share_the_signed_shielded_extension() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let shown = account_qr(&selection.payload).unwrap();
    let (metadata, _) = crate::display::split_display(&shown);
    assert_eq!(metadata["ok"], true);
    assert_eq!(metadata["kind"], "account");
    assert_eq!(metadata["network"], "testnet");
    assert_eq!(metadata["quantumStorage"], true);
    assert_eq!(metadata["frameSizes"].as_array().unwrap().len(), 2);
    let coarser = metadata["coarserFrameSizes"].as_array().unwrap();
    assert_eq!(coarser[0].as_array().unwrap().len(), 4);
    assert_eq!(coarser[1].as_array().unwrap().len(), 8);
    let shielded = shielded_export();
    let bytes = shown_bytes(&shown, &shielded, derived(None));
    let account = decoded(&bytes);
    assert!(account.shielded_pq_keys.is_some());
    assert!(decoded(&shielded).shielded_pq_keys.is_some());
    for (body, body_len, frame_len) in [(&shielded[..], 748, 772), (&bytes[..], 862, 886)] {
        let message = Message::AccountExport(decoded(body));
        let mut encoder = vizor_vault_protocol::QrFrameEncoder::for_account(&message).unwrap();
        assert_eq!(encoder.fragment_count(), 1);
        assert!(body.len() <= vizor_vault_protocol::MAX_ACCOUNT_BODY_BYTES);
        assert!(body.len() <= vizor_vault_protocol::MAX_FRAGMENT_DATA_BYTES);
        assert_eq!(body.len(), body_len);
        assert_eq!(encoder.next_frame().unwrap().len(), frame_len);
    }
    // Removing only ZIP 333 preserves the complete shielded disclosure.
    assert!(account.same_account_and_fingerprint(&decoded(&shielded)));
    assert_eq!(
        Message::AccountExport(account.clone().with_pq_keys(None))
            .encode_zeroizing()
            .unwrap()
            .as_slice(),
        shielded
    );
    // Field 23 carries the scheme and one key, field 24 the binding signature.
    assert_eq!(bytes.len(), shielded.len() + 47 + 67);
    let keys = account.pq_keys.as_ref().unwrap();
    assert_eq!(ACCOUNT_QR_PQ_KEYS, 1);
    assert!(keys.binding_signature().is_some());
    assert_eq!(keys.public_keys(), wallet().public_keys(0, 1).unwrap());
    // Every call derives again and gives the same QR.
    assert!(account_qr(&selection.payload).unwrap() == shown);
    assert_retired();
}

/// The account QR without keys keeps its exact bytes and display while the
/// setting is on.
#[test]
fn the_account_qr_without_keys_keeps_its_verification_only_route() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let off = shielded_export();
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
    .encode_zeroizing()
    .unwrap();
    assert_eq!(shielded, expected.as_slice());
    assert!(decoded(&shielded).pq_keys.is_none());
    let (display, _) =
        crate::display::split_display(&crate::display::account_bytes_display(&shielded).unwrap());
    assert!(display.get("quantumStorage").is_none());
}

#[test]
fn only_a_read_for_the_account_qr_reveals_it_once() {
    use crate::pq_transparent_api::grant_reveal_for_test as grant;
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let refused = Err(VaultNativeStatus::BindingMismatch);
    grant(5, &selection.payload);
    assert_eq!(ungranted_account_qr(&selection.payload), refused);
    grant(6, &selection.payload);
    assert!(ungranted_account_qr(&selection.payload).is_ok());
    assert_eq!(ungranted_account_qr(&selection.payload), refused);
    assert_retired();
}

#[test]
fn selected_account_exports_keys_zero_and_one_on_both_networks() {
    use vizor_vault_store::native_vault::seed_derivations_on_this_thread as derivations;
    use vizor_vault_test_host::pq_wallet::PqWallet;

    for (network, other) in [
        (NetworkId::Mainnet, NetworkId::Testnet),
        (NetworkId::Testnet, NetworkId::Mainnet),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_account(network);
        let base = selection.material.process_viewing_identity().unwrap();
        let before = derivations();
        assert!(matches!(
            public_bip39_vault(other).pq_account_keys(None, &base),
            Err(VaultPqError::Request(PqError::WrongNetwork))
        ));
        assert_eq!(derivations(), before);
        for word in [None, Some(HIDDEN)] {
            if word.is_some() {
                open_hidden_vault(&selection);
            }
            let material = public_bip39_vault(network);
            let phrase = word.map(passphrase);
            let identity = match &phrase {
                Some(value) => material.process_viewing_identity_with_passphrase(value),
                None => material.process_viewing_identity(),
            }
            .unwrap();
            let keys = material
                .pq_account_keys(phrase.as_ref(), &identity)
                .unwrap();
            let independent = PqWallet::public_on(network, word.unwrap_or_default())
                .unwrap()
                .public_keys(0, 1)
                .unwrap();
            assert_eq!(keys.start_index(), 0);
            assert!(keys.public_keys() == independent.as_slice());
            let plain = shielded_export();
            let account = decoded(&plain);
            assert!(account.pq_keys.is_none());
            assert!(account.shielded_pq_keys.is_some());
            assert!(account.same_account_and_fingerprint(&identity.account_export().unwrap()));
            assert_eq!(account.network, network);
            assert_eq!(
                account.account_commitment == selection.account_commitment,
                word.is_none()
            );
            let before = derivations();
            let shown = account_qr(&selection.payload).unwrap();
            // One seed validates the canonical custody record. A second derives
            // the selected base or hidden account's keys for this fresh reveal.
            assert_eq!(derivations(), before + 2);
            let bytes = shown_bytes(&shown, &plain, keys);
            let stripped = Message::AccountExport(decoded(&bytes).with_pq_keys(None));
            assert!(stripped.encode_sensitive().unwrap().as_slice() == plain.as_slice());
            let before_replay = derivations();
            assert_eq!(
                ungranted_account_qr(&selection.payload).err(),
                Some(VaultNativeStatus::BindingMismatch)
            );
            assert_eq!(derivations(), before_replay);
        }
    }
}

#[test]
fn pq_account_release_deadline_applies_after_derivation_and_encoding() {
    use crate::pq_transparent_api::{note_protected_read, reveal_read_for_test};
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let payload = selection.payload.as_slice();
    let deadline = std::time::Instant::now() + crate::SESSION_TIMEOUT;
    note_protected_read(Some(reveal_read_for_test(6, deadline)), payload).unwrap();
    crate::RELEASE_TIME.set(Some(deadline));
    let late = ungranted_account_qr(payload);
    crate::RELEASE_TIME.set(None);
    assert_eq!(late.err(), Some(VaultNativeStatus::Expired));
    assert_eq!(
        ungranted_account_qr(payload).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    assert!(account_qr(payload).is_ok());
    assert_retired();
}

#[test]
fn a_reveal_grant_cannot_outlive_its_record_deadline_or_network_activation() {
    use crate::pq_transparent_api::{
        grant_reveal_for_test, note_protected_read, reveal_read_for_test,
    };
    use vizor_vault_store::native_vault::seed_derivations_on_this_thread as derivations;

    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let payload = selection.payload.as_slice();
    let refused = |record: &[u8]| {
        let before = derivations();
        assert_eq!(
            ungranted_account_qr(record).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert_eq!(derivations(), before);
    };
    assert_eq!(
        note_protected_read(
            Some(reveal_read_for_test(6, std::time::Instant::now())),
            payload,
        ),
        Err(VaultNativeStatus::Expired)
    );
    refused(payload);
    grant_reveal_for_test(6, payload);
    let mut changed = Zeroizing::new(payload.to_vec());
    changed[0] ^= 1;
    refused(&changed);
    refused(payload);
    grant_reveal_for_test(6, payload);
    switch_account_network(NetworkId::Mainnet, payload);
    switch_account_network(NetworkId::Testnet, payload);
    refused(payload);
    assert!(account_qr(payload).is_ok());
    assert_retired();
}

#[test]
fn the_record_of_another_vault_is_refused() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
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
    let standard = account_qr(&selection.payload).unwrap();
    let standard = shown_bytes(&standard, &shielded_export(), derived(None));
    open_hidden_vault(&selection);
    let shown = account_qr(&selection.payload).unwrap();
    let shielded = shielded_export();
    let bytes = shown_bytes(&shown, &shielded, derived(Some(HIDDEN)));
    let hidden = decoded(&bytes);
    assert!(hidden.same_account_and_fingerprint(&decoded(&shielded)));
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
        vizor_vault_test_host::pq_wallet::PqWallet::public(HIDDEN)
            .unwrap()
            .public_keys(0, 1)
            .unwrap()
    );
}

/// The result of one call during which `hook` runs between derivation and the final checks.
fn changed_during_derivation(payload: &[u8], hook: fn()) -> Result<Vec<u8>, VaultNativeStatus> {
    AFTER_PQ_DERIVATION.set(Some(hook));
    let result = account_qr(payload);
    assert!(AFTER_PQ_DERIVATION.take().is_none());
    result
}

#[test]
fn a_change_during_derivation_refuses_the_account_qr() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    // Lock ends the selection while the freshly authorized seed work drains.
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
    let wallet = vizor_vault_test_host::pq_wallet::PqWallet::public(passphrase).unwrap();
    for (index, key) in (0..).zip(keys.public_keys()) {
        let mut spend = wallet.payment().unwrap();
        spend.inputs[0] = wallet.input(index).unwrap();
        spend.inputs[0].exported_key = Some(*key);
        let unsigned = wallet.build(&spend).unwrap();
        use vizor_vault_protocol::logical_manifest::LogicalOperationId;
        use vizor_vault_protocol::signing_round::{SigningRoundRequest, SigningRoundRequestChild};
        let network = NetworkId::Testnet;
        let request = vizor_vault_protocol::SigningRequest::new(
            vizor_vault_protocol::RequestId::new([0x52 + index as u8; 32]),
            network,
            account.account_commitment,
            unsigned.pczt.clone(),
        )
        .unwrap();
        let payment = SigningRoundRequest::new(
            LogicalOperationId::new([0x37; 32]),
            network,
            account.account_commitment,
            vec![SigningRoundRequestChild::new(0, request)],
        )
        .unwrap();
        let policy = vizor_vault_core::spend::SpendPolicy::provisional_exact(
            network,
            vizor_vault_core::SupportedConsensusBranch::Nu8,
        );
        let begun = super::prepare_request(
            payment,
            policy,
            super::SigningRoundLimits::for_signing_request().unwrap(),
        )
        .unwrap();
        let binding = super::review(begun.review()).unwrap().review_binding();
        let lease = super::approve(begun.review(), binding, NOW_MS)
            .unwrap()
            .lease;
        let result = super::finish(lease, selection.payload.as_slice(), NOW_MS).unwrap();
        assert!(super::redisplay(&result.response, NOW_MS).is_ok());
        super::terminal_cancel(begun.terminal_cancel()).unwrap();
        assert_retired();
    }
}

#[test]
fn keys_taken_from_the_qr_sign_as_key_origins() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    spend_from_qr_keys(&selection, "");
    open_hidden_vault(&selection);
    spend_from_qr_keys(&selection, HIDDEN);
}

#[test]
fn argument_refusals_consume_the_reveal_grant_once() {
    use crate::pq_transparent_api::grant_reveal_for_test as grant;
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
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
