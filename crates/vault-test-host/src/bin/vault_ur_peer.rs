//! Test-only stdin peer for Vizor Wallet's end-to-end tests. It signs with a
//! synthetic restored test account, and only: exact public vectors, an
//! independently rebuilt Quantum-Safe payment, and Wallet's parity cases,
//! whose review facts each case pins (see `parity`).
use serde::Deserialize;
use std::{
    io::{self, BufRead, Read, Write},
    time::Instant,
};
use vault_core::{
    SupportedConsensusBranch, signing_round_verification::SigningRoundLimits, spend::SpendPolicy,
};
use vault_protocol::{
    Message, NetworkId, ReassemblyLifetime, UrFragmentEncoder as Encoder, pq_transparent::*,
    signing_limits::*, signing_round::*,
};
use vault_store::{
    native_operation::{PreparedPqOperation, PreparedSigningRound},
    native_vault::{VaultDraft, VaultMaterial},
    passphrase::NativePassphrase,
};
use zeroize::Zeroizing;
#[path = "vault_ur_peer/dynamic.rs"]
mod dynamic;
#[path = "vault_ur_peer/parity.rs"]
mod parity;
const PAY: &[u8] = include_bytes!(
    "../../../../fixtures/hash-domains-v1/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-request.cbor"
);
const PQ: &[u8] = include_bytes!(
    "../../../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs/send.request.cbor"
);
const N: NetworkId = NetworkId::Testnet;
const SIZE: usize = RESPONSE_FRAGMENT_BYTES;
/// Fragments in the app's primary account display.
const ACCOUNT_FRAMES: usize = 2;
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Command {
    v: u8,
    seq: u32,
    op: String,
    #[serde(default, deserialize_with = "present")]
    case: Option<String>,
    #[serde(default, deserialize_with = "present")]
    ur: Option<Zeroizing<String>>,
    #[serde(default, deserialize_with = "present")]
    review_seq: Option<u32>,
}
fn present<'de, D: serde::Deserializer<'de>, T: Deserialize<'de>>(
    d: D,
) -> Result<Option<T>, D::Error> {
    T::deserialize(d).map(Some)
}
type Fault = (&'static str, &'static str, u8);
const BAD: Fault = ("control", "bad_state", 20);
const DENY: Fault = ("fixture", "not_allowed", 20);
const FRAME: Fault = ("transport", "bad_frame", 10);
const REVIEW: Fault = ("review", "policy", 10);
const INTERNAL: Fault = ("approve", "internal", 30);
const LIMIT: Fault = ("emit", "limit", 30);
type R<T> = Result<T, Fault>;
fn signer() -> R<VaultMaterial> {
    signer_on(N)
}
/// The published zero-entropy BIP 39 vector, restored on `network`.
fn signer_on(network: NetworkId) -> R<VaultMaterial> {
    let mut words = [0; 24];
    words[23] = 102;
    VaultDraft::restore_for_network(&words, network)
        .and_then(|d| d.complete_restore())
        .map_err(|_| INTERNAL)
}
enum Prepared {
    Pay(Box<PreparedSigningRound>),
    Pq(Box<PreparedPqOperation>),
}
enum State {
    Start,
    Ready,
    Export(Encoder),
    Receiving,
    Review(u32, Prepared, usize, usize),
    /// A reviewed parity request, with its projected response size when the
    /// request family predicts one.
    ParityReview(u32, Prepared, Option<(usize, usize)>),
    Sending(Encoder),
    Done,
}
struct Peer {
    state: State,
    case: String,
    /// A parity case, with the QR rounds still to sign.
    parity: Option<(parity::Case, u32)>,
    clock: Instant,
    pay: SigningRoundRequestReassembler,
    pq: PqTransparentReassembler<PqTransparentRequest>,
}
impl Peer {
    fn network(&self) -> NetworkId {
        self.parity.as_ref().map_or(N, |(case, _)| case.network)
    }
    fn export(&self) -> R<Encoder> {
        let s = signer_on(self.network())?;
        let phrase = match self.case.as_str() {
            "acct-a" => Some("Café"),
            "acct-a-return" => Some("Cafe\u{301}"),
            "acct-b" | "acct-wrong" => Some("Cafe"),
            _ => None,
        };
        let pass = phrase
            .map(|p| NativePassphrase::from_utf8(Zeroizing::new(p.as_bytes().to_vec())))
            .transpose()
            .map_err(|_| INTERNAL)?;
        let id = match &pass {
            Some(p) => s.process_viewing_identity_with_passphrase(p),
            None => s.process_viewing_identity(),
        }
        .map_err(|_| INTERNAL)?;
        let mut a = id.account_export().map_err(|_| INTERNAL)?;
        if self.parity.is_some()
            || matches!(
                self.case.as_str(),
                "acct-keys" | "acct-wrong" | "pq-dynamic"
            )
        {
            a = a.with_pq_keys(Some(
                s.pq_account_keys(pass.as_ref(), &id)
                    .map_err(|_| INTERNAL)?,
            ));
        }
        // The app's primary account density: the canonical account in two
        // fragments (vault-mobile `ACCOUNT_DENSITY_FRAME_COUNTS`). One frame
        // no longer fits the QR side bound once the account carries its
        // Quantum-Safe keys.
        let message = Message::AccountExport(a);
        let bytes = message.encode().map_err(|_| LIMIT)?.len();
        let encoder = Encoder::for_account_multipart(&message, bytes.div_ceil(ACCOUNT_FRAMES))
            .map_err(|_| LIMIT)?;
        if encoder.fragment_count() != ACCOUNT_FRAMES {
            return Err(LIMIT);
        }
        Ok(encoder)
    }
    fn feed(&mut self, seq: u32, ur: &str) -> R<&'static str> {
        if ur.len() > 4096 || !ur.is_ascii() {
            return Err(FRAME);
        }
        self.state = State::Receiving;
        if self.parity.is_some() {
            return self.feed_parity(seq, ur);
        }
        let (prepared, len, count, limit) = match self.case.as_str() {
            "pay-one" | "ordinary-review" | "tex-review" => {
                let SigningRoundRequestReceiveStatus::Complete(req) = self
                    .pay
                    .receive(ur, self.clock.elapsed())
                    .map_err(|_| FRAME)?
                else {
                    return Ok("progress");
                };
                if req.network() != N
                    || (self.case == "pay-one" && req.encode().map_err(|_| FRAME)? != PAY)
                    || req.children().len() != if self.case == "tex-review" { 2 } else { 1 }
                {
                    return Err(DENY);
                }
                let branch = SupportedConsensusBranch::from_pczt(
                    req.children()[0].request().pczt(),
                    vault_core::MAX_PCZT_BYTES,
                )
                .map_err(|_| REVIEW)?;
                let id = signer()?.process_viewing_identity().map_err(|_| INTERNAL)?;
                let p = id
                    .prepare_signing_request(
                        SpendPolicy::provisional_exact(N, branch),
                        *req,
                        SigningRoundLimits::for_signing_request().map_err(|_| REVIEW)?,
                    )
                    .map_err(|_| REVIEW)?;
                let expected=SigningRoundResponse::decode(include_bytes!("../../../../fixtures/hash-domains-v1/signing-round-v1/testnet/base-ordinary-ironwood/rounds/000-response.cbor")).map_err(|_|DENY)?;
                if self.case != "pay-one" {
                    if p.review().total_leaving_zat() != 100_000 + p.review().fee_zat()
                        || p.review().verified_intermediates().len()
                            != usize::from(self.case == "tex-review")
                    {
                        return Err(DENY);
                    }
                } else if p.review().binding().as_bytes()
                    != expected.aggregate_review_hash().as_bytes()
                {
                    return Err(("fixture", "binding", 20));
                }
                let g = p.response_projection(SIZE).map_err(|_| LIMIT)?;
                (
                    Prepared::Pay(Box::new(p)),
                    g.canonical_bytes(),
                    g.fragment_count(),
                    ORDINARY_RESPONSE,
                )
            }
            "pq-small" | "pq-wallet" | "pq-dynamic" => {
                let PqTransparentReceiveStatus::Complete(req) = self
                    .pq
                    .receive(ur, self.clock.elapsed())
                    .map_err(|_| FRAME)?
                else {
                    return Ok("progress");
                };
                let id = signer()?.process_viewing_identity().map_err(|_| INTERNAL)?;
                let fixed = PqTransparentRequest::decode(PQ).map_err(|_| DENY)?;
                // Derive only from the compiled vector, never from incoming funding.
                let mut dynamic_fee = None;
                let reference = if self.case == "pq-dynamic" {
                    let (expected, fee) = dynamic::reference(req.request_id())?;
                    dynamic_fee = Some(fee);
                    expected
                } else if self.case == "pq-wallet" {
                    let raw = fixed.funding().next().ok_or(DENY)?;
                    let (_, unsigned) =
                        vault_test_host::pq_wallet::without_signatures(raw).map_err(|_| DENY)?;
                    if raw == unsigned || fixed.funding().len() != 1 {
                        return Err(DENY);
                    }
                    PqTransparentRequest::new(
                        fixed.request_id(),
                        N,
                        fixed.account_commitment(),
                        fixed.pczt(),
                        &[&unsigned],
                    )
                    .map_err(|_| DENY)?
                } else {
                    fixed
                };
                if req.network() != N
                    || req.encode().map_err(|_| FRAME)? != reference.encode().map_err(|_| DENY)?
                {
                    return Err(DENY);
                }
                let binding = id
                    .review_pq_transparent(&reference)
                    .map_err(|_| REVIEW)?
                    .hash();
                let p = id.prepare_pq_transparent(req).map_err(|_| REVIEW)?;
                let reviews: serde_json::Value = serde_json::from_slice(include_bytes!(
                    "../../../../fixtures/hash-domains-v1/adapter-contracts/pq-review.json"
                ))
                .map_err(|_| DENY)?;
                let expected = &reviews["families"][0]["cases"][0]["review"];
                if let Some(fee) = dynamic_fee {
                    if binding != p.review().hash()
                        || p.review().input_value() != 1_000_000
                        || p.review().fee() != fee
                        // Scope 0 is an own-address payment, not verified return.
                        || p.review().total_leaving() != 1_000_000
                        || p.review().recipient_count() != 2
                        || p.review().outputs().len()!=2
                        || p.review().outputs()[0].value()!=100_000
                        || p.review().outputs()[0].is_claimed_own_key()
                        || !p.review().outputs()[1].is_claimed_own_key()
                        || p.review().outputs()[1].value()!=900_000-fee
                    {
                        return Err(DENY);
                    }
                } else if binding != p.review().hash()
                    || (self.case == "pq-small"
                        && expected["review_binding"] != hex::encode(p.review().hash().as_bytes()))
                    || expected["content"]["input_zat"] != p.review().input_value()
                    || expected["content"]["expiry_height"] != p.review().expiry_height()
                    || expected["content"]["fee_zat"] != p.review().fee()
                    || expected["content"]["total_leaving_zat"] != p.review().total_leaving()
                {
                    return Err(("fixture", "binding", 20));
                }
                let sig = PqInputSignature::new(0, &[0; PQ_SIGNATURE_BYTES]).map_err(|_| LIMIT)?;
                let len = PqTransparentResponse::new(p.request(), vec![sig])
                    .and_then(|r| r.encode())
                    .map_err(|_| LIMIT)?
                    .len();
                if expected["projected_response_geometry"]["canonical_bytes"] != len {
                    return Err(LIMIT);
                }
                (
                    Prepared::Pq(Box::new(p)),
                    len,
                    len.div_ceil(SIZE),
                    PQ_RESPONSE,
                )
            }
            _ => return Err(DENY),
        };
        if len > limit.bytes || count > limit.frames {
            return Err(LIMIT);
        }
        self.state = State::Review(seq, prepared, len, count);
        Ok("reviewed")
    }
    /// Reviews one parity request against its case's pinned facts.
    fn feed_parity(&mut self, seq: u32, ur: &str) -> R<&'static str> {
        let Some((case, _)) = self.parity.as_ref() else {
            return Err(BAD);
        };
        let network = case.network;
        let id = signer_on(network)?
            .process_viewing_identity()
            .map_err(|_| INTERNAL)?;
        let (prepared, projected) = match case.family {
            parity::Family::Round => {
                let SigningRoundRequestReceiveStatus::Complete(req) = self
                    .pay
                    .receive(ur, self.clock.elapsed())
                    .map_err(|_| FRAME)?
                else {
                    return Ok("progress");
                };
                if req.network() != network {
                    return Err(DENY);
                }
                let first = req.children().first().ok_or(DENY)?;
                let branch = SupportedConsensusBranch::from_pczt(
                    first.request().pczt(),
                    vault_core::MAX_PCZT_BYTES,
                )
                .map_err(|_| REVIEW)?;
                let p = id
                    .prepare_signing_request(
                        SpendPolicy::provisional_exact(network, branch),
                        *req,
                        SigningRoundLimits::for_signing_request().map_err(|_| REVIEW)?,
                    )
                    .map_err(|_| REVIEW)?;
                parity::check_round(case, &p)?;
                let g = p.response_projection(SIZE).map_err(|_| LIMIT)?;
                if g.canonical_bytes() > ORDINARY_RESPONSE.bytes
                    || g.fragment_count() > ORDINARY_RESPONSE.frames
                {
                    return Err(LIMIT);
                }
                (
                    Prepared::Pay(Box::new(p)),
                    Some((g.canonical_bytes(), g.fragment_count())),
                )
            }
            parity::Family::Pq => {
                let PqTransparentReceiveStatus::Complete(req) = self
                    .pq
                    .receive(ur, self.clock.elapsed())
                    .map_err(|_| FRAME)?
                else {
                    return Ok("progress");
                };
                if req.network() != network {
                    return Err(DENY);
                }
                let p = id.prepare_pq_transparent(req).map_err(|_| REVIEW)?;
                parity::check_pq(case, p.review())?;
                // The response's size depends on how many coins of each kind
                // the request spends; `approve` bounds the actual response.
                (Prepared::Pq(Box::new(p)), None)
            }
        };
        self.state = State::ParityReview(seq, prepared, projected);
        Ok("reviewed")
    }
    fn approve(&mut self, n: u32) -> R<()> {
        if self.parity.is_some() {
            return self.approve_parity(n);
        }
        if !matches!(
            self.case.as_str(),
            "pay-one" | "pq-small" | "pq-wallet" | "pq-dynamic"
        ) {
            return Err(DENY);
        }
        let State::Review(seq, p, len, count) = std::mem::replace(&mut self.state, State::Done)
        else {
            return Err(BAD);
        };
        if seq != n {
            return Err(BAD);
        }
        let s = signer()?;
        let id = s.process_viewing_identity().map_err(|_| INTERNAL)?;
        let (encoder, actual, _) = sign(s, &id, p)?;
        if actual != len || encoder.fragment_count() != count {
            return Err(LIMIT);
        }
        self.state = State::Sending(encoder);
        Ok(())
    }
    fn approve_parity(&mut self, n: u32) -> R<()> {
        let State::ParityReview(seq, p, projected) =
            std::mem::replace(&mut self.state, State::Done)
        else {
            return Err(BAD);
        };
        if seq != n {
            return Err(BAD);
        }
        let s = signer_on(self.network())?;
        let id = s.process_viewing_identity().map_err(|_| INTERNAL)?;
        let (encoder, actual, limit) = sign(s, &id, p)?;
        if actual > limit.bytes
            || encoder.fragment_count() > limit.frames
            || projected
                .is_some_and(|(len, count)| (len, count) != (actual, encoder.fragment_count()))
        {
            return Err(LIMIT);
        }
        self.state = State::Sending(encoder);
        Ok(())
    }
    fn step(&mut self, c: Command) -> R<(&'static str, Option<Zeroizing<String>>)> {
        use State::*;
        let event = match (&mut self.state, c.op.as_str(), c.case, c.ur, c.review_seq) {
            (Start, "open", Some(id), None, None) => {
                if !matches!(
                    id.as_str(),
                    "acct-base"
                        | "acct-keys"
                        | "acct-a"
                        | "acct-b"
                        | "acct-a-return"
                        | "acct-wrong"
                        | "pay-one"
                        | "pq-small"
                        | "pq-wallet"
                        | "pq-dynamic"
                        | "ordinary-review"
                        | "tex-review"
                ) {
                    let case = parity::case(&id).ok_or(DENY)?;
                    let rounds = case.rounds;
                    self.parity = Some((case, rounds));
                }
                self.case = id;
                self.state = Ready;
                "ready"
            }
            (Ready, "export", None, None, None) if self.case != "spent" => {
                self.state = Export(self.export()?);
                "account_ready"
            }
            (Export(e) | Sending(e), "next", None, None, None) => {
                return Ok((
                    "frame",
                    Some(Zeroizing::new(e.next_fragment().map_err(|_| LIMIT)?)),
                ));
            }
            (Export(_), "end_export", None, None, None) => {
                self.state = Ready;
                "ready"
            }
            (Ready | Receiving, "feed", None, Some(ur), None) => self.feed(c.seq, &ur)?,
            (Review(..) | ParityReview(..), "approve", None, None, Some(n)) => {
                self.approve(n)?;
                "response_ready"
            }
            (Sending(_), "done", None, None, None) => {
                self.state = Ready;
                // A parity case signs each of its rounds once; others sign once.
                match self.parity.as_mut() {
                    Some((_, rounds)) if *rounds > 1 => *rounds -= 1,
                    _ => {
                        self.parity = None;
                        self.case = "spent".into();
                    }
                }
                "ready"
            }
            (Ready, "close", None, None, None) => {
                self.state = Done;
                "closed"
            }
            (
                Ready | Export(_) | Receiving | Review(..) | ParityReview(..) | Sending(_),
                "cancel",
                None,
                None,
                None,
            ) => {
                self.pay.cancel();
                self.pq.cancel();
                self.state = Done;
                "cancelled"
            }
            _ => return Err(BAD),
        };
        Ok((event, None))
    }
}
/// Approves the reviewed request with its own binding and signs it through
/// the test-authorization path. Returns the response encoder, its canonical
/// length and the family's response bound.
fn sign(
    s: VaultMaterial,
    id: &vault_store::native_vault::VaultProcessViewingIdentity,
    p: Prepared,
) -> R<(Encoder, usize, vault_protocol::ResponseLimit)> {
    Ok(match p {
        Prepared::Pay(p) => {
            let b = p.review().binding();
            let op = p.approve(b).map_err(|_| INTERNAL)?;
            let lease = Zeroizing::new(*op.lease_bytes());
            let r = s
                .finish_signing_round_authorized(op, &lease, id)
                .map_err(|_| INTERNAL)?;
            (
                Encoder::for_signing_round_response(r.response(), SIZE).map_err(|_| LIMIT)?,
                r.canonical_response().len(),
                ORDINARY_RESPONSE,
            )
        }
        Prepared::Pq(p) => {
            let b = p.review().hash();
            let op = p.approve(b).map_err(|_| INTERNAL)?;
            let lease = Zeroizing::new(*op.lease_bytes());
            let r = s
                .finish_pq_transparent_authorized(op, &lease, None, id)
                .map_err(|_| INTERNAL)?;
            (
                Encoder::for_pq_transparent_response(&r, SIZE).map_err(|_| LIMIT)?,
                r.encode().map_err(|_| LIMIT)?.len(),
                PQ_RESPONSE,
            )
        }
    })
}
fn fresh() -> Peer {
    Peer {
        state: State::Start,
        case: String::new(),
        parity: None,
        clock: Instant::now(),
        pay: SigningRoundRequestReassembler::new_untimed(),
        pq: PqTransparentReassembler::requests(ReassemblyLifetime::Untimed),
    }
}

fn run() -> Result<u8, ()> {
    let mut peer = fresh();
    let mut input = io::stdin().lock();
    let mut out = io::stdout().lock();
    for seq in 1..=1024 {
        let mut line = Zeroizing::new(Vec::with_capacity(8192));
        input
            .by_ref()
            .take(8192)
            .read_until(b'\n', &mut line)
            .map_err(|_| ())?;
        if line.last() != Some(&b'\n') {
            return Ok(20);
        }
        let Ok(c) = serde_json::from_slice::<Command>(&line) else {
            return Ok(20);
        };
        let reply = if c.seq == seq && c.v == 1 {
            peer.step(c)
        } else {
            Err(BAD)
        };
        let mut exit = None;
        let (event, ur) = match reply {
            Ok(v) => v,
            Err((stage, code, status)) => {
                writeln!(out,"{{\"v\":1,\"seq\":{seq},\"event\":\"error\",\"stage\":\"{stage}\",\"code\":\"{code}\"}}").map_err(|_|())?;
                out.flush().map_err(|_| ())?;
                return Ok(status);
            }
        };
        if matches!(peer.state, State::Done) {
            exit = Some(0)
        }
        write!(out, "{{\"v\":1,\"seq\":{seq},\"event\":\"{event}\"").map_err(|_| ())?;
        if let Some(frame) = ur {
            if frame.len() > 4096 {
                return Ok(30);
            }
            write!(out, ",\"ur\":").map_err(|_| ())?;
            serde_json::to_writer(&mut out, &*frame).map_err(|_| ())?
        }
        writeln!(out, "}}")
            .and_then(|_| out.flush())
            .map_err(|_| ())?;
        if let Some(code) = exit {
            return Ok(code);
        }
    }
    Ok(20)
}
fn main() -> std::process::ExitCode {
    std::panic::set_hook(Box::new(|_| {}));
    std::panic::catch_unwind(run)
        .ok()
        .and_then(Result::ok)
        .unwrap_or(30)
        .into()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reject_another_valid_public_request() {
        let bytes = include_bytes!(
            "../../../../fixtures/hash-domains-v1/adapter-contracts/pq-inputs/move_in.request.cbor"
        );
        let req = PqTransparentRequest::decode(bytes).unwrap();
        let mut e = Encoder::for_pq_transparent_request(&req, 300).unwrap();
        let mut p = fresh();
        p.case = "pq-small".into();
        for n in 1..=e.fragment_count() {
            let result = p.feed(n as u32, &e.next_fragment().unwrap());
            if n == e.fragment_count() {
                assert_eq!(result, Err(DENY))
            } else {
                assert_eq!(result, Ok("progress"))
            }
        }
    }
    #[test]
    fn review_public_requests() {
        for id in ["pay-one", "pq-small"] {
            let mut p = fresh();
            p.case = id.into();
            let mut e = if id == "pay-one" {
                Encoder::for_signing_round_request(&SigningRoundRequest::decode(PAY).unwrap(), 300)
            } else {
                Encoder::for_pq_transparent_request(&PqTransparentRequest::decode(PQ).unwrap(), 300)
            }
            .unwrap();
            for n in 1..=e.fragment_count() {
                let result = p.feed(n as u32, &e.next_fragment().unwrap());
                assert_eq!(
                    result,
                    Ok(if n == e.fragment_count() {
                        "reviewed"
                    } else {
                        "progress"
                    }),
                    "{id}"
                );
            }
        }
    }
}
