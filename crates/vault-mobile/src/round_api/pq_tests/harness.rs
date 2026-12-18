//! Drive PQ requests through the native scan, approval, and response APIs.

use super::*;
use qrcode::{Color, EcLevel, QrCode};
use vault_protocol::{
    ReassemblyLifetime, UrFragmentEncoder,
    pq_transparent::{PqTransparentReassembler, PqTransparentReceiveStatus},
};

pub(super) type Refusal = VaultNativeStatus;

/// Already in NFKD, so the wallet and the vault derive the same seed from it.
pub(in crate::round_api) const HIDDEN: &str = "Cafe\u{301}";

fn check(status: VaultNativeStatus) -> Result<(), Refusal> {
    match status {
        VaultNativeStatus::Ok => Ok(()),
        status => Err(status),
    }
}

pub(in crate::round_api) fn wallet() -> PqWallet {
    PqWallet::public("").unwrap()
}

pub(super) fn unsigned() -> Unsigned {
    wallet().build(&wallet().payment().unwrap()).unwrap()
}

/// Two ordinary coins to the wallet's own post-quantum key, with change to the first.
pub(in crate::round_api) fn move_in(wallet: &PqWallet) -> Unsigned {
    let mut payment = wallet.move_in(2).unwrap();
    payment.outputs.push(Output {
        to: wallet.own_address(0, 0).unwrap(),
        value: Some(SEND_VALUE),
        origin: None,
    });
    wallet.build(&payment).unwrap()
}

/// Two ordinary Testnet coins of the wallet paying only another wallet's post-quantum key,
/// with no origin of this seed: a send from transparent funds.
pub(in crate::round_api) fn move_in_external(wallet: &PqWallet) -> Unsigned {
    let mut payment = wallet.move_in(2).unwrap();
    payment.outputs[0].to = other_pq_receiver();
    payment.outputs[0].origin = None;
    wallet.build(&payment).unwrap()
}

/// Two ordinary Testnet coins of the wallet paying its own first post-quantum key and another
/// wallet's: a send from transparent funds beside a claimed own payment.
pub(in crate::round_api) fn move_in_mixed(wallet: &PqWallet) -> Unsigned {
    let mut payment = wallet.move_in(2).unwrap();
    payment.outputs.push(Output {
        to: other_pq_receiver(),
        value: Some(SEND_VALUE),
        origin: None,
    });
    wallet.build(&payment).unwrap()
}

/// The first post-quantum key of another public Testnet wallet.
fn other_pq_receiver() -> vault_test_host::pq_wallet::Receiver {
    let other = PqWallet::public_on(NetworkId::Testnet, "other").unwrap();
    vault_test_host::pq_wallet::Receiver::PqTransparent(other.commitment(0).unwrap())
}

/// A coin to the wallet's own transparent address.
pub(in crate::round_api) fn move_out(wallet: &PqWallet) -> Unsigned {
    wallet.build(&wallet.move_out(0, 0).unwrap()).unwrap()
}

/// A coin to the wallet's own shielded address.
pub(in crate::round_api) fn shielding(wallet: &PqWallet) -> Unsigned {
    wallet.build(&wallet.shield().unwrap()).unwrap()
}

/// A good request of each kind.
pub(super) fn each_kind() -> [Unsigned; 4] {
    actions_for(&wallet())
}

pub(super) fn actions_for(wallet: &PqWallet) -> [Unsigned; 4] {
    [
        wallet.build(&wallet.payment().unwrap()).unwrap(),
        move_in(wallet),
        move_out(wallet),
        shielding(wallet),
    ]
}

pub(in crate::round_api) fn testnet_account(passphrase: Option<&str>) -> AccountCommitment {
    account_for(NetworkId::Testnet, passphrase)
}

pub(in crate::round_api) fn account_for(
    network: NetworkId,
    passphrase: Option<&str>,
) -> AccountCommitment {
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
pub(in crate::round_api) fn open_hidden_vault(selection: &InstalledSelection) {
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

pub(in crate::round_api) fn request_for(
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

pub(super) fn request(id: u8, unsigned: &Unsigned) -> PqTransparentRequest {
    request_for(id, NetworkId::Testnet, testnet_account(None), unsigned)
}

pub(super) fn fragments(request: &PqTransparentRequest) -> Vec<String> {
    let mut encoder = UrFragmentEncoder::for_pq_transparent_request(request, 200).unwrap();
    let count = encoder.fragment_count();
    assert!(count > 1);
    (0..count)
        .map(|_| encoder.next_fragment().unwrap())
        .collect()
}

pub(super) fn frame(scan: VaultNativeToken, fragment: &str) -> Result<(), Refusal> {
    // SAFETY: The fragment remains readable for this call.
    let result = unsafe { crate::vault_round_scan_frame(scan, fragment.as_ptr(), fragment.len()) };
    match result.status {
        VaultNativeStatus::Pending => Ok(()),
        status => check(status),
    }
}

/// Scans every frame as the camera does, from a neutral scan.
pub(super) fn scan(request: &PqTransparentRequest) -> Result<VaultNativeToken, Refusal> {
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

pub(in crate::round_api) struct Reviewed {
    pub(super) outcome: u32,
    pub(super) review: VaultNativeToken,
    pub(super) request_retire: VaultNativeToken,
    pub(in crate::round_api) terminal_cancel: VaultNativeToken,
    pub(super) response: VaultRoundResponseHandle,
}

pub(super) fn acknowledge(scan: VaultNativeToken) -> Result<Reviewed, Refusal> {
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

pub(in crate::round_api) fn review(request: &PqTransparentRequest) -> Result<Reviewed, Refusal> {
    acknowledge(scan(request)?)
}

pub(in crate::round_api) fn take(buffer: VaultMobileBuffer) -> Vec<u8> {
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
    pub(in crate::round_api) fn shown(&self) -> Result<(Value, [u8; 32]), Refusal> {
        let result = crate::vault_custody_round_review(self.review.clone());
        check(result.status)?;
        Ok((
            serde_json::from_slice(&take(result.review_json)).unwrap(),
            result.review_binding,
        ))
    }

    pub(super) fn approve(&self) -> Result<VaultNativeToken, Refusal> {
        let (_, binding) = self.shown()?;
        self.approve_observed(&binding)
    }

    pub(super) fn approve_observed(&self, binding: &[u8; 32]) -> Result<VaultNativeToken, Refusal> {
        // SAFETY: The binding remains readable for this call.
        let result = unsafe {
            crate::vault_round_approve(self.review.clone(), binding.as_ptr(), binding.len())
        };
        check(result.status)?;
        Ok(result.lease)
    }
}

pub(super) fn finish_with(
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

pub(in crate::round_api) fn sign(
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
pub(in crate::round_api) fn displayed(
    handle: VaultRoundResponseHandle,
) -> (Value, PqTransparentResponse) {
    displayed_in(handle, &[(600, 14), (200, 40), (100, 79)])
}

/// The same, in cycles of this fragment size and count.
pub(super) fn displayed_in(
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
fn assert_repair_tail_shows(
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

pub(in crate::round_api) fn completes(
    unsigned: &Unsigned,
    response: &PqTransparentResponse,
    wallet: &PqWallet,
) {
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
pub(super) fn completes_shielding(
    unsigned: &Unsigned,
    response: &PqTransparentResponse,
    wallet: &PqWallet,
) {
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
pub(super) fn displayed_move_in(
    handle: VaultRoundResponseHandle,
) -> (Value, PqTransparentResponse) {
    displayed_in(handle, &[(600, 1), (200, 2), (100, 3)])
}

/// The seed's own transparent keys, through upstream, make the same signatures.
pub(super) fn completes_move_in(
    unsigned: &Unsigned,
    response: &PqTransparentResponse,
    wallet: &PqWallet,
) {
    let (signatures, transaction) = wallet.sign_coins_itself(unsigned).unwrap();
    let returned: Vec<[u8; 64]> = response
        .transparent_signatures()
        .iter()
        .map(|value| value.compact().unwrap())
        .collect();
    assert_eq!(returned, signatures);
    assert_eq!(unsigned.complete_coins(&returned).unwrap(), transaction);
}

/// No request, response or pending work remains, and the next scan is admitted.
pub(in crate::round_api) fn assert_retired() {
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

pub(in crate::round_api) fn install_on(network: NetworkId) -> InstalledSelection {
    let selection = match network {
        NetworkId::Mainnet => fixture_tests::install_base_selection(),
        NetworkId::Testnet => install_testnet(),
    };
    assert_eq!(crate::selected_network(), network);
    selection
}

pub(super) fn signing_activity() -> ((usize, usize, usize), usize, usize) {
    (
        test_activity::counts(),
        viewing_api::wallet_selection::reopen_attempts_on_this_thread(),
        vault_store::native_vault::seed_derivations_on_this_thread(),
    )
}

pub(super) fn defer_scan(scan: VaultNativeToken) -> crate::VaultRoundPreparedResult {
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

pub(super) fn check_candidate(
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

pub(super) fn commit_candidate(
    prepared: crate::VaultRoundPreparedResult,
    bytes: &[u8],
) -> Reviewed {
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
