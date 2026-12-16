//! A post-quantum payment, or a move of the account's own coins to or from a
//! post-quantum key, through the entry points that native code calls.

#[path = "tests/pq_admission.rs"]
mod admission;

#[path = "pq_approval_tests.rs"]
mod approval;

#[path = "pq_store_approval_tests.rs"]
mod store_approval;

use super::fixture_tests::{InstalledSelection, public_bip39_vault};
use super::tests::install_one_time_testnet_selection as install_testnet;
use super::*;
use crate::{VaultMobileBuffer, VaultNativeToken, VaultRoundResponseHandle};
use qrcode::{Color, EcLevel, QrCode};
use serde_json::Value;
use vault_protocol::{
    ReassemblyLifetime, RequestId, ReviewHash, UrFragmentEncoder,
    pq_transparent::{
        PqTransparentReassembler, PqTransparentReceiveStatus, PqTransparentRequest,
        PqTransparentResponse,
    },
};
use vault_store::native_vault::pq_transparent::{PqError, VaultPqError};
use vault_test_host::pq_wallet::{
    COIN_VALUE, Origin, Output, Payment, PqWallet, Receiver, SEND_VALUE, Unsigned,
};

#[path = "tests/pq_contract.rs"]
mod adapter_contract;

type Refusal = VaultNativeStatus;

/// Already in NFKD, so the wallet and the vault derive the same seed from it.
pub(super) const HIDDEN: &str = "Cafe\u{301}";

fn check(status: VaultNativeStatus) -> Result<(), Refusal> {
    match status {
        VaultNativeStatus::Ok => Ok(()),
        status => Err(status),
    }
}

#[test]
fn pq_scan_requires_no_signing_setting_and_keeps_one_time_off() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let reviewed = review(&request(0x61, &unsigned())).unwrap();
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::one_time_policy::POLICY.capture(true),
        Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
    );
}

pub(super) fn wallet() -> PqWallet {
    PqWallet::public("").unwrap()
}

fn unsigned() -> Unsigned {
    wallet().build(&wallet().payment().unwrap()).unwrap()
}

/// Two ordinary coins to the wallet's own post-quantum key, with change to the first.
fn move_in(wallet: &PqWallet) -> Unsigned {
    let mut payment = wallet.move_in(2).unwrap();
    payment.outputs.push(Output {
        to: wallet.own_address(0, 0).unwrap(),
        value: Some(SEND_VALUE),
        origin: None,
    });
    wallet.build(&payment).unwrap()
}

/// A coin to the wallet's own transparent address.
fn move_out(wallet: &PqWallet) -> Unsigned {
    wallet.build(&wallet.move_out(0, 0).unwrap()).unwrap()
}

/// A coin to the wallet's own shielded address.
fn shielding(wallet: &PqWallet) -> Unsigned {
    wallet.build(&wallet.shield().unwrap()).unwrap()
}

/// A good request of each kind.
fn each_kind() -> [Unsigned; 4] {
    actions_for(&wallet())
}

fn actions_for(wallet: &PqWallet) -> [Unsigned; 4] {
    [
        wallet.build(&wallet.payment().unwrap()).unwrap(),
        move_in(wallet),
        move_out(wallet),
        shielding(wallet),
    ]
}

pub(super) fn testnet_account(passphrase: Option<&str>) -> AccountCommitment {
    account_for(NetworkId::Testnet, passphrase)
}

fn account_for(network: NetworkId, passphrase: Option<&str>) -> AccountCommitment {
    let material = public_bip39_vault(network);
    match passphrase {
        None => material.account_export(),
        Some(passphrase) => {
            let passphrase = vault_store::passphrase::NativePassphrase::from_utf8(Zeroizing::new(
                passphrase.as_bytes().to_vec(),
            ))
            .unwrap();
            material.account_export_with_passphrase(&passphrase)
        }
    }
    .unwrap()
    .account_commitment
}

/// Opens the hidden vault as native code does.
pub(super) fn open_hidden_vault(selection: &InstalledSelection) {
    let begun = crate::vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    // SAFETY: The passphrase and the public record remain readable for each call.
    unsafe {
        assert_eq!(
            crate::vault_passphrase_context_submit(
                begun.context.clone(),
                HIDDEN.as_ptr(),
                HIDDEN.len(),
                HIDDEN.as_ptr(),
                HIDDEN.len(),
            ),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            crate::vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                selection.payload.as_ptr(),
                selection.payload.len(),
            ),
            VaultNativeStatus::Ok
        );
    }
    assert_eq!(
        crate::vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
}

fn request_for(
    id: u8,
    network: NetworkId,
    account: AccountCommitment,
    unsigned: &Unsigned,
) -> PqTransparentRequest {
    let funding: Vec<&[u8]> = unsigned.funding.iter().map(Vec::as_slice).collect();
    PqTransparentRequest::new(
        RequestId::new([id; 32]),
        network,
        account,
        &unsigned.pczt,
        &funding,
    )
    .unwrap()
}

fn request(id: u8, unsigned: &Unsigned) -> PqTransparentRequest {
    request_for(id, NetworkId::Testnet, testnet_account(None), unsigned)
}

fn fragments(request: &PqTransparentRequest) -> Vec<String> {
    let mut encoder = UrFragmentEncoder::for_pq_transparent_request(request, 200).unwrap();
    let count = encoder.fragment_count();
    assert!(count > 1);
    (0..count)
        .map(|_| encoder.next_fragment().unwrap())
        .collect()
}

fn frame(scan: VaultNativeToken, fragment: &str) -> Result<(), Refusal> {
    // SAFETY: The fragment remains readable for this call.
    let result = unsafe { crate::vault_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
    match result.status {
        VaultNativeStatus::Pending => Ok(()),
        status => check(status),
    }
}

/// Scans every frame as the camera does, from a neutral scan.
fn scan(request: &PqTransparentRequest) -> Result<VaultNativeToken, Refusal> {
    let neutral = crate::vault_unified_scan_begin();
    assert_eq!(neutral.status, VaultNativeStatus::Ok);
    let fragments = fragments(request);
    // SAFETY: The fragment remains readable for this call.
    let adopted = unsafe {
        crate::vault_unified_scan_adopt_round(
            neutral.lease,
            fragments[0].as_ptr(),
            fragments[0].len(),
        )
    };
    if adopted.status != VaultNativeStatus::Pending {
        assert_eq!(adopted.scan.bytes, [0; 32]);
        return Err(adopted.status);
    }
    for fragment in &fragments[1..] {
        frame(adopted.scan.clone(), fragment)?;
    }
    Ok(adopted.scan)
}

pub(super) struct Reviewed {
    outcome: u32,
    review: VaultNativeToken,
    request_retire: VaultNativeToken,
    pub(super) terminal_cancel: VaultNativeToken,
    response: VaultRoundResponseHandle,
}

fn acknowledge(scan: VaultNativeToken) -> Result<Reviewed, Refusal> {
    let hidden = crate::vault_round_camera_stopped(scan);
    check(hidden.status)?;
    let result = crate::vault_round_acknowledge_hidden(hidden.hidden);
    check(result.status)?;
    Ok(Reviewed {
        outcome: result.outcome,
        review: result.review,
        request_retire: result.request_retire,
        terminal_cancel: result.terminal_cancel,
        response: result.response,
    })
}

fn review(request: &PqTransparentRequest) -> Result<Reviewed, Refusal> {
    acknowledge(scan(request)?)
}

pub(super) fn take(buffer: VaultMobileBuffer) -> Vec<u8> {
    // SAFETY: The buffer was returned by the library, is copied here, and is
    // freed exactly once.
    unsafe {
        let bytes = std::slice::from_raw_parts(buffer.data, buffer.len).to_vec();
        crate::vault_mobile_free(buffer);
        bytes
    }
}

impl Reviewed {
    /// What native code hands to Flutter, and the binding it approves.
    fn shown(&self) -> Result<(Value, [u8; 32]), Refusal> {
        let result = crate::vault_custody_round_review(self.review.clone());
        check(result.status)?;
        Ok((
            serde_json::from_slice(&take(result.review_json)).unwrap(),
            result.review_binding,
        ))
    }

    fn approve(&self) -> Result<VaultNativeToken, Refusal> {
        let (_, binding) = self.shown()?;
        self.approve_observed(&binding)
    }

    fn approve_observed(&self, binding: &[u8; 32]) -> Result<VaultNativeToken, Refusal> {
        // SAFETY: The binding remains readable for this call.
        let result = unsafe {
            crate::vault_round_approve(self.review.clone(), binding.as_ptr(), binding.len())
        };
        check(result.status)?;
        Ok(result.lease)
    }
}

fn finish_with(
    lease: VaultNativeToken,
    selection: &InstalledSelection,
) -> Result<VaultRoundResponseHandle, Refusal> {
    // SAFETY: The public fixture record remains readable for this call.
    let result = unsafe {
        crate::vault_custody_round_finish(
            lease,
            selection.payload.as_ptr(),
            selection.payload.len(),
        )
    };
    check(result.status)?;
    Ok(result.response)
}

pub(super) fn sign(
    request: &PqTransparentRequest,
    selection: &InstalledSelection,
) -> Result<(Reviewed, VaultRoundResponseHandle), Refusal> {
    let reviewed = review(request)?;
    let response = finish_with(reviewed.approve()?, selection)?;
    Ok((reviewed, response))
}

/// The metadata native code receives, and the response bytes it never sees.
fn responded(handle: VaultRoundResponseHandle) -> (Value, Vec<u8>) {
    let shown = crate::vault_round_redisplay(handle);
    assert_eq!(shown.status, VaultNativeStatus::Ok);
    let metadata: Value = serde_json::from_slice(&take(shown.metadata_json)).unwrap();
    let owner = OWNER.get().unwrap().lock().unwrap();
    let SessionState::Round(round) = &owner.state else {
        panic!("round owner")
    };
    let RoundSession::Responded(responded) = round.as_ref() else {
        panic!("response")
    };
    let canonical = responded.value.response.response.canonical_response();
    (metadata, canonical.to_vec())
}

/// Reads one displayed frame, which must show exactly this fragment.
fn assert_frame_shows(
    handle: &VaultRoundResponseHandle,
    (slot, count): (u32, usize),
    fragment: &str,
) {
    let shown = crate::vault_round_response_frame(handle.clone(), slot);
    assert_eq!(shown.status, VaultNativeStatus::Ok);
    assert_eq!((shown.index, shown.frame_count), (slot, count as u32));
    // Frames are drawn in uppercase, which a QR code stores in fewer modules.
    let qr =
        QrCode::with_error_correction_level(fragment.to_ascii_uppercase(), EcLevel::M).unwrap();
    assert_eq!(shown.side as usize, qr.width());
    let modules: Vec<u8> = qr
        .into_colors()
        .into_iter()
        .map(|color| if color == Color::Dark { b'1' } else { b'0' })
        .collect();
    assert_eq!(take(shown.modules), modules);
}

/// Reads every displayed frame. The modules must be those of the response's own
/// fragments, and the fragments must reassemble into a response.
pub(super) fn displayed(handle: VaultRoundResponseHandle) -> (Value, PqTransparentResponse) {
    displayed_in(handle, &[(600, 14), (200, 40), (100, 79)])
}

/// The same, in cycles of this fragment size and count.
fn displayed_in(
    handle: VaultRoundResponseHandle,
    cycles: &[(usize, usize)],
) -> (Value, PqTransparentResponse) {
    let (metadata, canonical) = responded(handle.clone());
    let response = PqTransparentResponse::decode(&canonical).unwrap();
    let mut slot = 0;
    for &(size, count) in cycles {
        let mut encoder = UrFragmentEncoder::for_pq_transparent_response(&response, size).unwrap();
        assert_eq!(encoder.fragment_count(), count);
        let mut reassembler = PqTransparentReassembler::responses(ReassemblyLifetime::Untimed);
        let mut reassembled = None;
        for _ in 0..count {
            let fragment = encoder.next_fragment().unwrap();
            assert!(fragment.starts_with("ur:vv-pq-response/"));
            assert_frame_shows(&handle, (slot, count), &fragment);
            if let PqTransparentReceiveStatus::Complete(value) =
                reassembler.receive(&fragment, Duration::ZERO).unwrap()
            {
                reassembled = Some(value);
            }
            slot += 1;
        }
        assert_eq!(reassembled.as_ref(), Some(&response));
    }
    // The primary playback continues with its repair tail.
    let encoder = UrFragmentEncoder::for_pq_transparent_response(&response, cycles[0].0).unwrap();
    let slot = assert_repair_tail_shows(&handle, slot, &encoder, cycles);
    assert_ne!(
        crate::vault_round_response_frame(handle, slot).status,
        VaultNativeStatus::Ok
    );
    (metadata, response)
}

/// Reads the start and end of the repair tail that follows the cycles from `start`, which
/// must show the encoder's scheduled fragments. Returns the slot after the tail.
pub(super) fn assert_repair_tail_shows(
    handle: &VaultRoundResponseHandle,
    start: u32,
    encoder: &UrFragmentEncoder,
    cycles: &[(usize, usize)],
) -> u32 {
    let count = encoder.fragment_count();
    let tail = encoder
        .repair_tail(
            vault_protocol::signing_response_repair_budget(
                count,
                &cycles[1..].iter().map(|cycle| cycle.1).collect::<Vec<_>>(),
            )
            .unwrap(),
        )
        .unwrap();
    let interval = vault_protocol::repair_interval(count);
    let checked =
        (0..tail.len()).filter(|position| *position < 2 * interval || *position + 1 == tail.len());
    for position in checked {
        let fragment = encoder.fragment_with_sequence(tail[position]).unwrap();
        assert_frame_shows(handle, (start + position as u32, count), &fragment);
    }
    start + tail.len() as u32
}

pub(super) fn completes(unsigned: &Unsigned, response: &PqTransparentResponse, wallet: &PqWallet) {
    let signatures: Vec<_> = response
        .signatures()
        .iter()
        .map(|signature| (signature.input_index(), signature.signature()))
        .collect();
    assert_eq!(
        unsigned.complete(&signatures).unwrap(),
        wallet.sign_itself(unsigned).unwrap()
    );
}

/// Upstream accepts the response to [`shielding`], and a scan finds the one note.
fn completes_shielding(unsigned: &Unsigned, response: &PqTransparentResponse, wallet: &PqWallet) {
    let [signature] = response.signatures() else {
        panic!("one signature")
    };
    let transaction = unsigned
        .complete(&[(signature.input_index(), signature.signature())])
        .unwrap();
    let values: Vec<u64> = wallet
        .received(&transaction)
        .unwrap()
        .iter()
        .map(|(_, value, _)| *value)
        .collect();
    assert_eq!(values, [COIN_VALUE - unsigned.fee]);
}

/// The response to [`move_in`].
fn displayed_move_in(handle: VaultRoundResponseHandle) -> (Value, PqTransparentResponse) {
    displayed_in(handle, &[(600, 1), (200, 2), (100, 3)])
}

/// The seed's own transparent keys, through upstream, make the same signatures.
fn completes_move_in(unsigned: &Unsigned, response: &PqTransparentResponse, wallet: &PqWallet) {
    let (signatures, transaction) = wallet.sign_coins_itself(unsigned).unwrap();
    let returned: Vec<[u8; 64]> = response
        .transparent_signatures()
        .iter()
        .map(|value| value.signature)
        .collect();
    assert_eq!(returned, signatures);
    assert_eq!(unsigned.complete_coins(&returned).unwrap(), transaction);
}

/// No request, response or pending work remains, and the next scan is admitted.
pub(super) fn assert_retired() {
    assert!(matches!(
        OWNER.get().unwrap().lock().unwrap().state,
        SessionState::Idle
    ));
    let viewing = viewing_api::owner().lock().unwrap();
    assert!(viewing.round.accepted.is_none() && viewing.round.closing.is_none());
    assert_eq!(viewing.round.worker_count(), 0);
    drop(viewing);
    let neutral = crate::vault_unified_scan_begin();
    assert_eq!(neutral.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_native_cancel_handle(neutral.lease),
        VaultNativeStatus::Ok
    );
}

#[test]
fn a_scanned_payment_is_reviewed_signed_and_shown() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let unsigned = unsigned();
    let request = request(0x51, &unsigned);
    let reviewed = review(&request).unwrap();
    assert_eq!(reviewed.outcome, 1);
    let (shown, binding) = reviewed.shown().unwrap();

    // The carrier still owns the same lease, binding and geometry.
    let digest = hex::encode(request.request_digest().as_bytes());
    assert_eq!(shown["schema_version"], 1);
    assert_eq!(shown["profile"], "signing_request");
    assert_eq!(shown["purpose"], "pq_transparent");
    assert_eq!(shown["operation_id"], hex::encode([0x51; 32]));
    assert_eq!(shown["request_digest"], digest);
    assert_eq!(shown["review_binding"], hex::encode(binding));
    assert_eq!(shown["member_count"], 1);
    assert_eq!(shown["network"], "testnet");
    assert_eq!(
        shown["account_commitment"],
        hex::encode(request.account_commitment().as_bytes())
    );
    assert_eq!(
        shown["projected_response_geometry"]["canonical_bytes"],
        7_890
    );
    assert_eq!(shown["projected_response_geometry"]["fragment_count"], 14);
    let content = &shown["content"];
    assert_eq!(content["fee_zat"], unsigned.fee);
    assert_eq!(content["total_leaving_zat"], COIN_VALUE);
    assert_eq!(content["action"], "send");
    assert_eq!(content["headline_zat"], COIN_VALUE - unsigned.fee);
    assert_eq!(content["network"], "testnet");
    assert!(content.get("members").is_none());
    assert!(content.get("pools").is_none());
    // Every output is shown; the claimed one says so.
    let outputs = content["outputs"].as_array().unwrap();
    assert_eq!(outputs.len(), 2);
    assert_eq!(outputs[0]["kind"], "transparent");
    assert_eq!(outputs[0]["amount_zat"], SEND_VALUE);
    assert_eq!(outputs[0]["role"], "recipient");
    assert_eq!(content["recipient_count"], 2);
    assert_eq!(outputs[0]["headline"], true);
    assert_eq!(outputs[1]["headline"], true);
    assert_eq!(outputs[1]["kind"], "pq_transparent");
    assert_eq!(outputs[1]["role"], "own_address_payment");
    assert!(outputs[1]["address"].as_str().unwrap().len() > 90);

    let erased = super::carrier::APPROVAL_LEASES_ERASED.load(std::sync::atomic::Ordering::SeqCst);
    let lease = reviewed.approve().unwrap();
    // The fresh post-quantum lease is generated into its erasing owner, which the
    // approval drops once the phase and the result hold their own copies.
    assert_eq!(
        super::carrier::APPROVAL_LEASES_ERASED.load(std::sync::atomic::Ordering::SeqCst),
        erased + 1
    );
    let handle = finish_with(lease, &selection).unwrap();
    let (metadata, response) = displayed(handle.clone());
    assert_eq!(metadata["kind"], "signingRoundResponse");
    assert_eq!(metadata["operationId"], shown["operation_id"]);
    assert_eq!(metadata["aggregateReviewHash"], shown["review_binding"]);
    assert_eq!(metadata["requestDigest"], shown["request_digest"]);
    assert!(metadata.get("acceptedPrefixDigest").is_none());
    assert!(metadata.get("roundIndex").is_none());
    assert_eq!(metadata["itemCount"], 1);
    assert_eq!(metadata["canonicalBytes"], 7_890);
    assert_eq!(metadata["frameCount"], 14);
    response.verify_binding(&request).unwrap();
    completes(&unsigned, &response, &wallet());

    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone()),
        VaultNativeStatus::Ok
    );
    assert_ne!(
        crate::vault_round_redisplay(handle).status,
        VaultNativeStatus::Ok
    );
    assert_retired();
}

#[test]
fn a_scanned_move_in_is_reviewed_signed_and_shown() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let unsigned = move_in(&wallet());
    let request = request(0x51, &unsigned);
    let reviewed = review(&request).unwrap();
    let (shown, _) = reviewed.shown().unwrap();

    assert_eq!(shown["purpose"], "pq_transparent");
    let geometry = &shown["projected_response_geometry"];
    assert_eq!(geometry["canonical_bytes"], 211);
    assert_eq!(geometry["fragment_count"], 1);
    let content = &shown["content"];
    assert_eq!(content["fee_zat"], unsigned.fee);
    // The external PQ payment and fee leave; only the proven transparent return is kept.
    assert_eq!(content["total_leaving_zat"], 2 * COIN_VALUE - SEND_VALUE);
    let kept = 2 * COIN_VALUE - unsigned.fee;
    assert_eq!(content["action"], "move_in");
    assert_eq!(content["input_kind"], "transparent");
    assert_eq!(content["input_zat"], 2 * COIN_VALUE);
    assert_eq!(content["kept_zat"], SEND_VALUE);
    assert_eq!(content["headline_zat"], kept - SEND_VALUE);
    assert_eq!(content["recipient_count"], 1);
    let outputs = content["outputs"].as_array().unwrap();
    assert_eq!(outputs.len(), 2);
    assert_eq!(outputs[0]["kind"], "transparent_change");
    assert_eq!(outputs[0]["amount_zat"], SEND_VALUE);
    assert_eq!(outputs[0]["role"], "verified_return");
    assert_eq!(outputs[1]["kind"], "pq_transparent");
    assert_eq!(outputs[1]["amount_zat"], kept - SEND_VALUE);
    assert_eq!(outputs[1]["role"], "own_address_payment");

    let handle = finish_with(reviewed.approve().unwrap(), &selection).unwrap();
    let (metadata, response) = displayed_move_in(handle);
    assert_eq!(metadata["itemCount"], 1);
    assert_eq!(metadata["canonicalBytes"], 211);
    assert_eq!(metadata["frameCount"], 1);
    response.verify_binding(&request).unwrap();
    completes_move_in(&unsigned, &response, &wallet());
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone()),
        VaultNativeStatus::Ok
    );
    assert_retired();
}

#[test]
fn a_move_in_warns_for_a_distant_input_address_even_without_an_output_path() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let wallet = wallet();
    let index = vault_protocol::TRANSPARENT_INDEX_WARNING_THRESHOLD + 1;
    let mut payment = wallet.move_in(2).unwrap();
    payment.coins[1] = wallet.coin(0, index).unwrap();
    payment.outputs.push(Output {
        to: wallet.own_address(0, index).unwrap(),
        value: Some(SEND_VALUE),
        origin: None,
    });
    let unsigned = wallet.build(&payment).unwrap();
    let request = request(0x51, &unsigned);
    let reviewed = review(&request).unwrap();
    let (shown, _) = reviewed.shown().unwrap();
    let content = &shown["content"];
    assert_eq!(content["outputs"][0]["role"], "verified_return");
    assert_eq!(content["kept_zat"], SEND_VALUE);
    assert_eq!(content["change_index_unusual"], true);

    let handle = finish_with(reviewed.approve().unwrap(), &selection).unwrap();
    let (_, response) = displayed_move_in(handle);
    response.verify_binding(&request).unwrap();
    completes_move_in(&unsigned, &response, &wallet);
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_retired();
}

#[test]
fn a_scanned_move_out_is_reviewed_signed_and_shown() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let wallet = wallet();
    let unsigned = move_out(&wallet);
    let good = request(0x51, &unsigned);
    let reviewed = review(&good).unwrap();
    let (shown, _) = reviewed.shown().unwrap();

    assert_eq!(shown["purpose"], "pq_transparent");
    let content = &shown["content"];
    // Only the fee leaves.
    let kept = COIN_VALUE - unsigned.fee;
    assert_eq!(content["total_leaving_zat"], unsigned.fee);
    assert_eq!(content["change_index_unusual"], false);
    assert_eq!(content["kept_zat"], kept);
    assert_eq!(content["action"], "move_out");
    assert_eq!(content["input_kind"], "pq_transparent");
    assert_eq!(content["headline_zat"], kept);
    let outputs = content["outputs"].as_array().unwrap();
    assert_eq!(outputs.len(), 1);
    assert_eq!(outputs[0]["kind"], "transparent_change");
    assert_eq!(outputs[0]["amount_zat"], kept);
    assert_eq!(outputs[0]["role"], "verified_return");

    let handle = finish_with(reviewed.approve().unwrap(), &selection).unwrap();
    let (_, response) = displayed(handle);
    response.verify_binding(&good).unwrap();
    completes(&unsigned, &response, &wallet);
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone()),
        VaultNativeStatus::Ok
    );
    assert_retired();

    // An address of ours that a restored wallet may not look for.
    let distant = wallet.move_out(0, 1_001).unwrap();
    let distant = review(&request(0x52, &wallet.build(&distant).unwrap())).unwrap();
    let (shown, _) = distant.shown().unwrap();
    assert_eq!(shown["content"]["change_index_unusual"], true);
    assert_eq!(
        crate::vault_round_terminal_cancel(distant.terminal_cancel),
        VaultNativeStatus::Ok
    );
}

#[test]
fn a_scanned_shielding_is_reviewed_signed_and_shown() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let wallet = wallet();
    let unsigned = shielding(&wallet);
    let request = request(0x51, &unsigned);
    let reviewed = review(&request).unwrap();
    let (shown, _) = reviewed.shown().unwrap();

    assert_eq!(shown["purpose"], "pq_transparent");
    let content = &shown["content"];
    // Only the fee leaves.
    let kept = COIN_VALUE - unsigned.fee;
    assert_eq!(content["total_leaving_zat"], unsigned.fee);
    assert_eq!(content["fee_above_standard"], false);
    assert_eq!(content["kept_zat"], kept);
    assert_eq!(content["action"], "shielding");
    assert_eq!(content["input_kind"], "pq_transparent");
    assert_eq!(content["headline_zat"], kept);
    let outputs = content["outputs"].as_array().unwrap();
    assert_eq!(outputs.len(), 1);
    assert_eq!(outputs[0]["kind"], "shielded");
    assert_eq!(outputs[0]["amount_zat"], kept);
    assert_eq!(outputs[0]["role"], "verified_return");
    assert!(
        outputs[0]["address"]
            .as_str()
            .unwrap()
            .starts_with("utest1")
    );

    let handle = finish_with(reviewed.approve().unwrap(), &selection).unwrap();
    // One post-quantum signature, as for any payment.
    let (_, response) = displayed(handle);
    response.verify_binding(&request).unwrap();
    completes_shielding(&unsigned, &response, &wallet);
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone()),
        VaultNativeStatus::Ok
    );
    assert_retired();
}

#[test]
fn a_shown_response_is_replayed_and_then_replaced_like_a_round() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let unsigned = unsigned();
    let first = request(0x51, &unsigned);
    let (_, response) = sign(&first, &selection).unwrap();
    let rescan = |request: &PqTransparentRequest| {
        let begun = crate::vault_custody_round_scan_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        for fragment in fragments(request) {
            frame(begun.scan.clone(), &fragment).unwrap();
        }
        acknowledge(begun.scan).unwrap()
    };
    let replayed = rescan(&first);
    assert_eq!(replayed.outcome, 2);
    assert_eq!(replayed.response.display.bytes, response.display.bytes);
    let (_, shown) = displayed(replayed.response);
    completes(&unsigned, &shown, &wallet());

    let second = request(0x52, &unsigned);
    let replaced = rescan(&second);
    assert_eq!(replaced.outcome, 3);
    let response = finish_with(replaced.approve().unwrap(), &selection).unwrap();
    let (_, shown) = displayed(response);
    shown.verify_binding(&second).unwrap();
    assert_eq!(
        crate::vault_round_terminal_cancel(replaced.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_retired();
}

fn install_on(network: NetworkId) -> InstalledSelection {
    let selection = match network {
        NetworkId::Mainnet => super::fixture_tests::install_base_selection(),
        NetworkId::Testnet => install_testnet(),
    };
    assert_eq!(crate::selected_network(), network);
    selection
}

fn signing_activity() -> ((usize, usize, usize), usize, usize) {
    (
        test_activity::counts(),
        viewing_api::wallet_selection::reopen_attempts_on_this_thread(),
        vault_store::native_vault::seed_derivations_on_this_thread(),
    )
}

fn defer_scan(scan: VaultNativeToken) -> crate::VaultRoundPreparedResult {
    let hidden = crate::vault_round_camera_stopped(scan);
    assert_eq!(hidden.status, VaultNativeStatus::Ok);
    let prepared = crate::vault_round_prepare_hidden(hidden.hidden);
    assert_eq!(prepared.status, VaultNativeStatus::Ok);
    prepared
}

fn commit_observed(
    candidate: &VaultNativeToken,
    binding: &[u8; 32],
) -> crate::VaultRoundCommitResult {
    let token = candidate.clone();
    // SAFETY: The fixed-size binding stays readable and unchanged throughout the call.
    unsafe { crate::vault_round_commit_prepared(token, binding.as_ptr(), binding.len()) }
}

fn check_candidate(
    prepared: &crate::VaultRoundPreparedResult,
    request: &PqTransparentRequest,
    unsigned: &Unsigned,
    action: &str,
) -> Zeroizing<Vec<u8>> {
    assert!(prepared.response.display.bytes == [0; 32]);
    assert!(prepared.response.acknowledgement.bytes == [0; 32]);
    let token = &prepared.candidate;
    let state = crate::vault_round_prepared_state(token.clone());
    assert_eq!((state.status, state.state), (VaultNativeStatus::Ok, 1));
    assert!(state.review.bytes == [0; 32]);
    let snapshot = crate::vault_round_prepared_review(token.clone());
    assert_eq!(snapshot.status, VaultNativeStatus::Ok);
    let bytes = Zeroizing::new(take(snapshot.review_json));
    assert_eq!(bytes.len(), prepared.review_bytes as usize);
    assert!(snapshot.review == *token);
    let binding = snapshot.review_binding;
    let expected = viewing_api::snapshot()
        .unwrap()
        .identity
        .review_pq_transparent(request)
        .unwrap();
    assert!(binding == prepared.review_binding && binding == *expected.hash().as_bytes());
    let shown: Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(shown["schema_version"], 1);
    assert_eq!(shown["profile"], "signing_request");
    assert_eq!(shown["purpose"], "pq_transparent");
    assert!(shown["operation_id"] == hex::encode(request.request_id().as_bytes()));
    assert!(shown["request_digest"] == hex::encode(request.request_digest().as_bytes()));
    assert!(shown["review_binding"] == hex::encode(binding));
    let account = request.account_commitment();
    for layer in [&shown, &shown["content"]] {
        assert_eq!(layer["network"], "mainnet");
        assert!(layer["account_commitment"] == hex::encode(account.as_bytes()));
    }
    assert_eq!(shown["content"]["action"], action);
    assert_eq!(shown["content"]["fee_zat"], unsigned.fee);
    let geometry = &shown["projected_response_geometry"];
    let (size, frames) = match action {
        "send" => (7_890, 14),
        "move_in" => (211, 1),
        _ => panic!("unexpected deferred action"),
    };
    assert_eq!(geometry["canonical_bytes"], size);
    assert_eq!(geometry["fragment_count"], frames);

    // A snapshot names the candidate, never an approval capability.
    // SAFETY: The native binding stays readable and unchanged for this call.
    let denied =
        unsafe { crate::vault_round_approve(snapshot.review, binding.as_ptr(), binding.len()) };
    assert_eq!(denied.status, VaultNativeStatus::Pending);
    assert!(denied.lease.bytes == [0; 32]);
    let mut wrong = binding;
    wrong[0] ^= 1;
    assert_eq!(
        commit_observed(token, &wrong).status,
        VaultNativeStatus::BindingMismatch
    );
    let state = crate::vault_round_prepared_state(token.clone());
    assert_eq!((state.status, state.state), (VaultNativeStatus::Ok, 1));
    bytes
}

fn commit_candidate(prepared: crate::VaultRoundPreparedResult, bytes: &[u8]) -> Reviewed {
    let token = &prepared.candidate;
    let binding = &prepared.review_binding;
    let committed = commit_observed(token, binding);
    assert_eq!(
        (committed.status, committed.state),
        (VaultNativeStatus::Ok, 2)
    );
    assert!(committed.review != *token && committed.review.bytes != [0; 32]);
    assert!(committed.request_retire == prepared.request_retire);
    assert!(committed.terminal_cancel == prepared.terminal_cancel);
    for receipt in [
        crate::vault_round_prepared_state(token.clone()),
        commit_observed(token, binding),
    ] {
        assert_eq!((receipt.status, receipt.state), (VaultNativeStatus::Ok, 2));
        assert!(receipt.review == committed.review);
        assert!(receipt.request_retire == committed.request_retire);
        assert!(receipt.terminal_cancel == committed.terminal_cancel);
    }
    let review = crate::vault_custody_round_review(committed.review.clone());
    assert_eq!(review.status, VaultNativeStatus::Ok);
    assert!(Zeroizing::new(take(review.review_json)).as_slice() == bytes);
    assert!(review.review_binding == *binding);
    Reviewed {
        outcome: prepared.outcome,
        review: committed.review,
        request_retire: committed.request_retire,
        terminal_cancel: committed.terminal_cancel,
        response: prepared.response,
    }
}

#[test]
fn mainnet_deferred_payment_commits_once() {
    let _guard = crate::lock_process_owner_for_test();
    let network = NetworkId::Mainnet;
    let selection = install_on(network);
    let wallet = PqWallet::public_on(network, "").unwrap();
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    let request = request_for(0x51, network, selection.account_commitment, &unsigned);
    let before = signing_activity();
    let prepared = defer_scan(scan(&request).unwrap());
    assert_eq!(prepared.outcome, 1);
    let bytes = check_candidate(&prepared, &request, &unsigned, "send");
    assert_eq!(signing_activity(), before);
    let binding = prepared.review_binding;
    let reviewed = commit_candidate(prepared, &bytes);
    let lease = reviewed.approve_observed(&binding).unwrap();
    let ((reads, signs, commits), reopens, seeds) = before;
    assert_eq!(
        signing_activity(),
        ((reads, signs, commits + 1), reopens, seeds)
    );
    let handle = finish_with(lease.clone(), &selection).unwrap();
    let after = signing_activity();
    assert_eq!(after.0, (reads + 1, signs + 1, commits + 1));
    assert_eq!(
        finish_with(lease, &selection).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
    assert_eq!(signing_activity(), after);
    let (metadata, response) = displayed(handle);
    assert!(metadata["aggregateReviewHash"] == hex::encode(binding));
    response.verify_binding(&request).unwrap();
    completes(&unsigned, &response, &wallet);
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_retired();
}

#[test]
fn mainnet_shown_response_replays_and_replaces_on_commit() {
    let _guard = crate::lock_process_owner_for_test();
    let network = NetworkId::Mainnet;
    let selection = install_on(network);
    let account = selection.account_commitment;
    let wallet = PqWallet::public_on(network, "").unwrap();
    let payment = wallet.build(&wallet.payment().unwrap()).unwrap();
    let transfer = move_in(&wallet);
    let first = request_for(0x51, network, account, &payment);
    let changed = request_for(0x51, network, account, &transfer);
    let second = request_for(0x52, network, account, &transfer);
    let (original, handle) = sign(&first, &selection).unwrap();

    // Read through the display entry points even while a successor is staged.
    let visible = |handle: &VaultRoundResponseHandle| {
        let shown = crate::vault_round_redisplay(handle.clone());
        assert_eq!(shown.status, VaultNativeStatus::Ok);
        let metadata = Zeroizing::new(take(shown.metadata_json));
        let frame = crate::vault_round_response_frame(handle.clone(), 0);
        assert_eq!(frame.status, VaultNativeStatus::Ok);
        let modules = Zeroizing::new(take(frame.modules));
        assert_eq!((frame.index, frame.frame_count), (0, 14));
        (metadata, frame.side, modules)
    };
    let shown = visible(&handle);
    let predecessor = {
        let owner = OWNER.get().unwrap().lock().unwrap();
        let SessionState::Round(round) = &owner.state else {
            panic!("round owner")
        };
        let RoundSession::Responded(responded) = round.as_ref() else {
            panic!("shown response")
        };
        Arc::downgrade(&responded.value.response)
    };
    let rescan = |request: &PqTransparentRequest| {
        let begun = crate::vault_custody_round_scan_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(begun.frame_state, 4);
        for fragment in fragments(request) {
            frame(begun.scan.clone(), &fragment)?;
        }
        Ok::<_, Refusal>(defer_scan(begun.scan))
    };
    let before = signing_activity();
    let replay = rescan(&first).unwrap();
    assert_eq!(replay.outcome, 2);
    assert!(replay.candidate.bytes == [0; 32] && replay.review_bytes == 0);
    assert!(replay.response.display == handle.display);
    assert!(replay.response.acknowledgement == handle.acknowledgement);
    assert!(visible(&replay.response) == shown);
    {
        let viewing = viewing_api::owner().lock().unwrap();
        assert!(viewing.round.commit_receipt.is_none());
        assert_eq!(
            viewing.round.accepted.as_ref().unwrap().delivery,
            RoundDeliveryState::AwaitingExplicitAcknowledgement
        );
    }
    assert_eq!(
        rescan(&changed).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    assert!(visible(&handle) == shown);

    let staged = rescan(&second).unwrap();
    assert_eq!(staged.outcome, 3);
    let bytes = check_candidate(&staged, &second, &transfer, "move_in");
    assert!(visible(&handle) == shown);
    let aborted = crate::vault_round_abort_prepared(staged.candidate.clone());
    assert_eq!(
        (aborted.status, aborted.retained),
        (VaultNativeStatus::Ok, 1)
    );
    let state = crate::vault_round_prepared_state(staged.candidate.clone());
    assert_eq!((state.status, state.state), (VaultNativeStatus::Ok, 4));
    assert!(visible(&handle) == shown);

    let replacement = rescan(&second).unwrap();
    assert_eq!(replacement.outcome, 3);
    assert!(replacement.candidate != staged.candidate);
    assert!(check_candidate(&replacement, &second, &transfer, "move_in") == bytes);
    assert!(visible(&handle) == shown);
    assert!(predecessor.upgrade().is_some());
    assert_eq!(signing_activity(), before);
    let reviewed = commit_candidate(replacement, &bytes);
    assert!(predecessor.upgrade().is_none());
    assert_eq!(
        crate::vault_round_redisplay(handle.clone()).status,
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(
        crate::vault_round_response_frame(handle.clone(), 0).status,
        VaultNativeStatus::ViewingStale
    );
    assert_eq!(
        crate::vault_round_conceal_request(original.request_retire),
        VaultNativeStatus::InvalidHandle
    );
    assert_eq!(
        crate::vault_round_terminal_cancel(original.terminal_cancel),
        VaultNativeStatus::InvalidHandle
    );
    let lease = reviewed.approve().unwrap();
    let ((reads, signs, commits), reopens, seeds) = before;
    assert_eq!(
        signing_activity(),
        ((reads, signs, commits + 1), reopens, seeds)
    );
    let successor = finish_with(lease, &selection).unwrap();
    assert_eq!(test_activity::counts(), (reads + 1, signs + 1, commits + 1));
    assert_eq!(
        crate::vault_round_redisplay(handle).status,
        VaultNativeStatus::InvalidHandle
    );
    let (_, response) = displayed_move_in(successor);
    response.verify_binding(&second).unwrap();
    completes_move_in(&transfer, &response, &wallet);
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_retired();
}

#[test]
fn selected_network_and_account_are_checked_independently() {
    for (network, other) in [
        (NetworkId::Testnet, NetworkId::Mainnet),
        (NetworkId::Mainnet, NetworkId::Testnet),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_on(network);
        let identity = viewing_api::snapshot().unwrap().identity;
        let selected = account_for(network, None);
        let foreign = account_for(other, None);
        assert!(selected != foreign);
        for unsigned in actions_for(&PqWallet::public_on(other, "").unwrap()) {
            // Change only the envelope network, then only its commitment.
            let original = request_for(0x51, other, foreign, &unsigned);
            let relabeled = request_for(0x51, network, foreign, &unsigned);
            let wrong_pczt = request_for(0x51, network, selected, &unsigned);
            let before = signing_activity();
            for (request, error, status) in [
                (
                    &original,
                    PqError::WrongNetwork,
                    VaultNativeStatus::NetworkMismatch,
                ),
                (
                    &relabeled,
                    PqError::WrongAccount,
                    VaultNativeStatus::BindingMismatch,
                ),
            ] {
                assert_eq!(identity.review_pq_transparent(request).err(), Some(error));
                assert_eq!(scan(request).err(), Some(status));
                assert_eq!(signing_activity(), before);
                assert_retired();
            }
            // A matching envelope passes intake. The PCZT still names the other coin.
            assert_eq!(
                identity.review_pq_transparent(&wrong_pczt).err(),
                Some(PqError::WrongNetwork)
            );
            let scanned = scan(&wrong_pczt).unwrap();
            assert_eq!(
                acknowledge(scanned).err(),
                Some(VaultNativeStatus::NetworkMismatch)
            );
            assert_eq!(signing_activity(), before);
            assert_retired();
        }
    }
}

fn sign_mainnet_action(
    selection: &InstalledSelection,
    wallet: &PqWallet,
    account: AccountCommitment,
    unsigned: &Unsigned,
    action: &str,
) {
    let request = request_for(0x51, NetworkId::Mainnet, account, unsigned);
    let expected = viewing_api::snapshot()
        .unwrap()
        .identity
        .review_pq_transparent(&request)
        .unwrap();
    let before = signing_activity();
    let reviewed = review(&request).unwrap();
    assert_eq!(reviewed.outcome, 1);
    let (shown, binding) = reviewed.shown().unwrap();
    assert!(binding == *expected.hash().as_bytes());
    assert_eq!(shown["schema_version"], 1);
    assert_eq!(shown["profile"], "signing_request");
    assert_eq!(shown["purpose"], "pq_transparent");
    assert_eq!(shown["member_count"], 1);
    assert!(shown["operation_id"] == hex::encode(request.request_id().as_bytes()));
    assert!(shown["request_digest"] == hex::encode(request.request_digest().as_bytes()));
    assert!(shown["review_binding"] == hex::encode(binding));
    let content = &shown["content"];
    for layer in [&shown, content] {
        assert_eq!(layer["network"], "mainnet");
        assert!(layer["account_commitment"] == hex::encode(account.as_bytes()));
    }
    assert_eq!(content["action"], action);
    assert_eq!(content["expiry_height"], expected.expiry_height());
    assert_eq!(content["fee_zat"], unsigned.fee);
    assert_eq!(content["total_leaving_zat"], expected.total_leaving());
    assert_eq!(content["headline_zat"], expected.headline_value());
    let outputs = content["outputs"].as_array().unwrap();
    assert_eq!(outputs.len(), expected.outputs().len());
    for (shown, output) in outputs.iter().zip(expected.outputs()) {
        assert!(shown["address"] == output.address());
        assert_eq!(shown["amount_zat"], output.value());
    }
    let geometry = &shown["projected_response_geometry"];
    let (bytes, frames) = if action == "move_in" {
        (211, 1)
    } else {
        (7_890, 14)
    };
    assert_eq!(geometry["canonical_bytes"], bytes);
    assert_eq!(geometry["fragment_count"], frames);

    let mut changed = binding;
    changed[0] ^= 1;
    assert_eq!(
        reviewed.approve_observed(&changed).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    let lease = reviewed.approve_observed(&binding).unwrap();
    // Automatic acknowledgement does not call the deferred commit entry point.
    assert_eq!(signing_activity(), before);
    let handle = finish_with(lease.clone(), selection).unwrap();
    let (reads, signs, commits) = before.0;
    let after = signing_activity();
    assert_eq!(after.0, (reads + 1, signs + 1, commits));
    assert_eq!(
        finish_with(lease, selection).err(),
        Some(VaultNativeStatus::InvalidLease)
    );
    assert_eq!(signing_activity(), after);
    let (metadata, response) = if action == "move_in" {
        displayed_move_in(handle.clone())
    } else {
        displayed(handle.clone())
    };
    assert!(metadata["operationId"] == shown["operation_id"]);
    assert!(metadata["aggregateReviewHash"] == shown["review_binding"]);
    assert!(metadata["requestDigest"] == shown["request_digest"]);
    assert_eq!(metadata["canonicalBytes"], bytes);
    assert_eq!(metadata["frameCount"], frames);
    response.verify_binding(&request).unwrap();
    match action {
        "send" | "move_out" => completes(unsigned, &response, wallet),
        "move_in" => completes_move_in(unsigned, &response, wallet),
        // The synthetic host checks the received note with a placeholder proof.
        "shielding" => completes_shielding(unsigned, &response, wallet),
        _ => panic!("unknown action"),
    }
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
        VaultNativeStatus::Ok
    );
    assert_ne!(
        crate::vault_round_redisplay(handle).status,
        VaultNativeStatus::Ok
    );
    assert_retired();
}

#[test]
fn mainnet_reviews_sign_and_apply_all_four_actions() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_on(NetworkId::Mainnet);
    let wallet = PqWallet::public_on(NetworkId::Mainnet, "").unwrap();
    let actions = ["send", "move_in", "move_out", "shielding"];
    for (action, unsigned) in actions.into_iter().zip(actions_for(&wallet)) {
        sign_mainnet_action(
            &selection,
            &wallet,
            selection.account_commitment,
            &unsigned,
            action,
        );
    }
}

#[test]
fn mainnet_hidden_approval_is_bound_to_the_selected_account() {
    let _guard = crate::lock_process_owner_for_test();
    let network = NetworkId::Mainnet;
    let selection = install_on(network);
    let base = PqWallet::public_on(network, "").unwrap();
    let wallet = PqWallet::public_on(network, HIDDEN).unwrap();
    let account = account_for(network, Some(HIDDEN));
    let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
    let base_unsigned = base.build(&base.payment().unwrap()).unwrap();
    let reject = |request: PqTransparentRequest| {
        let before = signing_activity();
        assert_eq!(
            scan(&request).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert_eq!(signing_activity(), before);
        assert_retired();
    };
    reject(request_for(0x51, network, account, &unsigned));
    open_hidden_vault(&selection);
    reject(request_for(
        0x51,
        network,
        selection.account_commitment,
        &base_unsigned,
    ));
    sign_mainnet_action(&selection, &wallet, account, &unsigned, "send");
}

#[test]
fn schema_three_rejects_independent_network_field_changes() {
    use std::{cell::Cell, rc::Rc};

    for (network, name, other) in [
        (NetworkId::Testnet, "testnet", "mainnet"),
        (NetworkId::Mainnet, "mainnet", "testnet"),
    ] {
        let _guard = crate::lock_process_owner_for_test();
        let _selection = install_on(network);
        let wallet = PqWallet::public_on(network, "").unwrap();
        let unsigned = wallet.build(&wallet.payment().unwrap()).unwrap();
        let account = account_for(network, None);
        let foreign = account_for(network, Some(HIDDEN));
        assert!(account != foreign);
        let request = request_for(0x51, network, account, &unsigned);
        // Establish a valid projection before arming the one-shot mutation.
        let valid = review(&request).unwrap();
        let (shown, _) = valid.shown().unwrap();
        assert_eq!(shown["schema_version"], 1);
        for layer in [&shown, &shown["content"]] {
            assert_eq!(layer["network"], name);
            assert!(layer["account_commitment"] == hex::encode(account.as_bytes()));
        }
        assert_eq!(
            crate::vault_round_terminal_cancel(valid.terminal_cancel),
            VaultNativeStatus::Ok
        );
        assert_retired();
        for field in ["network", "account_commitment"] {
            for (outer, inner) in [(true, false), (false, true), (true, true)] {
                let before = signing_activity();
                let scanned = scan(&request).unwrap();
                let applied = Rc::new(Cell::new(false));
                let observed = Rc::clone(&applied);
                crate::spend_api::mutate_next_round_projection(Box::new(move |actual| {
                    let replacement = if field == "network" {
                        other.to_owned()
                    } else {
                        hex::encode(foreign.as_bytes())
                    };
                    if outer {
                        actual[field] = Value::String(replacement.clone());
                    }
                    if inner {
                        actual["content"][field] = Value::String(replacement);
                    }
                    observed.set(true);
                }));
                let error = acknowledge(scanned).err();
                assert!(applied.get());
                assert_eq!(error, Some(VaultNativeStatus::BindingMismatch));
                assert_eq!(signing_activity(), before);
                assert_retired();
            }
        }
    }
}

#[test]
fn testnet_refuses_a_mainnet_request() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    for unsigned in each_kind() {
        let mainnet = request_for(0x51, NetworkId::Mainnet, testnet_account(None), &unsigned);
        assert_eq!(
            review(&mainnet).err(),
            Some(VaultNativeStatus::NetworkMismatch)
        );
        assert_retired();
    }
}

#[test]
fn a_move_in_that_is_not_all_ours_is_refused_before_review() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let wallet = wallet();
    let good = move_in(&wallet);
    let of = |change: fn(&mut Payment)| {
        let mut payment = wallet.move_in(2).unwrap();
        change(&mut payment);
        request(0x51, &wallet.build(&payment).unwrap())
    };
    let hidden = testnet_account(Some(HIDDEN));
    let funded = PqTransparentRequest::new(
        RequestId::new([0x51; 32]),
        NetworkId::Testnet,
        testnet_account(None),
        &good.pczt,
        &[&unsigned().funding[0]],
    );
    let mismatch = VaultNativeStatus::BindingMismatch;
    for (request, expected) in [
        (
            request_for(0x51, NetworkId::Testnet, hidden, &good),
            mismatch,
        ),
        (funded.unwrap(), mismatch),
        // An input of another seed, and one at another of our keys.
        (
            of(|p| p.coins[1].derivations[0].seed_fingerprint = [0; 32]),
            mismatch,
        ),
        (of(|p| p.coins[1].key = (0, 7)), mismatch),
        // A post-quantum output that nobody claims.
        (of(|p| p.outputs[0].origin = None), mismatch),
        // Our origin, on an output that pays another of our keys: refused at review,
        // before any seed, not at signing.
        (
            of(|p| {
                p.outputs[0].to = Receiver::PqTransparent(self::wallet().commitment(1).unwrap())
            }),
            mismatch,
        ),
        // A stranger's address.
        (
            of(|p| {
                p.outputs.push(Output {
                    to: Receiver::P2pkh,
                    value: Some(SEND_VALUE),
                    origin: None,
                });
            }),
            VaultNativeStatus::UnsupportedRequest,
        ),
    ] {
        assert_eq!(review(&request).err(), Some(expected));
        assert_retired();
    }
}

#[test]
fn another_account_or_a_bad_request_is_refused_before_review() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let wallet = wallet();
    let good = unsigned();
    let mut ironwood = wallet.payment().unwrap();
    ironwood.outputs[0].to = Receiver::Ironwood;
    let mut foreign_origin = wallet.payment().unwrap();
    foreign_origin.inputs[0].origin = Some(PqWallet::public("other").unwrap().origin(0).unwrap());
    let mut unfunded = wallet.payment().unwrap();
    unfunded.inputs[0].claimed_value = Some(2_000_000);
    // A stranger's address under a path of ours.
    let mut false_path = wallet.move_out(0, 0).unwrap();
    false_path.outputs[0].to = Receiver::P2pkh;
    // A PCZT version the family does not use is an unsupported request (22), not the
    // round family's unsupported version (23). Version 9 is no post-quantum PCZT's.
    let mut other_version = unsigned();
    other_version.pczt[4..8].copy_from_slice(&9u32.to_le_bytes());
    for (request, expected) in [
        (
            request(0x51, &other_version),
            VaultNativeStatus::UnsupportedRequest,
        ),
        (
            request_for(
                0x51,
                NetworkId::Testnet,
                testnet_account(Some(HIDDEN)),
                &good,
            ),
            VaultNativeStatus::BindingMismatch,
        ),
        (
            request(0x51, &wallet.build(&ironwood).unwrap()),
            VaultNativeStatus::UnsupportedRequest,
        ),
        (
            request(0x51, &wallet.build(&foreign_origin).unwrap()),
            VaultNativeStatus::BindingMismatch,
        ),
        (
            request(0x51, &wallet.build(&unfunded).unwrap()),
            VaultNativeStatus::BindingMismatch,
        ),
        (
            request(0x51, &wallet.build(&false_path).unwrap()),
            VaultNativeStatus::BindingMismatch,
        ),
    ] {
        assert_eq!(review(&request).err(), Some(expected));
        assert_retired();
    }
}

#[test]
fn sixteen_coins_are_reviewed_signed_displayed_and_reassembled() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let wallet = wallet();
    let mut payment = wallet.payment().unwrap();
    payment.inputs = vec![wallet.input(0).unwrap(); 16];
    let unsigned = wallet.build(&payment).unwrap();
    let request = request(0x51, &unsigned);
    let reviewed = review(&request).unwrap();
    let (shown, _) = reviewed.shown().unwrap();
    let geometry = &shown["projected_response_geometry"];
    assert_eq!(geometry["canonical_bytes"], 125_145);
    assert_eq!(geometry["fragment_count"], 209);
    let handle = finish_with(reviewed.approve().unwrap(), &selection).unwrap();
    let (metadata, response) = displayed_in(handle, &[(600, 209)]);
    assert_eq!(metadata["canonicalBytes"], 125_145);
    assert_eq!(response.signatures().len(), 16);
    response.verify_binding(&request).unwrap();
    completes(&unsigned, &response, &wallet);
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone()),
        VaultNativeStatus::Ok
    );
    assert_retired();
}

/// The 100-byte cycle would exceed the fragment cap.
#[test]
fn two_and_three_coins_are_reviewed_signed_and_shown() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let wallet = wallet();
    for (inputs, bytes, cycles) in [
        (2, 15_707, [(600, 27), (200, 79)]),
        (3, 23_524, [(600, 40), (200, 118)]),
    ] {
        for (mut payment, shields) in [
            (wallet.payment().unwrap(), false),
            (wallet.move_out(0, 0).unwrap(), false),
            (wallet.shield().unwrap(), true),
        ] {
            payment.inputs = vec![wallet.input(0).unwrap(); inputs];
            let unsigned = wallet.build(&payment).unwrap();
            let request = request(0x51, &unsigned);
            let reviewed = review(&request).unwrap();
            let (shown, _) = reviewed.shown().unwrap();
            let geometry = &shown["projected_response_geometry"];
            assert_eq!(geometry["canonical_bytes"], bytes);
            assert_eq!(geometry["fragment_count"], cycles[0].1);

            let handle = finish_with(reviewed.approve().unwrap(), &selection).unwrap();
            let (metadata, response) = displayed_in(handle, &cycles);
            assert_eq!(metadata["canonicalBytes"], bytes);
            assert_eq!(metadata["frameCount"], cycles[0].1);
            assert_eq!(response.signatures().len(), inputs);
            response.verify_binding(&request).unwrap();
            if shields {
                // The wallet's own signature of a shielded bundle is random.
                let signatures: Vec<_> = response
                    .signatures()
                    .iter()
                    .map(|signature| (signature.input_index(), signature.signature()))
                    .collect();
                unsigned.complete(&signatures).unwrap();
            } else {
                completes(&unsigned, &response, &wallet);
            }
            assert_eq!(
                crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone()),
                VaultNativeStatus::Ok
            );
            assert_retired();
        }
    }
}

/// Reviews and approves a request that only the seed can show to be false.
fn refused_at_signing(selection: &InstalledSelection, unsigned: &Unsigned) -> Value {
    let reviewed = review(&request(0x51, unsigned)).unwrap();
    let (shown, _) = reviewed.shown().unwrap();
    let lease = reviewed.approve().unwrap();
    assert!(matches!(
        finish_with(lease.clone(), selection),
        Err(VaultNativeStatus::PqTransparentNotOwned)
    ));
    // The refusal itself ended the request: nothing to show, retry or cancel.
    assert_eq!(
        crate::vault_custody_round_review(reviewed.review).status,
        VaultNativeStatus::InvalidHandle
    );
    assert!(finish_with(lease, selection).is_err());
    assert_retired();
    shown
}

#[test]
fn a_false_change_claim_is_shown_in_full_and_never_signed() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let wallet = wallet();
    let stranger = PqWallet::public("other").unwrap();
    let mut forged = wallet.payment().unwrap();
    forged.outputs[1].to = Receiver::PqTransparent(stranger.commitment(0).unwrap());
    // Our origin, for the stranger's key.
    forged.outputs[1].origin = Some(Origin {
        public_key: stranger.origin(0).unwrap().public_key,
        ..wallet.origin(0).unwrap()
    });
    let shown = refused_at_signing(&selection, &wallet.build(&forged).unwrap());
    let outputs = &shown["content"]["outputs"];
    assert_eq!(outputs[1]["role"], "own_address_payment");

    // The address shown is the stranger's, as a payment to it would show.
    let mut honest = forged;
    honest.outputs[1].origin = None;
    let reviewed = review(&request(0x52, &wallet.build(&honest).unwrap())).unwrap();
    let (honest, _) = reviewed.shown().unwrap();
    let paid = &honest["content"]["outputs"][1];
    assert_eq!(paid["role"], "recipient");
    assert_eq!(honest["content"]["recipient_count"], 2);
    assert_eq!(
        honest["content"]["headline_zat"],
        SEND_VALUE + outputs[1]["amount_zat"].as_u64().unwrap()
    );
    assert_eq!(paid["address"], outputs[1]["address"]);
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone()),
        VaultNativeStatus::Ok
    );
}

#[test]
fn a_move_in_to_a_key_falsely_called_ours_is_never_signed() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let wallet = wallet();
    let mut forged = wallet.move_in(2).unwrap();
    let stranger = PqWallet::public("other").unwrap();
    forged.outputs[0].to = Receiver::PqTransparent(stranger.commitment(0).unwrap());
    // Our origin, for the stranger's key.
    forged.outputs[0].origin = Some(Origin {
        public_key: stranger.origin(0).unwrap().public_key,
        ..wallet.origin(0).unwrap()
    });
    let shown = refused_at_signing(&selection, &wallet.build(&forged).unwrap());
    let content = &shown["content"];
    assert_eq!(content["action"], "move_in");
    assert_eq!(content["outputs"][0]["role"], "own_address_payment");
}

#[test]
fn a_foreign_coin_under_our_key_origin_is_never_signed() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let stranger = PqWallet::public("other").unwrap();
    let mut payment = stranger.payment().unwrap();
    payment.inputs[0].origin = Some(wallet().origin(0).unwrap());
    payment.outputs.truncate(1);
    payment.outputs[0].value = None;
    refused_at_signing(&selection, &stranger.build(&payment).unwrap());
}

#[test]
fn visible_foreign_origin_and_approved_false_ownership_have_distinct_statuses() {
    for network in [NetworkId::Mainnet, NetworkId::Testnet] {
        let _guard = crate::lock_process_owner_for_test();
        let selection = install_on(network);
        let account = account_for(network, None);
        let wallet = PqWallet::public_on(network, "").unwrap();
        let stranger = PqWallet::public_on(network, "other").unwrap();
        let mut payment = stranger.payment().unwrap();
        payment.outputs.truncate(1);
        payment.outputs[0].value = None;

        // The original fingerprint visibly belongs to another account.
        let foreign = stranger.build(&payment).unwrap();
        let request = request_for(0x51, network, account, &foreign);
        let before = signing_activity();
        let scanned = scan(&request).unwrap();
        assert_eq!(
            acknowledge(scanned).err(),
            Some(VaultNativeStatus::BindingMismatch)
        );
        assert_eq!(signing_activity(), before);
        assert_retired();

        // Claim the same foreign coin under our origin. Only the freshly
        // derived key can disprove this claim after approval.
        payment.inputs[0].origin = Some(wallet.origin(0).unwrap());
        let forged = stranger.build(&payment).unwrap();
        let request = request_for(0x52, network, account, &forged);
        let before = signing_activity();
        let reviewed = review(&request).unwrap();
        let lease = reviewed.approve().unwrap();
        assert_eq!(signing_activity(), before);
        assert_eq!(
            finish_with(lease.clone(), &selection).err(),
            Some(VaultNativeStatus::PqTransparentNotOwned)
        );
        let ((reads, signs, commits), reopens, seeds) = before;
        let after = signing_activity();
        assert_eq!(after, ((reads + 1, signs + 1, commits), reopens, seeds + 2));
        assert_eq!(
            reviewed.shown().err(),
            Some(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(
            finish_with(lease, &selection).err(),
            Some(VaultNativeStatus::InvalidLease)
        );
        assert_eq!(signing_activity(), after);
        assert_retired();
    }
}

#[test]
fn only_the_observed_review_can_be_approved() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let unsigned = unsigned();
    let reviewed = review(&request(0x51, &unsigned)).unwrap();
    assert_eq!(
        reviewed.approve_observed(&[0; 32]).err(),
        Some(VaultNativeStatus::BindingMismatch)
    );
    // A lease is the one that approval returned.
    let lease = reviewed.approve().unwrap();
    assert!(matches!(
        finish_with(VaultNativeToken { bytes: [7; 32] }, &selection),
        Err(VaultNativeStatus::InvalidLease)
    ));
    let (_, response) = displayed(finish_with(lease, &selection).unwrap());
    completes(&unsigned, &response, &wallet());
}

#[test]
fn cancelling_at_each_step_leaves_nothing_behind() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let unsigned = unsigned();
    let request = request(0x51, &unsigned);

    let scanned = scan(&request).unwrap();
    assert_eq!(
        crate::vault_round_cancel_intake(scanned),
        VaultNativeStatus::Ok
    );
    assert_retired();

    for approved in [false, true] {
        let reviewed = review(&request).unwrap();
        let lease = approved.then(|| reviewed.approve().unwrap());
        assert_eq!(
            crate::vault_round_conceal_request(reviewed.request_retire),
            VaultNativeStatus::Ok
        );
        if let Some(lease) = lease {
            assert!(finish_with(lease, &selection).is_err());
        }
        assert_retired();
    }

    // A cancelled authentication returns to the same review.
    let reviewed = review(&request).unwrap();
    let cancelled = reviewed.approve().unwrap();
    assert_eq!(
        crate::vault_round_rollback(cancelled.clone()),
        VaultNativeStatus::Ok
    );
    let lease = reviewed.approve().unwrap();
    assert_ne!(lease.bytes, cancelled.bytes);
    let (_, response) = displayed(finish_with(lease, &selection).unwrap());
    completes(&unsigned, &response, &wallet());
}

#[test]
fn a_cancelled_pq_review_is_retired() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let reviewed = review(&request(0x51, &unsigned())).unwrap();
    let (_, binding) = reviewed.shown().unwrap();
    assert_eq!(
        crate::vault_round_terminal_cancel(reviewed.terminal_cancel.clone()),
        VaultNativeStatus::Ok
    );

    assert_eq!(
        reviewed.approve_observed(&binding).err(),
        Some(VaultNativeStatus::InvalidHandle)
    );
    assert!(reviewed.shown().is_err());
}

#[test]
fn a_hidden_vault_signs_only_its_own_requests() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let base = request(0x51, &unsigned());
    let hidden_wallet = PqWallet::public(HIDDEN).unwrap();
    let hidden_unsigned = hidden_wallet
        .build(&hidden_wallet.payment().unwrap())
        .unwrap();
    let hidden = request_for(
        0x52,
        NetworkId::Testnet,
        testnet_account(Some(HIDDEN)),
        &hidden_unsigned,
    );
    let mismatch = Some(VaultNativeStatus::BindingMismatch);
    assert_eq!(review(&hidden).err(), mismatch);
    open_hidden_vault(&selection);
    assert_eq!(review(&base).err(), mismatch);
    let (_, response) = sign(&hidden, &selection).unwrap();
    let (_, response) = displayed(response);
    response.verify_binding(&hidden).unwrap();
    completes(&hidden_unsigned, &response, &hidden_wallet);
}

#[test]
fn a_hidden_vault_moves_in_only_its_own_coins() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let hidden_wallet = PqWallet::public(HIDDEN).unwrap();
    let hidden_unsigned = move_in(&hidden_wallet);
    let of_hidden = |id, unsigned: &Unsigned| {
        let account = testnet_account(Some(HIDDEN));
        request_for(id, NetworkId::Testnet, account, unsigned)
    };
    let hidden = of_hidden(0x52, &hidden_unsigned);
    let base = request(0x51, &move_in(&wallet()));
    let mismatch = Some(VaultNativeStatus::BindingMismatch);
    assert_eq!(review(&hidden).err(), mismatch);
    open_hidden_vault(&selection);
    assert_eq!(review(&base).err(), mismatch);
    // The base vault's coins in a request that names the hidden account.
    let disguised = of_hidden(0x51, &move_in(&wallet()));
    assert_eq!(review(&disguised).err(), mismatch);
    let (_, response) = sign(&hidden, &selection).unwrap();
    let (_, response) = displayed_move_in(response);
    response.verify_binding(&hidden).unwrap();
    completes_move_in(&hidden_unsigned, &response, &hidden_wallet);
}

#[test]
fn a_hidden_vault_shields_only_to_itself() {
    let _guard = crate::lock_process_owner_for_test();
    let selection = install_testnet();
    let hidden_wallet = PqWallet::public(HIDDEN).unwrap();
    let of_hidden = |id, unsigned: &Unsigned| {
        let account = testnet_account(Some(HIDDEN));
        request_for(id, NetworkId::Testnet, account, unsigned)
    };
    // The hidden vault's coin, to the base vault's shielded address.
    let mut leaking = hidden_wallet.shield().unwrap();
    leaking.outputs = wallet().shield().unwrap().outputs;
    let leaking = of_hidden(0x51, &hidden_wallet.build(&leaking).unwrap());
    let unsigned = shielding(&hidden_wallet);
    let request = of_hidden(0x52, &unsigned);
    open_hidden_vault(&selection);
    assert_eq!(
        review(&leaking).err(),
        Some(VaultNativeStatus::UnsupportedRequest)
    );
    let (_, response) = sign(&request, &selection).unwrap();
    let (_, response) = displayed(response);
    response.verify_binding(&request).unwrap();
    completes_shielding(&unsigned, &response, &hidden_wallet);
}

#[test]
fn one_scan_collects_one_kind_of_request() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let fragments = fragments(&request(0x51, &unsigned()));
    let begun = crate::vault_custody_round_scan_begin();
    frame(begun.scan.clone(), &fragments[0]).unwrap();
    let round = fragments[1].replace("vv-pq-request", "vv-round-request");
    assert!(frame(begun.scan, &round).is_err());
    assert_retired();
}

/// Preserve the retained public PQ content and wire geometry while proving the
/// new common header against the actual request/review, without rewriting the
/// shared native/Flutter corpus before its coordinated consumer cutover.
#[test]
fn the_review_fixture_is_what_rust_shows() {
    let _guard = crate::lock_process_owner_for_test();
    let _selection = install_testnet();
    let retained: Value = serde_json::from_str(include_str!(
        "../../../../fixtures/app/pq-transparent-reviews.json"
    ))
    .unwrap();
    for ((name, unsigned), id) in ["payment", "move_in", "move_out", "shielding"]
        .into_iter()
        .zip(each_kind())
        .zip(0x61u8..)
    {
        let request = request(id, &unsigned);
        let reviewed = review(&request).unwrap();
        let (shown, binding) = reviewed.shown().unwrap();
        assert_eq!(shown.as_object().unwrap().len(), 11);
        assert_eq!(shown["schema_version"], 1);
        assert_eq!(shown["profile"], "signing_request");
        assert_eq!(shown["purpose"], "pq_transparent");
        assert_eq!(
            shown["operation_id"],
            hex::encode(request.request_id().as_bytes())
        );
        assert_eq!(
            shown["request_digest"],
            hex::encode(request.request_digest().as_bytes())
        );
        assert_eq!(shown["network"], "testnet");
        assert_eq!(
            shown["account_commitment"],
            hex::encode(request.account_commitment().as_bytes())
        );
        assert_eq!(shown["member_count"], 1);
        assert_eq!(shown["review_binding"], hex::encode(binding));
        assert_eq!(shown["content"], retained["cases"][name]["content"]);
        assert_eq!(
            shown["projected_response_geometry"],
            retained["cases"][name]["projected_response_geometry"]
        );
        assert_eq!(
            crate::vault_round_terminal_cancel(reviewed.terminal_cancel),
            VaultNativeStatus::Ok
        );
    }
    assert_retired();
}
