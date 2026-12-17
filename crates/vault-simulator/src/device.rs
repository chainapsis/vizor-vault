use crate::{
    display::{Player, Render},
    wallet::{Buffer, Result, Wallet, Work, check},
};
use serde::Deserialize;
use serde_json::{Value, json};
use vault_mobile::*;
use vault_protocol::{Message, NetworkId, signing_limits::REVIEW_JSON_BYTES};

#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Account {
    Base,
    PassA,
    PassANfd,
    PassB,
}
#[derive(Deserialize, Default)]
#[serde(rename_all = "lowercase")]
pub enum Network {
    #[default]
    Testnet,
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
    Feed {
        ur: String,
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

struct Round {
    work: Work,
    review: VaultNativeToken,
    terminal: VaultNativeToken,
}
impl Round {
    fn show(&self) -> Result<Value> {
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
        if !matches!(header.purpose, "payment" | "pq_transparent") {
            return Err(VaultNativeStatus::UnsupportedRequest);
        }
        Ok(
            json!({"event":"reviewed","purpose":header.purpose,"binding":hex::encode(shown.review_binding),"review_json":raw}),
        )
    }
    fn sign(&self, wallet: &mut Wallet, binding: &str, stage: &mut &'static str) -> Result<Player> {
        let mut observed = [0; 32];
        hex::decode_to_slice(binding, &mut observed)
            .map_err(|_| VaultNativeStatus::InvalidInput)?;
        self.work.phase(VAULT_WORK_PHASE_PRIVATE)?;
        // SAFETY: The observed binding is a live immutable 32-byte array.
        let approval =
            unsafe { vault_round_approve(self.review.clone(), observed.as_ptr(), observed.len()) };
        check(approval.status)?;
        *stage = "finish";
        let handle = wallet.finish(approval.lease)?;
        self.work.phase(VAULT_WORK_PHASE_SIGNING_DISPLAY)?;
        Player::response(handle)
    }
    fn retire(self) -> Result<()> {
        check(vault_round_terminal_cancel(self.terminal))?;
        self.work.end()
    }
}

enum State {
    Idle,
    Account(Player),
    Scan(Work, VaultNativeToken),
    Review(Round),
    Response(Round, Player),
}
pub struct Device {
    wallet: Wallet,
    pq: bool,
    commitment: String,
    state: State,
}
impl Device {
    pub fn open(account: Account, pq: bool) -> Result<Self> {
        let mut wallet = Wallet::open()?;
        match account {
            Account::Base => {}
            Account::PassA => wallet.hidden("Café")?,
            Account::PassANfd => wallet.hidden("Cafe\u{301}")?,
            Account::PassB => wallet.hidden("Cafe")?,
        }
        let raw = wallet.account()?;
        let Message::AccountExport(export) = Message::decode_for_ur_type("vv-account", raw.bytes())
            .map_err(|_| VaultNativeStatus::Internal)?
        else {
            return Err(VaultNativeStatus::Internal);
        };
        if export.network != NetworkId::Testnet {
            return Err(VaultNativeStatus::NetworkMismatch);
        }
        Ok(Self {
            wallet,
            pq,
            commitment: hex::encode(export.account_commitment.as_bytes()),
            state: State::Idle,
        })
    }
    pub fn ready(&self) -> Value {
        json!({"event":"ready","network":"testnet","account_commitment":self.commitment})
    }
    fn feed(&mut self, mut ur: String, stage: &mut &'static str) -> Result<Value> {
        if !ur.is_ascii() || ur.is_empty() {
            return Err(VaultNativeStatus::InvalidInput);
        }
        if ur.len() > vault_protocol::MAX_UR_FRAGMENT_BYTES {
            return Err(VaultNativeStatus::ResourceLimit);
        }
        ur.make_ascii_lowercase();
        let (work, r) = match std::mem::replace(&mut self.state, State::Idle) {
            State::Idle => {
                let work = Work::start(VAULT_WORK_UNIFIED_SCAN)?;
                let begin = vault_unified_scan_begin();
                check(begin.status)?;
                // SAFETY: The bounded ASCII fragment is borrowed for this call.
                let adopted = unsafe {
                    vault_unified_scan_adopt_round(begin.lease.clone(), ur.as_ptr(), ur.len())
                };
                if !matches!(
                    adopted.status,
                    VaultNativeStatus::Ok | VaultNativeStatus::Pending
                ) {
                    vault_native_cancel_handle(begin.lease);
                }
                (work, adopted)
            }
            State::Scan(work, scan) => {
                // SAFETY: The bounded ASCII fragment is borrowed for this call.
                (work, unsafe {
                    vault_round_scan_frame(scan, ur.as_ptr(), ur.len())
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
        let hidden = vault_round_camera_stopped(r.scan);
        check(hidden.status)?;
        *stage = "review";
        let ack = vault_round_acknowledge_hidden(hidden.hidden);
        check(ack.status)?;
        if ack.outcome != 1 {
            return Err(VaultNativeStatus::Internal);
        }
        let round = Round {
            work,
            review: ack.review,
            terminal: ack.terminal_cancel,
        };
        round.work.phase(VAULT_WORK_PHASE_RETAINED)?;
        let reply = round.show()?;
        self.state = State::Review(round);
        Ok(reply)
    }
    pub fn step(&mut self, cmd: Command, stage: &mut &'static str) -> Result<Value> {
        use Command::*;
        use State::{Account, Idle, Response, Scan};
        match (&mut self.state, cmd) {
            (Idle, AccountQr { density }) => {
                let player = Player::account(self.wallet.display(self.pq)?, density)?;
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
            (Idle | Scan(..), Feed { ur }) => self.feed(ur, stage),
            (State::Review(round), Review {}) => round.show(),
            (State::Review(_), Approve { binding }) => {
                let State::Review(round) = std::mem::replace(&mut self.state, Idle) else {
                    unreachable!()
                };
                let player = match round.sign(&mut self.wallet, &binding, stage) {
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
                self.retire()?;
                Ok(json!({"event":"rejected"}))
            }
            (Account(_) | Response(..), Done {}) => {
                self.retire()?;
                Ok(self.ready())
            }
            (_, Cancel {}) => {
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
            State::Scan(work, scan) => {
                check(vault_round_cancel_intake(scan))?;
                work.end()
            }
            State::Account(_) | State::Idle => Ok(()),
        }
    }
}
