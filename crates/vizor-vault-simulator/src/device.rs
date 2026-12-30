use crate::{
    display::{Player, Render},
    wallet::{Buffer, Result, Wallet, Work, check},
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::time::{Duration, Instant};
use vizor_vault_mobile::*;
use vizor_vault_protocol::{Message, NetworkId, signing_limits::REVIEW_JSON_BYTES};

#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Account {
    Base,
    PassA,
    PassANfd,
    PassB,
}
#[derive(Clone, Copy, Deserialize, Default, serde::Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Network {
    Mainnet,
    #[default]
    Testnet,
}

impl Network {
    fn id(self) -> NetworkId {
        match self {
            Self::Mainnet => NetworkId::Mainnet,
            Self::Testnet => NetworkId::Testnet,
        }
    }
}

#[derive(Deserialize)]
pub struct Request {
    pub v: u8,
    pub seq: u32,
    #[serde(flatten)]
    pub command: Command,
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    Open {
        account: Account,
        pq_keys: bool,
        #[serde(default)]
        network: Network,
    },
    SwitchNetwork {
        network: Network,
    },
    AccountQr {
        density: usize,
    },
    Next {
        render: Render,
        #[serde(default, deserialize_with = "present")]
        slot: Option<usize>,
        #[serde(default, deserialize_with = "present")]
        density: Option<usize>,
    },
    VerifyAddress {
        payload: String,
    },
    Feed {
        frame: zeroize::Zeroizing<Vec<u8>>,
    },
    Review {},
    Approve {
        binding: String,
    },
    Reject {},
    Redisplay {},
    Done {},
    Cancel {},
    Close {},
}
fn present<'de, D: serde::Deserializer<'de>>(d: D) -> std::result::Result<Option<usize>, D::Error> {
    usize::deserialize(d).map(Some)
}

// Match the native scan session's released statuses. Leave time for the
// reply inside the peer's five-second control-command deadline.
/// Milliseconds since this process first asked. The host does not sleep mid-approval.
pub fn now_ms() -> u64 {
    static START: std::sync::OnceLock<Instant> = std::sync::OnceLock::new();
    u64::try_from(START.get_or_init(Instant::now).elapsed().as_millis()).unwrap_or(u64::MAX)
}

fn release_until(deadline: Instant, mut cancel: impl FnMut() -> VaultNativeStatus) -> Result<()> {
    use VaultNativeStatus::{Expired, InvalidHandle, Pending};
    loop {
        match cancel() {
            VaultNativeStatus::Ok | InvalidHandle | Expired => return Ok(()),
            Pending => {
                let left = deadline.saturating_duration_since(Instant::now());
                if left.is_zero() {
                    return Err(Pending);
                }
                std::thread::sleep(left.min(Duration::from_millis(10)));
            }
            status => return Err(status),
        }
    }
}

fn camera_fragment(frame: &[u8]) -> Result<()> {
    if frame.len() > vizor_vault_protocol::MAX_QR_FRAME_BYTES {
        return Err(VaultNativeStatus::ResourceLimit);
    }
    if !vizor_vault_protocol::is_protocol_frame(frame) {
        return Err(VaultNativeStatus::InvalidInput);
    }
    Ok(())
}

const CAMERA_START: u32 = 57;
const CAMERA_OPENED: u32 = 58;
const CAMERA_STREAMING: u32 = 59;
const CAMERA_FENCED: u32 = 60;
const CAMERA_REBOUND: u32 = 61;
const CAMERA_RELEASED: u32 = 62;
const CAMERA_CAPTURE_CLOSED: u32 = 64;
const CAMERA_HIDDEN: u32 = 65;
const CAMERA_EFFECTS_DONE: u32 = 67;

fn camera_ack(camera: u64, facts: u32) -> Result<()> {
    let snap = vault_camera_snapshot(camera);
    let arg = (u64::from(snap.revision) << 32) | camera;
    check(vault_lifecycle_event(CAMERA_EFFECTS_DONE, now_ms(), facts, arg).status)
}

fn start_camera(ticket: u64, facts: u32) -> Result<u64> {
    let reserved = vault_camera_reserve(ticket, 7, now_ms(), facts);
    check(reserved.status)?;
    if reserved.reply != 0 || reserved.ticket == 0 {
        return Err(VaultNativeStatus::Unavailable);
    }
    let camera = reserved.ticket;
    check(vault_lifecycle_event(CAMERA_START, now_ms(), facts, camera).status)?;
    camera_ack(camera, facts)?;
    check(vault_lifecycle_event(CAMERA_OPENED, now_ms(), facts, camera).status)?;
    check(vault_lifecycle_event(CAMERA_STREAMING, now_ms(), facts, camera).status)?;
    camera_ack(camera, facts)?;
    Ok(camera)
}

fn stop_camera(facts: u32) -> Result<()> {
    let camera = vault_camera_snapshot(0).ticket;
    if camera == 0 {
        return Ok(());
    }
    check(vault_lifecycle_event(CAMERA_CAPTURE_CLOSED, now_ms(), facts, camera).status)?;
    check(vault_lifecycle_event(CAMERA_HIDDEN, now_ms(), facts, camera).status)?;
    check(vault_lifecycle_event(CAMERA_RELEASED, now_ms(), facts, camera).status)?;
    Ok(())
}

fn scan_first(bytes: &[u8], facts: u32, kind: u32) -> Result<(Work, u64)> {
    let work = Work::start(VAULT_WORK_UNIFIED_SCAN)?;
    let ticket = work.ticket();
    check(vault_lifecycle_event(LIFECYCLE_UNIFIED_SCAN_START, now_ms(), facts, ticket).status)?;
    let camera = start_camera(ticket, facts)?;
    // SAFETY: The owned fragment remains live for this synchronous borrow.
    check(unsafe { vault_flow_fragment(ticket, bytes.as_ptr(), bytes.len()) }.status)?;
    let snapshot = vault_flow_snapshot(ticket);
    // The lifecycle call can succeed while intake refuses the candidate.
    if snapshot.refusal != 0 {
        use VaultNativeStatus::*;
        return Err([
            UnsupportedVersion,
            UnsupportedRequest,
            ResourceLimit,
            InvalidInput,
            Pending,
            Unavailable,
            Expired,
            ViewingStale,
            ViewingUnavailable,
            NetworkMismatch,
            MainnetBlockedPendingAudit,
            HybridNotSupported,
        ]
        .into_iter()
        .find(|status| *status as u32 == snapshot.refusal)
        .unwrap_or(Internal));
    }
    if snapshot.phase != UNIFIED_PHASE_STOPPING || snapshot.kind != kind {
        return Err(VaultNativeStatus::InvalidInput);
    }
    Ok((work, camera))
}

fn verify_address(payload: String, network: Network) -> Result<Value> {
    // Address flow events and phases in vault_mobile.h.
    const ADDRESS_VERIFY: u32 = 34;
    const SCAN_CANCEL: u32 = 35;
    const WORK_DONE: u32 = 38;
    const HIDDEN: u32 = 39;
    const EFFECTS_DONE: u32 = 40;
    const PRESENTING: u32 = 5;
    const CLOSED: u32 = 8;
    let payload = zeroize::Zeroizing::new(payload);
    // SAFETY: The candidate is borrowed only during classification.
    let candidate = unsafe { vault_address_classify_candidate(payload.as_ptr(), payload.len()) };
    check(candidate.status)?;
    match candidate.category {
        1 => (),
        2 => return Err(VaultNativeStatus::ResourceLimit),
        _ => return Err(VaultNativeStatus::InvalidInput),
    }
    let facts = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND | VAULT_FACT_ADDRESS_ONLY;
    let (work, _) = scan_first(payload.as_bytes(), facts, UNIFIED_KIND_ADDRESS)?;
    let ticket = work.ticket();
    let event = |id| check(vault_lifecycle_event(id, now_ms(), facts, ticket).status);
    stop_camera(facts)?;
    event(LIFECYCLE_UNIFIED_CAMERA_CLOSED)?;
    check(vault_unified_scan_adopt_address(ticket))?;
    event(LIFECYCLE_UNIFIED_SELECTED)?;
    event(LIFECYCLE_UNIFIED_SELECTION_SEEN)?;
    event(ADDRESS_VERIFY)?;
    let result = vault_address_verify(ticket);
    let reported = event(WORK_DONE);
    check(result.status)?;
    reported?;
    if vault_flow_snapshot(ticket).phase != PRESENTING
        || result.original_address.get(..result.address_len as usize) != Some(payload.as_bytes())
        || result.active_network != network.id() as u32
    {
        return Err(VaultNativeStatus::BindingMismatch);
    }
    event(SCAN_CANCEL)?;
    event(EFFECTS_DONE)?;
    event(HIDDEN)?;
    if vault_flow_snapshot(ticket).phase != CLOSED {
        return Err(VaultNativeStatus::Internal);
    }
    work.end()?;
    Ok(
        json!({"event":"address_verified","address":payload.as_str(),"verdict":result.verdict,
        "active_network":result.active_network,"detected_network":result.detected_network,
        "address_kind":result.address_kind,"receiver_mask":result.receiver_mask,
        "orchard_state":result.orchard_state,"sapling_state":result.sapling_state,
        "transparent_state":result.transparent_state,"unsupported_mask":result.unsupported_mask,
        "search_limit":result.search_limit}),
    )
}

fn supported(supported: bool, stage: &mut &'static str) -> Result<()> {
    if !supported {
        *stage = "sim";
        return Err(VaultNativeStatus::UnsupportedRequest);
    }
    Ok(())
}

struct Round {
    work: Work,
    review: VaultNativeToken,
    terminal: VaultNativeToken,
}
impl Round {
    fn show(&self, stage: &mut &'static str) -> Result<Value> {
        let shown = vault_custody_round_review(self.review.clone());
        // SAFETY: Move the unmodified mobile allocation into its sole owner.
        let data = unsafe { Buffer::take(shown.status, shown.review_json) }?;
        if data.bytes().len() > REVIEW_JSON_BYTES {
            return Err(VaultNativeStatus::ResponseLimit);
        }
        let raw = std::str::from_utf8(data.bytes()).map_err(|_| VaultNativeStatus::Internal)?;
        // Borrow only the envelope discriminator. The review string is the
        // original UTF-8 from mobile, including all whitespace and escaping.
        #[derive(Deserialize)]
        struct Header<'a> {
            purpose: &'a str,
        }
        let header: Header = serde_json::from_str(raw).map_err(|_| VaultNativeStatus::Internal)?;
        supported(
            matches!(
                header.purpose,
                "payment" | "voting_delegation" | "key_switch" | "pq_shielded"
            ),
            stage,
        )?;
        Ok(
            json!({"event":"reviewed","purpose":header.purpose,"binding":hex::encode(shown.review_binding),"review_json":raw}),
        )
    }
    fn sign(
        &self,
        wallet: &mut Wallet,
        binding: &str,
        pin: crate::wallet::ReadPin<'_>,
        stage: &mut &'static str,
    ) -> Result<Player> {
        *stage = "sim";
        let mut observed = [0; 32];
        hex::decode_to_slice(binding, &mut observed)
            .map_err(|_| VaultNativeStatus::InvalidInput)?;
        *stage = "approve";
        self.work.phase(VAULT_WORK_PHASE_PRIVATE)?;
        // SAFETY: The observed binding is a live immutable 32-byte array.
        let approval = unsafe {
            vault_round_approve(
                self.review.clone(),
                observed.as_ptr(),
                observed.len(),
                now_ms(),
            )
        };
        check(approval.status)?;
        *stage = "finish";
        let handle = wallet.finish(approval.lease, pin)?;
        self.work.phase(VAULT_WORK_PHASE_SIGNING_DISPLAY)?;
        Player::response(handle)
    }
    fn retire(self) -> Result<()> {
        release_until(Instant::now() + Duration::from_secs(4), || {
            vault_round_terminal_cancel(self.terminal.clone())
        })?;
        self.work.end()
    }
}

enum State {
    Idle,
    Account(Player),
    Scan(Work, VaultNativeToken),
    Scanned(Work, VaultNativeToken),
    Review(Round),
    Response(Round, Player),
}
pub struct Device {
    wallet: Wallet,
    pq: bool,
    network: Network,
    commitment: String,
    state: State,
}
impl Device {
    pub fn open(
        account: Account,
        pq: bool,
        network: Network,
        pin: crate::wallet::ReadPin<'_>,
    ) -> Result<Self> {
        let mut wallet = Wallet::open(network.id(), pin)?;
        match account {
            Account::Base => {}
            Account::PassA => wallet.hidden("Café")?,
            Account::PassANfd => wallet.hidden("Cafe\u{301}")?,
            Account::PassB => wallet.hidden("Cafe")?,
        }
        let commitment = Self::commitment(&mut wallet, network, pin)?;
        Ok(Self {
            wallet,
            pq,
            network,
            commitment,
            state: State::Idle,
        })
    }
    fn commitment(
        wallet: &mut Wallet,
        network: Network,
        pin: crate::wallet::ReadPin<'_>,
    ) -> Result<String> {
        let raw = wallet.account(pin)?;
        let Message::AccountExport(export) =
            Message::decode_for_kind(vizor_vault_protocol::MessageKind::Account, raw.bytes())
                .map_err(|_| VaultNativeStatus::Internal)?
        else {
            return Err(VaultNativeStatus::Internal);
        };
        if export.network != network.id() || vault_signer_network() != network.id() as u32 {
            return Err(VaultNativeStatus::NetworkMismatch);
        }
        Ok(hex::encode(export.account_commitment.as_bytes()))
    }
    pub fn desktop_ready(&self) -> Result<Value> {
        let mut reply = self.ready();
        reply["identity"] = self.wallet.display_identity()?;
        Ok(reply)
    }

    pub fn desktop_profile(&self, edit: &[u8]) -> Result<Value> {
        if !matches!(self.state, State::Idle) || !matches!(self.network, Network::Testnet) {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        self.wallet.update_profile(edit)?;
        self.desktop_ready()
    }

    // Pass the original mobile display to AccountDisplay.fromNative, including
    // the native network, PQ policy, density schedule and packed matrices.
    pub fn desktop_display(
        &mut self,
        account: Option<bool>,
        pin: crate::wallet::ReadPin<'_>,
    ) -> Result<Buffer> {
        if !matches!(self.state, State::Idle) || !matches!(self.network, Network::Testnet) {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        match account {
            Some(pq) => self.wallet.display(pq, pin),
            None => self.wallet.receive(),
        }
    }

    // Keep the v2 stdio and HTTP schemas unchanged. Only the private GUI
    // packet needs the measured byte count for the shared display decoder.
    pub fn desktop_response_bytes(&self) -> Result<usize> {
        match &self.state {
            State::Response(_, player) => Ok(player.canonical_bytes()),
            _ => Err(VaultNativeStatus::InvalidHandle),
        }
    }

    pub fn ready(&self) -> Value {
        json!({"event":"ready","network":self.network,"account_commitment":self.commitment})
    }
    pub fn camera_frame(&mut self, frame: zeroize::Zeroizing<Vec<u8>>) -> Result<Value> {
        camera_fragment(&frame)?;
        let (work, r) = match std::mem::replace(&mut self.state, State::Idle) {
            State::Idle => {
                let facts = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
                let (work, camera) = scan_first(&frame, facts, UNIFIED_KIND_REQUEST)?;
                let ticket = work.ticket();
                check(vault_lifecycle_event(CAMERA_FENCED, now_ms(), facts, camera).status)?;
                let quiet =
                    vault_lifecycle_event(LIFECYCLE_UNIFIED_CAMERA_QUIET, now_ms(), facts, ticket);
                check(quiet.status)?;
                let adopted = vault_unified_scan_adopt_round(ticket);
                if adopted.status != VaultNativeStatus::Pending {
                    check(adopted.status)?;
                }
                let selected =
                    vault_lifecycle_event(LIFECYCLE_UNIFIED_SELECTED, now_ms(), facts, ticket);
                check(selected.status)?;
                let snap = vault_camera_snapshot(camera);
                if snap.actions != 0 {
                    check(vault_lifecycle_event(CAMERA_REBOUND, now_ms(), facts, camera).status)?;
                }
                let seen = vault_lifecycle_event(
                    LIFECYCLE_UNIFIED_SELECTION_SEEN,
                    now_ms(),
                    facts,
                    ticket,
                );
                check(seen.status)?;
                (work, adopted)
            }
            State::Scan(work, scan) => {
                // SAFETY: The bounded frame is borrowed for this call.
                (work, unsafe {
                    vault_round_scan_frame(scan, frame.as_ptr(), frame.len())
                })
            }
            _ => return Err(VaultNativeStatus::InvalidHandle),
        };
        if r.status != VaultNativeStatus::Pending {
            check(r.status)?
        }
        let status = vault_round_scan_status(r.scan.clone());
        check(status.status)?;
        if r.status == VaultNativeStatus::Pending {
            self.state = State::Scan(work, r.scan);
            return Ok(
                json!({"event":"progress","unique":status.unique_fragments,"expected":status.expected_fragments}),
            );
        }
        self.state = State::Scanned(work, r.scan);
        Ok(
            json!({"event":"scan_ready","unique":status.unique_fragments,"expected":status.expected_fragments}),
        )
    }

    pub fn camera_hidden(&mut self, stage: &mut &'static str) -> Result<Value> {
        *stage = "review";
        let State::Scanned(work, scan) = std::mem::replace(&mut self.state, State::Idle) else {
            return Err(VaultNativeStatus::InvalidHandle);
        };
        let facts = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
        stop_camera(facts)?;
        let ack = vault_round_acknowledge_hidden(scan);
        check(ack.status)?;
        // Replay and reviewed replacement are valid mobile outcomes outside this shell.
        supported(ack.outcome == 1, stage)?;
        let round = Round {
            work,
            review: ack.review,
            terminal: ack.terminal_cancel,
        };
        round.work.phase(VAULT_WORK_PHASE_RETAINED)?;
        let reply = round.show(stage)?;
        self.state = State::Review(round);
        Ok(reply)
    }
    pub fn step(
        &mut self,
        cmd: Command,
        pin: crate::wallet::ReadPin<'_>,
        stage: &mut &'static str,
    ) -> Result<Value> {
        use Command::*;
        use State::{Account, Idle, Response, Scan};
        match (&mut self.state, cmd) {
            (Idle, VerifyAddress { payload }) => verify_address(payload, self.network),
            (Idle, SwitchNetwork { network }) => {
                self.wallet.switch_network(network.id(), pin)?;
                self.commitment = Self::commitment(&mut self.wallet, network, pin)?;
                self.network = network;
                Ok(self.ready())
            }
            (Idle, AccountQr { density }) => {
                let player = Player::account(self.wallet.display(self.pq, pin)?, density)?;
                let reply = player.ready();
                self.state = Account(player);
                Ok(reply)
            }
            (
                Account(p) | Response(_, p),
                Next {
                    render,
                    slot,
                    density,
                },
            ) => p.next(slot, density, render),
            (Idle | Scan(..), Feed { frame }) => {
                let reply = self.camera_frame(frame)?;
                // The CLI has no live capture or preview to drain.
                if matches!(self.state, State::Scanned(..)) {
                    self.camera_hidden(stage)
                } else {
                    Ok(reply)
                }
            }
            (State::Review(round), Review {}) => round.show(stage),
            (State::Review(_), Approve { binding }) => {
                let State::Review(round) = std::mem::replace(&mut self.state, Idle) else {
                    unreachable!()
                };
                let player = match round.sign(&mut self.wallet, &binding, pin, stage) {
                    Ok(player) => player,
                    Err(status) => {
                        // Preserve the original refusal even if mobile already retired the lease.
                        let _ = round.retire();
                        return Err(status);
                    }
                };
                let reply = player.ready();
                self.state = Response(round, player);
                Ok(reply)
            }
            (Response(_, player), Redisplay {}) => player.redisplay(),
            (State::Review(_), Reject {}) => {
                *stage = "retire";
                self.retire()?;
                Ok(json!({"event":"rejected"}))
            }
            (Account(_) | Response(..), Done {}) => {
                *stage = "retire";
                self.retire()?;
                Ok(self.ready())
            }
            (_, Cancel {}) => {
                *stage = "retire";
                self.retire()?;
                Ok(json!({"event":"cancelled"}))
            }
            (Idle, Close {}) => Ok(json!({"event":"closed"})),
            _ => Err(VaultNativeStatus::InvalidHandle),
        }
    }
    fn retire(&mut self) -> Result<()> {
        match std::mem::replace(&mut self.state, State::Idle) {
            State::Review(round) | State::Response(round, _) => round.retire(),
            State::Scan(work, scan) | State::Scanned(work, scan) => {
                check(vault_round_cancel_intake(scan))?;
                stop_camera(VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND)?;
                work.end()
            }
            State::Account(_) | State::Idle => Ok(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn unsupported_scope_is_not_a_product_refusal() {
        let mut stage = "review";
        let status = supported(false, &mut stage).unwrap_err();
        assert_eq!(stage, "sim");
        assert_eq!(
            crate::failure(stage, status),
            ("error", "unsupported_by_simulator", 20)
        );
        assert_eq!(crate::failure("review", status), ("refused", "policy", 10));
    }

    #[test]
    fn camera_accepts_raw_bytes_only() {
        camera_fragment(&[8, 1, 16, 4, 0, 255]).unwrap();
        assert!(camera_fragment(b"text").is_err());
        assert!(camera_fragment(&[]).is_err());
    }

    #[test]
    fn retirement_retries_only_pending_until_deadline() {
        use VaultNativeStatus::{Expired, InvalidHandle, InvalidLease, Pending};
        for released in [VaultNativeStatus::Ok, InvalidHandle, Expired] {
            let mut statuses = [Pending, released].into_iter();
            release_until(Instant::now() + Duration::from_secs(1), || {
                statuses.next().unwrap()
            })
            .unwrap();
            assert!(statuses.next().is_none());
        }
        assert_eq!(release_until(Instant::now(), || Pending), Err(Pending));
        assert_eq!(
            release_until(Instant::now(), || InvalidLease),
            Err(InvalidLease)
        );
    }
}
