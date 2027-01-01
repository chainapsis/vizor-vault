//! Synthetic wallet side of the NU9 flows: HWKS v16 key switch and shielded
//! payment requests bound to a scanned `vv-account`, the account's hybrid
//! receive address, and verification of the authorization Vault returns.
//!
//! Every request spends synthetic notes that exist on no chain. The Vault
//! rebuilds and signs them like any other request, but nothing can be mined.

use std::cell::OnceCell;

use orchard::{
    Address, Note, NoteVersion,
    bundle::{commitments::hash_ironwood_opaque_payload, opaque_payloads::OpaquePayload},
    circuit::{KeySwitchAuthKey, KeySwitchAuthProof},
    hardware_wallet::{
        BONSAI_V2, JoinSplitNotes, KEY_SWITCH_INPUTS, KEY_SWITCH_OUTPUTS, KeyCommitment,
        KeyCommitmentExtra, TrapdoorSecret, bonsai_viewing_key, payment_message,
    },
    keys::{FullViewingKey, Scope, SpendingKey},
    note::{RandomSeed, Rho},
    note_encryption::JoinSplitOutput,
    value::NoteValue,
};
use rand::{SeedableRng, rngs::StdRng};
use serde::Serialize;
use sha2::{Digest as _, Sha256};
use vizor_vault_protocol::{
    AccountExport, Error as ProtocolError, RequestFormat, RequestId, SigningRequest,
    logical_manifest::LogicalOperationId,
    signing_limits::MAX_MONEY,
    signing_round::{
        ShieldedAuthorization, SigningRoundRequest, SigningRoundRequestChild, SigningRoundResponse,
    },
};
use wasm_bindgen::prelude::*;
use zcash_keys::hybrid::{HybridViewingKey, PQHybridIronwood, delivery};
use zcash_primitives::transaction::v7::{
    Header,
    ironwood_joinsplit::{Effects, EncryptedJoinSplit, JoinSplit, JoinSplitKind},
    pq_shielded::FeeInputs,
};
use zcash_protocol::{
    consensus::{BranchId, Network, NetworkConstants, NetworkUpgrade, Parameters},
    memo::MemoBytes,
    value::ZatBalance,
};

use crate::{
    CryptoVerifyOutput, SYNTHETIC_RECIPIENT_SEED, activation, decode_account, decode_fvk,
    orchard_ua, schedule,
};

/// Inputs of one payment JoinSplit. The demo always uses the two-input size.
const PAYMENT_INPUTS: usize = 2;
/// Synthetic funding left over after the payment, before the fee.
const PAYMENT_HEADROOM_ZAT: u64 = 500_000;
/// The Vault has no chain tip. It refuses an expiry at or below NU8 activation.
const EXPIRY_AFTER_NU8: u32 = 1_000_000;
/// Offset of the wallet's digest in an HWKS v16 request: prefix, branch,
/// expiry, fee and the digest marker come first.
const DIGEST_OFFSET: usize = 6 + 4 + 4 + 8 + 1;
const SPLIT_HEADER_OFFSET: usize = DIGEST_OFFSET + 32 + 1;

const MISSING_KEYS: &str = "Account QR does not carry NU9 shielded keys. Show a new account QR \
     from a Vizor Vault build that supports the key upgrade.";

struct Nu9Account {
    export: AccountExport,
    params: Network,
    /// Keys the account held before the key switch.
    legacy: FullViewingKey,
    /// Keys whose addresses commit to the account's Bonsai key.
    switched: FullViewingKey,
    public_key: [u8; 36],
    trapdoor: TrapdoorSecret,
}

fn nu9_account(input: &[u8]) -> Result<Nu9Account, String> {
    // The binding signature over these keys is checked while decoding.
    let export = decode_account(input)?;
    let keys = export
        .shielded_pq_keys
        .as_ref()
        .ok_or_else(|| MISSING_KEYS.to_string())?;
    let params = schedule(export.network);
    let legacy = decode_fvk(&export, params)?;
    let public_key = keys.public_key;
    let trapdoor = TrapdoorSecret::from_bytes(*keys.trapdoor_secret);
    let switched = bonsai_viewing_key(&legacy, &public_key)
        .ok_or_else(|| "Account keys give no NU9 viewing key".to_string())?;
    Ok(Nu9Account {
        export,
        params,
        legacy,
        switched,
        public_key,
        trapdoor,
    })
}

fn tagged(domain: &[u8], parts: &[&[u8]]) -> [u8; 32] {
    let mut hash = Sha256::new();
    hash.update(domain);
    for part in parts {
        hash.update(part);
    }
    hash.finalize().into()
}

fn prefixed(out: &mut Vec<u8>, bytes: &[u8]) {
    out.extend((bytes.len() as u32).to_le_bytes());
    out.extend(bytes);
}

/// Deterministic Ironwood notes of `fvk`, written in the HWKS input layout.
fn synthetic_inputs<const N: usize>(
    out: &mut Vec<u8>,
    fvk: &FullViewingKey,
    values: [u64; N],
    tag: &[u8; 32],
) -> Result<[Note; N], String> {
    let to = fvk.address_at(0u32, Scope::External);
    let mut notes = Vec::with_capacity(N);
    for (i, value) in values.into_iter().enumerate() {
        let value = NoteValue::from_raw(value);
        let note = (0u32..1024)
            .find_map(|counter| {
                let salt = [&[i as u8][..], &counter.to_le_bytes()].concat();
                let rho = Option::<Rho>::from(Rho::from_bytes(&tagged(
                    b"vizor-demo-nu9-rho:",
                    &[tag, &salt],
                )))?;
                let seed = Option::<RandomSeed>::from(RandomSeed::from_bytes(
                    tagged(b"vizor-demo-nu9-rseed:", &[tag, &salt]),
                    &rho,
                ))?;
                Option::<Note>::from(Note::from_parts(to, value, rho, seed, NoteVersion::V3))
            })
            .ok_or_else(|| "failed to derive a synthetic Ironwood note".to_string())?;
        out.extend(to.to_raw_address_bytes());
        out.extend(value.inner().to_le_bytes());
        out.extend(note.rho().to_bytes());
        out.extend(note.rseed().as_bytes());
        notes.push(note);
    }
    notes
        .try_into()
        .map_err(|_| "synthetic input count".to_string())
}

enum Destination {
    /// The account's own change address, recovered with the internal key.
    Change,
    /// An external unified address.
    Address(String),
    /// A zero-value output that only fills the JoinSplit.
    Padding,
    /// A hybrid receiver and its encoding.
    Hybrid(Box<PQHybridIronwood>, String),
    /// The account's own change, delivered the way the hybrid recipient's is.
    HybridChange(Box<PQHybridIronwood>),
}

struct Output {
    to: Address,
    value: u64,
    memo: MemoBytes,
    destination: Destination,
}

/// Spend `inputs` of `spend_key` into `outputs`, append the HWKS encoding of
/// the JoinSplit to `wire` and return it with its full payloads.
fn join_split<const N: usize, const M: usize>(
    wire: &mut Vec<u8>,
    account: &Nu9Account,
    spend_key: &FullViewingKey,
    values: [u64; N],
    outputs: [Output; M],
    tag: &[u8; 32],
    rng: &mut StdRng,
) -> Result<EncryptedJoinSplit, String> {
    wire.extend([N as u8, M as u8]);
    let inputs = synthetic_inputs(wire, spend_key, values, tag)?;
    // An output seed can give no valid note, so try the next one.
    let mut last_error = "no output seed";
    let notes = (0u32..64)
        .find_map(|salt| {
            let planned = std::array::from_fn::<_, M, _>(|i| {
                let seed = tagged(
                    b"vizor-demo-nu9-out:",
                    &[tag, &[i as u8], &salt.to_le_bytes()],
                );
                (outputs[i].to, NoteValue::from_raw(outputs[i].value), seed)
            });
            JoinSplitNotes::new(spend_key, inputs, planned)
                .map_err(|error| last_error = error)
                .ok()
        })
        .ok_or_else(|| format!("JoinSplit notes: {last_error}"))?;

    let mut sealed = Vec::with_capacity(M);
    let mut payloads: Vec<OpaquePayload> = Vec::with_capacity(M);
    for (output, note) in outputs.iter().zip(notes.outputs()) {
        wire.extend(note.value().inner().to_le_bytes());
        wire.extend(note.rseed().as_bytes());
        let classic = |scope, rng: &mut StdRng| {
            JoinSplitOutput::encrypt(
                Some(&account.switched.to_ovk(scope)),
                *note,
                *output.memo.as_array(),
                rng,
            )
            .map(|(ciphertext, payload)| (ciphertext, payload, None))
            .map_err(|e| format!("encrypt output: {e:?}"))
        };
        let (ciphertext, payload, note_key) = match &output.destination {
            Destination::Change => classic(Scope::Internal, rng)?,
            Destination::Address(_) | Destination::Padding => classic(Scope::External, rng)?,
            // Hybrid change is recovered with the same external key as the payment.
            Destination::Hybrid(to, _) | Destination::HybridChange(to) => {
                let (ciphertext, payload, key) = delivery::encrypt(
                    note,
                    output.memo.as_array(),
                    to,
                    &account.switched.to_ovk(Scope::External),
                    [0; 32],
                    &mut *rng,
                )
                .map_err(|e| format!("encrypt hybrid output: {e}"))?;
                (ciphertext, payload, Some(key))
            }
        };
        wire.extend(hash_ironwood_opaque_payload(&payload).as_bytes());
        prefixed(wire, output.memo.as_slice());
        match &output.destination {
            Destination::Change => wire.push(0),
            Destination::Address(text) => {
                wire.push(1);
                prefixed(wire, text.as_bytes());
            }
            Destination::Padding => {
                wire.push(2);
                wire.extend(note.recipient().to_raw_address_bytes());
            }
            Destination::Hybrid(_, text) => {
                wire.push(3);
                prefixed(wire, text.as_bytes());
            }
            Destination::HybridChange(_) => wire.push(4),
        }
        wire.extend(note_key.into_iter().flatten());
        sealed.push(ciphertext);
        payloads.push(payload);
    }
    EncryptedJoinSplit::new(
        JoinSplit {
            nullifiers: notes.nullifiers().to_vec(),
            value_balance: ZatBalance::from_i64(notes.value_balance())
                .map_err(|e| format!("JoinSplit balance: {e:?}"))?,
            outputs: sealed,
        },
        payloads,
    )
    .map_err(|e| format!("JoinSplit: {e}"))
}

fn header(params: Network) -> Result<Header, String> {
    Ok(Header {
        consensus_branch_id: BranchId::Nu9.into(),
        expiry_height: u32::from(activation(params, NetworkUpgrade::Nu8)?) + EXPIRY_AFTER_NU8,
    })
}

fn checked_amount(amount_zat: u64) -> Result<(), String> {
    if amount_zat == 0 {
        return Err("Amount must be greater than 0 zatoshis".into());
    }
    if amount_zat > MAX_MONEY {
        return Err("Amount exceeds Zcash maximum supply (21,000,000 ZEC)".into());
    }
    Ok(())
}

fn funding(parts: &[u64]) -> Result<u64, String> {
    parts
        .iter()
        .try_fold(0u64, |total, part| total.checked_add(*part))
        .filter(|total| *total <= MAX_MONEY)
        .ok_or_else(|| "Amount leaves no room for the synthetic fee and change".to_string())
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BuiltHwksOutput {
    pub request_protobuf_hex: String,
    pub round_digest_hex: String,
    pub hwks_hex: String,
    pub sighash_hex: String,
    /// Committed by a key switch. The wallet keeps it to check the device proof.
    pub key_commitment_hex: Option<String>,
    pub recipient_address: Option<String>,
    pub hybrid: bool,
    pub amount_zat: u64,
    pub fee_zat: u64,
    pub input_zat: u64,
    pub change_zat: u64,
    pub expiry_height: u32,
    pub total_inputs: u16,
}

struct Request {
    format: RequestFormat,
    body: Vec<u8>,
    header: Header,
    sighash: [u8; 32],
    key_commitment: Option<[u8; 64]>,
    recipient_address: Option<String>,
    hybrid: bool,
    amount_zat: u64,
    fee_zat: u64,
    input_zat: u64,
    change_zat: u64,
    total_inputs: u16,
}

/// `HWKS`, version 16, the kind, then the terms and the wallet's digest.
fn hwks(kind: u8, header: Header, fee: u64, sighash: [u8; 32], splits: &[u8]) -> Vec<u8> {
    let mut body = b"HWKS\x10".to_vec();
    body.push(kind);
    body.extend(header.consensus_branch_id.to_le_bytes());
    body.extend(header.expiry_height.to_le_bytes());
    body.extend(fee.to_le_bytes());
    body.push(1);
    body.extend(sighash);
    body.extend(splits);
    body
}

fn finish(account: &Nu9Account, request: Request) -> Result<BuiltHwksOutput, String> {
    let commitment = account.export.account_commitment;
    let network = account.export.network;
    let operation = tagged(
        b"vizor-demo-wasm-op:nu9:",
        &[commitment.as_bytes(), &[network as u8], &request.body],
    );
    let child = SigningRequest::with_format(
        RequestId::new(tagged(b"vizor-demo-wasm-req:nu9:", &[&operation])),
        network,
        commitment,
        request.format,
        request.body.clone(),
    )
    .map_err(|e| format!("SigningRequest: {e:?}"))?;
    let round = SigningRoundRequest::new(
        LogicalOperationId::new(operation),
        network,
        commitment,
        vec![SigningRoundRequestChild::new(0, child)],
    )
    .map_err(|e| format!("SigningRoundRequest: {e:?}"))?;
    let encoded = round
        .encode()
        .map_err(|e| format!("encode SigningRoundRequest: {e:?}"))?;
    Ok(BuiltHwksOutput {
        request_protobuf_hex: hex::encode(encoded),
        round_digest_hex: hex::encode(round.round_digest().as_bytes()),
        hwks_hex: hex::encode(&request.body),
        sighash_hex: hex::encode(request.sighash),
        key_commitment_hex: request.key_commitment.map(hex::encode),
        recipient_address: request.recipient_address,
        hybrid: request.hybrid,
        amount_zat: request.amount_zat,
        fee_zat: request.fee_zat,
        input_zat: request.input_zat,
        change_zat: request.change_zat,
        expiry_height: request.header.expiry_height,
        total_inputs: request.total_inputs,
    })
}

/// A self key switch: `amount_zat` held under the old keys moves to the
/// account's own new keys, less the fee. HWKS v16 kind `01`.
pub fn build_key_upgrade_request(
    account_input: &[u8],
    amount_zat: u64,
) -> Result<BuiltHwksOutput, String> {
    checked_amount(amount_zat)?;
    let account = nu9_account(account_input)?;
    let header = header(account.params)?;
    let fee = FeeInputs::KeySwitch {
        joinsplits: 1,
        orchard_spends: 0,
    }
    .minimum_fee()
    .ok_or_else(|| "key switch fee".to_string())?;
    let input_zat = funding(&[amount_zat, fee.into_u64()])?;
    let tag = tagged(
        b"vizor-demo-nu9-key-upgrade:",
        &[
            account.export.account_commitment.as_bytes(),
            &amount_zat.to_le_bytes(),
        ],
    );
    let mut values = [0; KEY_SWITCH_INPUTS];
    values[0] = input_zat;
    let outputs: [Output; KEY_SWITCH_OUTPUTS] = [
        Output {
            to: account.switched.address_at(0u32, Scope::Internal),
            value: amount_zat,
            memo: MemoBytes::empty(),
            destination: Destination::Change,
        },
        Output {
            to: account.switched.address_at(0u32, Scope::External),
            value: 0,
            memo: MemoBytes::empty(),
            destination: Destination::Padding,
        },
    ];
    let mut splits = vec![1];
    let split = join_split(
        &mut splits,
        &account,
        &account.legacy,
        values,
        outputs,
        &tag,
        &mut StdRng::from_seed(tag),
    )?;
    // No spends from the closed Orchard pool.
    splits.push(0);
    // The commitment opens under a trapdoor that only this account derives.
    let extra = KeyCommitmentExtra::for_key_switch(&split.joinsplit().nullifiers[0]);
    let key_commitment =
        KeyCommitment::derive(&account.legacy, &extra, &account.trapdoor.trapdoor(&extra))
            .to_bytes();
    let sighash = Effects::new(
        header,
        fee,
        JoinSplitKind::KeySwitch {
            commitment: key_commitment,
            orchard: vec![],
        },
        vec![split],
    )
    .map_err(|e| format!("key switch effects: {e}"))?
    .sighash();
    finish(
        &account,
        Request {
            format: RequestFormat::HwksKeySwitch,
            body: hwks(1, header, fee.into_u64(), sighash, &splits),
            header,
            sighash,
            key_commitment: Some(key_commitment),
            recipient_address: None,
            hybrid: false,
            amount_zat,
            fee_zat: fee.into_u64(),
            input_zat,
            change_zat: 0,
            total_inputs: KEY_SWITCH_INPUTS as u16,
        },
    )
}

/// The Vault shows a memo only if it is printable ASCII, and refuses any other.
fn payment_memo(text: &str) -> Result<MemoBytes, String> {
    let text = text.trim();
    if text.is_empty() {
        return Ok(MemoBytes::empty());
    }
    if !text.bytes().all(|c| matches!(c, b'\n' | b' '..=b'~')) {
        return Err("Memo must be plain ASCII text for an NU9 payment".into());
    }
    MemoBytes::from_bytes(text.as_bytes()).map_err(|_| "Memo is longer than 512 bytes".to_string())
}

/// A payment from the account's new keys. HWKS v16 kind `03` with one
/// two-input JoinSplit and no transparent coins. `hybrid` pays a hybrid
/// receiver and delivers the change the same way.
pub fn build_nu9_payment_request(
    account_input: &[u8],
    amount_zat: u64,
    memo_text: &str,
    hybrid: bool,
) -> Result<BuiltHwksOutput, String> {
    checked_amount(amount_zat)?;
    let memo = payment_memo(memo_text)?;
    let account = nu9_account(account_input)?;
    let header = header(account.params)?;
    let fee = FeeInputs::Payment { two: 1, five: 0 }
        .minimum_fee()
        .ok_or_else(|| "payment fee".to_string())?;
    let input_zat = funding(&[amount_zat, PAYMENT_HEADROOM_ZAT])?;
    let change_zat = PAYMENT_HEADROOM_ZAT
        .checked_sub(fee.into_u64())
        .ok_or_else(|| "synthetic input insufficient for the fee".to_string())?;
    let network = account.params.network_type();
    let recipient_fvk = FullViewingKey::from(
        &SpendingKey::from_zip32_seed(
            &SYNTHETIC_RECIPIENT_SEED,
            network.coin_type(),
            zip32::AccountId::ZERO,
        )
        .map_err(|_| "failed to derive synthetic recipient FVK".to_string())?,
    );
    let change = account.switched.address_at(0u32, Scope::Internal);
    let (recipient, recipient_destination, change_destination, address) = if hybrid {
        let to = HybridViewingKey::new(recipient_fvk).receiver_at(1000u32, Scope::External);
        let own =
            HybridViewingKey::new(account.switched.clone()).receiver_at(0u32, Scope::Internal);
        let text = to.encode(network);
        (
            *to.ironwood(),
            Destination::Hybrid(Box::new(to), text.clone()),
            Destination::HybridChange(Box::new(own)),
            text,
        )
    } else {
        let to = recipient_fvk.address_at(1000u32, Scope::External);
        let text = orchard_ua(account.params, to)?;
        (
            to,
            Destination::Address(text.clone()),
            Destination::Change,
            text,
        )
    };
    let tag = tagged(
        b"vizor-demo-nu9-payment:",
        &[
            account.export.account_commitment.as_bytes(),
            &amount_zat.to_le_bytes(),
            &[u8::from(hybrid)],
            memo.as_slice(),
        ],
    );
    let mut values = [0; PAYMENT_INPUTS];
    values[0] = input_zat;
    let outputs: [Output; PAYMENT_INPUTS] = [
        Output {
            to: recipient,
            value: amount_zat,
            memo,
            destination: recipient_destination,
        },
        Output {
            to: change,
            value: change_zat,
            memo: MemoBytes::empty(),
            destination: change_destination,
        },
    ];
    let mut splits = vec![1];
    let split = join_split(
        &mut splits,
        &account,
        &account.switched,
        values,
        outputs,
        &tag,
        &mut StdRng::from_seed(tag),
    )?;
    // No transparent coins spent and none made.
    splits.extend([0, 0]);
    let sighash = Effects::new(header, fee, JoinSplitKind::Payment, vec![split])
        .map_err(|e| format!("payment effects: {e}"))?
        .sighash();
    finish(
        &account,
        Request {
            format: RequestFormat::HwksPqShielded,
            body: hwks(3, header, fee.into_u64(), sighash, &splits),
            header,
            sighash,
            key_commitment: None,
            recipient_address: Some(address),
            hybrid,
            amount_zat,
            fee_zat: fee.into_u64(),
            input_zat,
            change_zat,
            total_inputs: PAYMENT_INPUTS as u16,
        },
    )
}

/// The account's own hybrid receive address: the first external receiver of
/// the keys it holds after the key switch.
pub fn derive_hybrid_address(account_input: &[u8]) -> Result<String, String> {
    let account = nu9_account(account_input)?;
    Ok(HybridViewingKey::new(account.switched)
        .receiver_at(0u32, Scope::External)
        .encode(account.params.network_type()))
}

thread_local! {
    // Compiling the statement takes a moment. Do it once per page.
    static KEY_SWITCH_VERIFIER: OnceCell<Result<KeySwitchAuthKey, String>> =
        const { OnceCell::new() };
}

fn key_switch_proof_is_valid(commitment: &[u8; 64], sighash: &[u8; 32], proof: &[u8]) -> bool {
    KEY_SWITCH_VERIFIER.with(|cell| {
        cell.get_or_init(KeySwitchAuthKey::new)
            .as_ref()
            .is_ok_and(|key| {
                key.verify(
                    &KeyCommitment::from_bytes(*commitment),
                    sighash,
                    &KeySwitchAuthProof::from_bytes(proof.to_vec()),
                )
            })
    })
}

/// Check the authorization Vault returned for a request this demo built.
///
/// A payment carries a Bonsai signature over the request's digest and its
/// whole input range, checked under the key of the scanned account. A key
/// switch carries a device proof that opens `key_commitment` for that digest.
/// Fails closed on a response for another request, account or network.
pub fn verify_hwks_response(
    account_input: &[u8],
    request_protobuf: &[u8],
    response_protobuf: &[u8],
    key_commitment: Option<&[u8; 64]>,
) -> Result<CryptoVerifyOutput, String> {
    let account = nu9_account(account_input)?;
    let request = SigningRoundRequest::decode(request_protobuf)
        .map_err(|e| format!("Invalid vv-round-request Protobuf: {e:?}"))?;
    let format = request.format();
    let pool = match format {
        RequestFormat::HwksKeySwitch => "key-switch",
        RequestFormat::HwksPqShielded => "pq-shielded",
        RequestFormat::Pczt => return Err("Not an HWKS request".into()),
    };
    let fail = |digest: String, reason: &str| CryptoVerifyOutput {
        ok: false,
        crypto_verified: false,
        reason: Some(reason.into()),
        round_digest_hex: hex::encode(request.round_digest().as_bytes()),
        signature_digest_hex: digest,
        network: request.network() as u8,
        account_short_id: hex::encode(&request.account_commitment().as_bytes()[..4]),
        signature_count: 0,
        pool,
    };
    if request.account_commitment() != account.export.account_commitment
        || request.network() != account.export.network
    {
        return Ok(fail(String::new(), "Request is for another account"));
    }
    let [child] = request.children() else {
        return Err("Expected one HWKS request".into());
    };
    let body = child.request().body();
    // One JoinSplit, as this demo builds. Its input count bounds the signed range.
    let (Some(sighash), Some([1, inputs, _])) = (
        body.get(DIGEST_OFFSET..DIGEST_OFFSET + 32)
            .and_then(|digest| <[u8; 32]>::try_from(digest).ok()),
        body.get(SPLIT_HEADER_OFFSET - 1..SPLIT_HEADER_OFFSET + 2),
    ) else {
        return Err("Unsupported HWKS request".into());
    };
    let response =
        match SigningRoundResponse::decode_for_request(response_protobuf, &request, false) {
            Ok(response) => response,
            Err(ProtocolError::InvalidProtobuf) => {
                return Err("Invalid vv-round-response Protobuf for this request".into());
            }
            Err(_) => return Ok(fail(String::new(), "Response is bound to another request")),
        };
    let [item] = response.children() else {
        return Ok(fail(String::new(), "Member count mismatch"));
    };
    let (bytes, valid) = match (item.authorization(), format) {
        (Some(ShieldedAuthorization::PqShielded(signature)), RequestFormat::HwksPqShielded) => (
            signature,
            bonsai_lite::verify(
                &account.public_key,
                &payment_message(&sighash, &(0..u16::from(*inputs))),
                BONSAI_V2.context,
                signature,
            ),
        ),
        (Some(ShieldedAuthorization::KeySwitch(proof)), RequestFormat::HwksKeySwitch) => {
            let commitment = key_commitment
                .ok_or_else(|| "Key switch verification needs its commitment".to_string())?;
            (
                proof,
                key_switch_proof_is_valid(commitment, &sighash, proof),
            )
        }
        _ => return Ok(fail(String::new(), "Wrong authorization kind")),
    };
    let digest = hex::encode(Sha256::digest(bytes.as_slice()));
    if !valid {
        return Ok(fail(
            digest,
            match format {
                RequestFormat::HwksKeySwitch => "Key switch device proof verification failed",
                _ => "Bonsai payment signature verification failed",
            },
        ));
    }
    Ok(CryptoVerifyOutput {
        ok: true,
        crypto_verified: true,
        reason: None,
        round_digest_hex: hex::encode(request.round_digest().as_bytes()),
        signature_digest_hex: digest,
        network: request.network() as u8,
        account_short_id: hex::encode(&request.account_commitment().as_bytes()[..4]),
        signature_count: 1,
        pool,
    })
}

// ---------------------------------------------------------------------------
// WASM Bindings
// ---------------------------------------------------------------------------

fn to_json<T: Serialize>(result: Result<T, String>) -> Result<String, JsValue> {
    let value = result.map_err(|e| JsValue::from_str(&e))?;
    serde_json::to_string(&value).map_err(|e| JsValue::from_str(&e.to_string()))
}

#[wasm_bindgen]
pub fn build_key_upgrade_request_json(
    account_bytes: &[u8],
    amount_zat: u64,
) -> Result<String, JsValue> {
    to_json(build_key_upgrade_request(account_bytes, amount_zat))
}

#[wasm_bindgen]
pub fn build_nu9_payment_request_json(
    account_bytes: &[u8],
    amount_zat: u64,
    memo: &str,
    hybrid: bool,
) -> Result<String, JsValue> {
    to_json(build_nu9_payment_request(
        account_bytes,
        amount_zat,
        memo,
        hybrid,
    ))
}

#[wasm_bindgen]
pub fn derive_hybrid_address_from_account(account_bytes: &[u8]) -> Result<String, String> {
    derive_hybrid_address(account_bytes)
}

#[wasm_bindgen]
pub fn verify_hwks_response_json(
    account_bytes: &[u8],
    request_protobuf: &[u8],
    response_protobuf: &[u8],
    key_commitment_hex: &str,
) -> Result<String, JsValue> {
    let commitment = if key_commitment_hex.trim().is_empty() {
        None
    } else {
        let bytes = hex::decode(key_commitment_hex.trim())
            .map_err(|e| JsValue::from_str(&format!("invalid key commitment hex: {e}")))?;
        Some(
            <[u8; 64]>::try_from(bytes)
                .map_err(|_| JsValue::from_str("key commitment must be 64 bytes"))?,
        )
    };
    to_json(verify_hwks_response(
        account_bytes,
        request_protobuf,
        response_protobuf,
        commitment.as_ref(),
    ))
}

#[cfg(test)]
#[path = "nu9_tests.rs"]
mod tests;
