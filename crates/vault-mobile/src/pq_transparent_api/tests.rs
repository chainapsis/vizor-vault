use super::*;
use crate::{VaultNativeToken, vault_pq_transparent_signing_policy_set as set_policy};
use vault_protocol::{AccountCommitment, RequestId};
use vault_store::native_vault::{VaultDraft, WORD_COUNT};
use vault_test_host::pq_wallet::{PqWallet, Receiver, Unsigned};
use zeroize::Zeroizing;

const GENERATION: [u8; 32] = [1; 32];

fn public_vault(network: NetworkId) -> VaultMaterial {
    // Published entropy-zero BIP39 vector with no funds.
    let mut words = [0; WORD_COUNT];
    words[23] = 102;
    VaultDraft::restore_for_network(&words, network)
        .unwrap()
        .complete_restore()
        .unwrap()
}

/// Installs the public vault on Mainnet, where every process starts.
fn install() -> Zeroizing<Vec<u8>> {
    let record = public_vault(NetworkId::Mainnet)
        .protected_payload()
        .unwrap();
    crate::install_viewing_for_test(record.as_slice());
    Zeroizing::new(record.to_vec())
}

/// Uses the production network switch.
fn select(network: NetworkId, record: &[u8]) {
    // SAFETY: The test arrays remain readable for each exact call.
    let begun = unsafe {
        crate::vault_network_switch_begin(network as u32, GENERATION.as_ptr(), GENERATION.len())
    };
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    if begun.requires_read == 1 {
        prepare(begun.token, record);
    }
    assert_eq!(
        crate::vault_network_switch_commit(begun.token),
        VaultNativeStatus::Ok
    );
    assert_eq!(selected_network(), network);
}

fn prepare(token: VaultNativeToken, record: &[u8]) {
    assert_eq!(
        // SAFETY: The test record remains readable for the exact call.
        unsafe { crate::vault_network_switch_prepare(token, record.as_ptr(), record.len()) },
        VaultNativeStatus::Ok
    );
}

fn enable(enabled: bool) {
    assert_eq!(set_policy(u32::from(enabled)), VaultNativeStatus::Ok);
}

fn account(network: NetworkId) -> AccountCommitment {
    public_vault(network)
        .account_export()
        .unwrap()
        .account_commitment
}

fn unsigned(passphrase: &str) -> Unsigned {
    let wallet = PqWallet::public(passphrase).unwrap();
    wallet.build(&wallet.payment().unwrap()).unwrap()
}

fn body(network: NetworkId, account: AccountCommitment, unsigned: &Unsigned) -> Vec<u8> {
    PqTransparentRequest::new(
        RequestId::new([0x51; 32]),
        network,
        account,
        &unsigned.pczt,
        &[&unsigned.funding[0]],
    )
    .unwrap()
    .encode()
    .unwrap()
    .to_vec()
}

fn testnet_body(unsigned: &Unsigned) -> Vec<u8> {
    body(NetworkId::Testnet, account(NetworkId::Testnet), unsigned)
}

fn refused(result: Result<PqReviewed, VaultNativeStatus>) -> VaultNativeStatus {
    match result {
        Ok(_) => VaultNativeStatus::Ok,
        Err(status) => status,
    }
}

#[test]
fn a_reviewed_request_signs_into_the_wallets_own_transaction() {
    let _guard = crate::lock_process_owner_for_test();
    let record = install();
    select(NetworkId::Testnet, &record);
    enable(true);
    let unsigned = unsigned("");
    let reviewed = review(&record, None, &testnet_body(&unsigned)).unwrap();
    assert_eq!(reviewed.review().fee(), unsigned.fee);
    let approved = reviewed.review().hash();
    let response = reviewed.sign(&record, None, approved).unwrap();
    let [signature] = response.signatures() else {
        panic!("one signature");
    };
    assert_eq!(
        unsigned
            .complete(&[(signature.input_index(), signature.signature())])
            .unwrap(),
        PqWallet::public("")
            .unwrap()
            .sign_itself(&unsigned)
            .unwrap()
    );
}

#[test]
fn the_setting_off_refuses_before_review() {
    let _guard = crate::lock_process_owner_for_test();
    let record = install();
    select(NetworkId::Testnet, &record);
    let valid = testnet_body(&unsigned(""));
    // Off by default, before any request byte or record byte is read.
    for (record, body) in [(&record[..], &valid[..]), (&[], &[])] {
        assert_eq!(
            refused(review(record, None, body)),
            VaultNativeStatus::PqTransparentSigningDisabled
        );
    }
    // The request itself was good.
    enable(true);
    assert_eq!(
        refused(review(&record, None, &valid)),
        VaultNativeStatus::Ok
    );
    enable(false);
    assert_eq!(
        refused(review(&record, None, &valid)),
        VaultNativeStatus::PqTransparentSigningDisabled
    );
}

#[test]
fn turning_the_setting_off_after_review_refuses_signing() {
    let _guard = crate::lock_process_owner_for_test();
    let record = install();
    select(NetworkId::Testnet, &record);
    let valid = testnet_body(&unsigned(""));
    for back_on in [false, true] {
        enable(true);
        let reviewed = review(&record, None, &valid).unwrap();
        let approved = reviewed.review().hash();
        enable(false);
        enable(back_on);
        // The empty record shows that the refusal precedes custody.
        assert_eq!(
            reviewed.sign(&[], None, approved).unwrap_err(),
            VaultNativeStatus::PqTransparentSigningDisabled
        );
    }
}

#[test]
fn mainnet_is_refused_at_review_and_at_signing() {
    let _guard = crate::lock_process_owner_for_test();
    let record = install();
    enable(true);
    let unsigned = unsigned("");
    let testnet = testnet_body(&unsigned);
    let mainnet = body(NetworkId::Mainnet, account(NetworkId::Mainnet), &unsigned);
    // Mainnet selected.
    for body in [&testnet, &mainnet] {
        assert_eq!(
            refused(review(&record, None, body)),
            VaultNativeStatus::NetworkMismatch
        );
    }
    // Testnet selected, Mainnet request.
    select(NetworkId::Testnet, &record);
    assert_eq!(
        refused(review(&record, None, &mainnet)),
        VaultNativeStatus::NetworkMismatch
    );
    // Reviewed on Testnet, then Mainnet selected before signing.
    let reviewed = review(&record, None, &testnet).unwrap();
    let approved = reviewed.review().hash();
    select(NetworkId::Mainnet, &record);
    assert_eq!(
        reviewed.sign(&[], None, approved).unwrap_err(),
        VaultNativeStatus::NetworkMismatch
    );
    // The seed owner refuses Mainnet by itself as well.
    let request = PqTransparentRequest::decode(&testnet).unwrap();
    let refusal = VaultPqError::Request(PqError::WrongNetwork);
    assert_eq!(
        public_vault(NetworkId::Mainnet)
            .review_pq_transparent(None, &request)
            .unwrap_err(),
        refusal
    );
    assert_eq!(
        public_vault(NetworkId::Mainnet)
            .sign_pq_transparent(None, &request, approved)
            .unwrap_err(),
        refusal
    );
}

#[test]
fn only_the_observed_review_and_the_requested_account_sign() {
    let _guard = crate::lock_process_owner_for_test();
    let record = install();
    select(NetworkId::Testnet, &record);
    enable(true);
    let valid = testnet_body(&unsigned(""));
    assert_eq!(
        review(&record, None, &valid)
            .unwrap()
            .sign(&record, None, ReviewHash::new([0; 32]))
            .unwrap_err(),
        VaultNativeStatus::BindingMismatch
    );
    // The hidden wallet is another account: neither reviews the other's request.
    let hidden = NativePassphrase::from_utf8(Zeroizing::new(b"public fixture".to_vec())).unwrap();
    assert_eq!(
        refused(review(&record, Some(&hidden), &valid)),
        VaultNativeStatus::BindingMismatch
    );
    let reviewed = review(&record, None, &valid).unwrap();
    let approved = reviewed.review().hash();
    assert_eq!(
        reviewed.sign(&record, Some(&hidden), approved).unwrap_err(),
        VaultNativeStatus::BindingMismatch
    );
    let hidden_account = public_vault(NetworkId::Testnet)
        .account_export_with_passphrase(&hidden)
        .unwrap()
        .account_commitment;
    let hidden_body = body(
        NetworkId::Testnet,
        hidden_account,
        &unsigned("public fixture"),
    );
    assert_eq!(
        refused(review(&record, None, &hidden_body)),
        VaultNativeStatus::BindingMismatch
    );
    let reviewed = review(&record, Some(&hidden), &hidden_body).unwrap();
    let approved = reviewed.review().hash();
    reviewed.sign(&record, Some(&hidden), approved).unwrap();
}

#[test]
fn refusals_use_existing_statuses() {
    let _guard = crate::lock_process_owner_for_test();
    let record = install();
    select(NetworkId::Testnet, &record);
    enable(true);
    let wallet = PqWallet::public("").unwrap();
    let mut ironwood = wallet.payment().unwrap();
    ironwood.outputs[0].to = Receiver::Ironwood;
    let ironwood = testnet_body(&wallet.build(&ironwood).unwrap());
    let valid = testnet_body(&unsigned(""));
    let trailing = [&valid[..], &[0]].concat();
    let oversized = vec![0; vault_protocol::MAX_ENVELOPE_BYTES + 1];
    for (body, expected) in [
        (&ironwood, VaultNativeStatus::UnsupportedRequest),
        (&trailing, VaultNativeStatus::InvalidInput),
        (&oversized, VaultNativeStatus::ResourceLimit),
    ] {
        assert_eq!(refused(review(&record, None, body)), expected);
    }
}
