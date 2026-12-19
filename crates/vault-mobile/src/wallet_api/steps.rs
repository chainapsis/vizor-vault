//! Credential worker steps over the existing direct wallet ABI.
//!
//! The credential owner decides every order and deadline; this module only
//! frames the eight bounded wallet fields, calls the internal wallet command
//! body off the Viewing lock, and returns the decoded reply without copying it
//! into a string or log. Secrets stay in zeroizing locals only for one command.

use super::{MultiWalletError, execute, outcome};
use zeroize::Zeroizing;

pub(crate) const STEP_OK: u32 = super::OK;
pub(crate) const STEP_MISMATCH: u32 = super::MISMATCH;
pub(crate) const STEP_DUPLICATE: u32 = super::DUPLICATE;
pub(crate) const STEP_DELAYED: u32 = super::DELAYED;
pub(crate) const STEP_STORAGE: u32 = super::STORAGE;
pub(crate) const STEP_STALE: u32 = super::STALE;
pub(crate) const STEP_PENDING: u32 = super::PENDING;
pub(crate) const STEP_INVALID: u32 = super::INVALID;

/// One decoded wallet reply. Every byte field is owned and zeroized on drop;
/// only non-secret status/delay values are ever exposed outside this module.
#[derive(Default)]
pub(crate) struct StepReply {
    pub(crate) code: u32,
    pub(crate) wait: u64,
    pub(crate) token: Zeroizing<Vec<u8>>,
    pub(crate) counter: Zeroizing<Vec<u8>>,
    pub(crate) document: Zeroizing<Vec<u8>>,
    pub(crate) extra: Zeroizing<Vec<u8>>,
}

impl StepReply {
    fn refused(error: MultiWalletError) -> Self {
        let (code, wait) = outcome(&error);
        Self {
            code,
            wait,
            ..Self::default()
        }
    }

    pub(crate) fn token_is_empty(&self) -> bool {
        self.token.iter().all(|byte| *byte == 0)
    }
}

fn parse_reply(bytes: &[u8]) -> Option<StepReply> {
    if bytes.len() < 56 || bytes.len() > 4096 {
        return None;
    }
    let code = u32::from_be_bytes(bytes[..4].try_into().ok()?);
    let wait = u64::from_be_bytes(bytes[4..12].try_into().ok()?);
    let token = Zeroizing::new(bytes[12..44].to_vec());
    let mut cursor = 44;
    let mut field = || -> Option<Zeroizing<Vec<u8>>> {
        let length = u32::from_be_bytes(bytes.get(cursor..cursor + 4)?.try_into().ok()?) as usize;
        cursor += 4;
        let value = bytes.get(cursor..cursor.checked_add(length)?)?.to_vec();
        cursor += length;
        Some(Zeroizing::new(value))
    };
    let counter = field()?;
    let document = field()?;
    let extra = field()?;
    if cursor != bytes.len() {
        return None;
    }
    Some(StepReply {
        code,
        wait,
        token,
        counter,
        document,
        extra,
    })
}

fn call(command: u32, fields: [&[u8]; 8]) -> StepReply {
    match execute(command, fields) {
        Ok(bytes) => {
            let bytes = Zeroizing::new(bytes);
            parse_reply(&bytes)
                .unwrap_or_else(|| StepReply::refused(MultiWalletError::InvalidDocument))
        }
        Err(error) => StepReply::refused(error),
    }
}

/// Native sleep-inclusive monotonic time mapped to the attempt-budget clock.
/// The boot identity is process-stable; tests and devices supply the real
/// time through `now_ms` at the credential boundary.
pub(crate) fn clock_bytes(now_ms: u64) -> [u8; 24] {
    let mut bytes = [0u8; 24];
    bytes[..16].fill(1);
    bytes[16..].copy_from_slice(&now_ms.to_be_bytes());
    bytes
}

pub(crate) fn reserve(
    root: &[u8],
    intent: &[u8],
    session: &[u8],
    kind: &[u8],
    now_ms: u64,
) -> StepReply {
    let clock = clock_bytes(now_ms);
    call(2, [root, &[], &[], &[], intent, &clock, session, kind])
}

/// Runs command 3 on the worker. `intent` is carried in field 4 only for a
/// reauthorization intent; the reservation already bound it in command 2.
pub(crate) fn probe(
    root: &[u8],
    credential: &[u8],
    intent: &[u8],
    reserved: &[u8],
    now_ms: u64,
) -> StepReply {
    let clock = clock_bytes(now_ms);
    call(
        3,
        [root, &[], &[], credential, intent, &clock, reserved, &[]],
    )
}

pub(crate) fn commit(token: &[u8]) -> StepReply {
    call(33, [&[], &[], &[], &[], &[], &[], token, &[]])
}

pub(crate) fn acknowledge(token: &[u8]) -> StepReply {
    call(4, [&[], &[], &[], &[], &[], &[], token, &[]])
}

pub(crate) fn cancel(token: &[u8]) -> StepReply {
    call(10, [&[], &[], &[], &[], &[], &[], token, &[]])
}

/// Command 16: the durable document's capacity hint (one byte 0 or 1).
pub(crate) fn capacity() -> StepReply {
    call(16, [&[]; 8])
}

/// Command 17: transfer the exact open selection into one-use setup permission.
/// `PENDING` means the switch's old claims are still draining.
pub(crate) fn begin_addition() -> StepReply {
    call(17, [&[]; 8])
}

/// Command 6: generic lock, returning `PENDING` while a drain is owed.
pub(crate) fn lock() -> StepReply {
    call(6, [&[]; 8])
}
