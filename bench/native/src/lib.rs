//! Debug-only public Testnet fixture. No store, credential input or import API.
#[cfg(not(debug_assertions))]
compile_error!("the fixture signer is only available in debug builds");
use serde_json::{Value, json};
use std::{
    collections::VecDeque,
    time::{Duration, Instant},
};
use vault_core::{
    SupportedConsensusBranch, signing_round_verification::SigningRoundLimits, spend::SpendPolicy,
};
use vault_protocol::{
    self as wire, Message, NetworkId, ReassemblyLifetime, UrFragmentEncoder, UrMessageType,
    pq_transparent::{
        PqTransparentReassembler, PqTransparentReceiveStatus as PqStatus, PqTransparentRequest,
    },
    signing_round::{
        SigningRoundRequestReassembler, SigningRoundRequestReceiveStatus as RoundStatus,
    },
};
use vault_store::{
    native_operation::{PreparedPqOperation, PreparedSigningRound},
    native_vault::{
        VaultDraft, VaultMaterial, VaultProcessViewingIdentity, pq_transparent::PqSpend,
    },
};

type Result<T> = std::result::Result<T, &'static str>;
fn fixture() -> Result<VaultMaterial> {
    // The same published zero-entropy vector as vault-store's synthetic_words.
    let mut words = [0; 24];
    words[23] = 102;
    VaultDraft::restore_for_network(&words, NetworkId::Testnet)
        .and_then(|draft| draft.complete_restore())
        .map_err(|_| "fixture")
}

enum Review {
    Pq(Box<PreparedPqOperation>),
    Round(Box<PreparedSigningRound>),
}
struct Pending {
    identity: VaultProcessViewingIdentity,
    operation: Review,
    digest: [u8; 32],
    expires: Instant,
}
enum Scan {
    Pq(PqTransparentReassembler<PqTransparentRequest>),
    Round(SigningRoundRequestReassembler),
}
#[derive(Default)]
struct Session {
    scan: Option<Scan>,
    pending: Option<Pending>,
    recent: VecDeque<[u8; 32]>,
}
impl Session {
    fn reset(&mut self) {
        self.scan = None;
        self.pending = None;
    }
    fn command(&mut self, cmd: &str) -> Result<Value> {
        match cmd {
            "reset" => {
                self.reset();
                Ok(json!({"idle":true}))
            }
            "account" => {
                self.reset();
                let identity = fixture()?
                    .process_viewing_identity()
                    .map_err(|_| "identity")?;
                let keys = fixture()?
                    .pq_account_keys(None, &identity)
                    .map_err(|_| "keys")?;
                let export = identity
                    .account_export()
                    .map_err(|_| "account")?
                    .with_pq_keys(Some(keys));
                let mut encoder =
                    UrFragmentEncoder::for_account_multipart(&Message::AccountExport(export), 300)
                        .map_err(|_| "account QR")?;
                let frames = (0..encoder.fragment_count())
                    .map(|_| encoder.next_fragment())
                    .collect::<std::result::Result<Vec<_>, _>>()
                    .map_err(|_| "account frames")?;
                Ok(json!({"frames":frames}))
            }
            "approve" => self.approve(),
            _ => self.receive(cmd.strip_prefix("scan ").ok_or("command")?),
        }
    }
    fn receive(&mut self, frame: &str) -> Result<Value> {
        if self.pending.is_some() {
            return Err("already reviewing");
        }
        if self.scan.is_none() {
            self.scan = Some(match wire::ur_message_type(frame) {
                UrMessageType::PqRequest => Scan::Pq(PqTransparentReassembler::requests(
                    ReassemblyLifetime::Untimed,
                )),
                UrMessageType::RoundRequest => {
                    Scan::Round(SigningRoundRequestReassembler::new_untimed())
                }
                _ => return Err("request family"),
            });
        }
        let (digest, identity, operation, summary) = match self.scan.as_mut().ok_or("scan")? {
            Scan::Pq(rx) => match rx.receive(frame, Duration::ZERO).map_err(|_| "PQ frame")? {
                PqStatus::Pending { .. } => return Ok(json!({"pending":true})),
                PqStatus::Duplicate { .. } => return Ok(json!({"duplicate":true})),
                PqStatus::Complete(request) => {
                    let digest = *request.request_digest().as_bytes();
                    let identity = fixture()?
                        .process_viewing_identity()
                        .map_err(|_| "identity")?;
                    let prepared = identity
                        .prepare_pq_transparent(request)
                        .map_err(|_| "PQ review")?;
                    let review = prepared.review();
                    let PqSpend::PqCoins { inputs } = review.spend() else {
                        return Err("unsupported spend");
                    };
                    let summary = format!(
                        "PQ · {inputs} inputs\n{} zat leaving · {} zat fee",
                        review.total_leaving(),
                        review.fee()
                    );
                    (digest, identity, Review::Pq(Box::new(prepared)), summary)
                }
            },
            Scan::Round(rx) => match rx
                .receive(frame, Duration::ZERO)
                .map_err(|_| "round frame")?
            {
                RoundStatus::Pending { .. } => return Ok(json!({"pending":true})),
                RoundStatus::Duplicate { .. } => return Ok(json!({"duplicate":true})),
                RoundStatus::Complete(request) => {
                    let digest = *request.round_digest().as_bytes();
                    let identity = fixture()?
                        .process_viewing_identity()
                        .map_err(|_| "identity")?;
                    let first = request.children().first().ok_or("empty")?.request();
                    let branch =
                        SupportedConsensusBranch::from_pczt(first.pczt(), wire::MAX_PCZT_BYTES)
                            .map_err(|_| "branch")?;
                    let policy = SpendPolicy::provisional_exact(NetworkId::Testnet, branch);
                    let limits = SigningRoundLimits::new(
                        wire::MAX_SIGNING_ROUND_MEMBERS,
                        5120,
                        wire::MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
                        2787347,
                        wire::MAX_SIGNING_ROUND_MEMBERS,
                    )
                    .map_err(|_| "limits")?;
                    let prepared = identity
                        .prepare_signing_request(policy, *request, limits)
                        .map_err(|_| "round review")?;
                    prepared
                        .response_projection(600)
                        .map_err(|_| "response capacity")?;
                    let review = prepared.review();
                    let summary = format!(
                        "Ordinary · {} members\n{} zat leaving · {} zat fee",
                        prepared.member_reviews().len(),
                        review.total_leaving_zat(),
                        review.fee_zat()
                    );
                    (digest, identity, Review::Round(Box::new(prepared)), summary)
                }
            },
        };
        if self.recent.contains(&digest) {
            return Err("replay");
        }
        self.scan = None;
        self.pending = Some(Pending {
            identity,
            operation,
            digest,
            expires: Instant::now() + Duration::from_secs(120),
        });
        Ok(json!({"review":summary}))
    }
    fn approve(&mut self) -> Result<Value> {
        let Pending {
            identity,
            operation,
            digest,
            expires,
        } = self.pending.take().ok_or("no review")?;
        if Instant::now() >= expires {
            return Err("review expired");
        }
        let start = Instant::now();
        let encoder = match operation {
            Review::Pq(prepared) => {
                let binding = prepared.review().hash();
                let op = prepared.approve(binding).map_err(|_| "approval")?;
                let lease = *op.lease_bytes();
                let response = fixture()?
                    .finish_pq_transparent_authorized(op, &lease, None, &identity)
                    .map_err(|_| "PQ signing")?;
                UrFragmentEncoder::for_pq_transparent_response(&response, 600)
            }
            Review::Round(prepared) => {
                let binding = prepared.review().binding();
                let op = prepared.approve(binding).map_err(|_| "approval")?;
                let lease = *op.lease_bytes();
                let response = fixture()?
                    .finish_signing_round_authorized(op, &lease, &identity)
                    .map_err(|_| "round signing")?;
                UrFragmentEncoder::for_signing_round_response(response.response(), 600)
            }
        }
        .map_err(|_| "response")?;
        let sign_ms = start.elapsed().as_millis();
        if sign_ms >= 120000 {
            return Err("signing deadline");
        }
        if self.recent.len() == 128 {
            self.recent.pop_front();
        }
        self.recent.push_back(digest);
        let primary = encoder.fragment_count();
        let budget =
            wire::signing_response_repair_budget(primary, &[]).map_err(|_| "repair budget")?;
        let tail = encoder.repair_tail(budget).map_err(|_| "repair")?;
        let frames = (1..=primary as u32)
            .chain(tail)
            .map(|seq| encoder.fragment_with_sequence(seq))
            .collect::<std::result::Result<Vec<_>, _>>()
            .map_err(|_| "frame")?;
        Ok(json!({"frames":frames,"primary":primary,"sign_ms":sign_ms}))
    }
}

use std::{
    ffi::{CString, c_char},
    sync::{LazyLock, Mutex},
};

static SESSION: LazyLock<Mutex<Session>> = LazyLock::new(|| Mutex::new(Session::default()));

/// # Safety
/// Input points to len readable bytes for this call. Release the returned
/// allocation exactly once with qr_bench_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_bench(input: *const u8, len: usize) -> *mut c_char {
    let result = std::panic::catch_unwind(|| {
        if input.is_null() || !(1..=4104).contains(&len) {
            return Err("input");
        }
        // SAFETY: the Dart owner keeps this bounded allocation live for the call.
        let bytes = unsafe { std::slice::from_raw_parts(input, len) };
        let cmd = std::str::from_utf8(bytes).map_err(|_| "encoding")?;
        let mut session = SESSION.lock().map_err(|_| "retired")?;
        let result = session.command(cmd);
        if result.is_err() {
            session.reset();
        }
        result
    })
    .unwrap_or(Err("retired"))
    .unwrap_or_else(|reason| json!({"error":reason}));
    CString::new(result.to_string()).map_or(std::ptr::null_mut(), CString::into_raw)
}

/// # Safety
/// The pointer came from qr_bench and has not been released yet.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn qr_bench_free(value: *mut c_char) {
    if !value.is_null() {
        // SAFETY: this consumes exactly the allocation returned to the Dart owner.
        drop(unsafe { CString::from_raw(value) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn immutable_fixture_and_one_use_approval() {
        let mut session = Session::default();
        assert_eq!(
            session.command("account").unwrap(),
            session.command("account").unwrap()
        );
        assert!(session.command("approve").is_err());
        assert!(session.command("scan ur:vv-account/aa").is_err());
    }
}
