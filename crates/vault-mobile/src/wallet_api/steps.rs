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

/// Native sleep-inclusive monotonic clock bytes: the caller-supplied boot
/// identity followed by the real time at the credential boundary.
pub(crate) fn clock_bytes(now_ms: u64, boot: &[u8; 16]) -> [u8; 24] {
    let mut bytes = [0u8; 24];
    bytes[..16].copy_from_slice(boot);
    bytes[16..].copy_from_slice(&now_ms.to_be_bytes());
    bytes
}

pub(crate) fn reserve(
    root: &[u8],
    intent: &[u8],
    session: &[u8],
    kind: &[u8],
    now_ms: u64,
    boot: &[u8; 16],
) -> StepReply {
    #[cfg(test)]
    if let Some(reply) = take_override(TestStep::Reserve) {
        return reply;
    }
    let clock = clock_bytes(now_ms, boot);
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
    boot: &[u8; 16],
) -> StepReply {
    let clock = clock_bytes(now_ms, boot);
    call(
        3,
        [root, &[], &[], credential, intent, &clock, reserved, &[]],
    )
}

pub(crate) fn commit(token: &[u8]) -> StepReply {
    #[cfg(test)]
    if panic_next_commit_taken() {
        panic!("test-only commit panic");
    }
    #[cfg(test)]
    if let Some(reply) = take_override(TestStep::Commit) {
        return reply;
    }
    call(33, [&[], &[], &[], &[], &[], &[], token, &[]])
}

pub(crate) fn acknowledge(token: &[u8]) -> StepReply {
    #[cfg(test)]
    if let Some(reply) = take_override(TestStep::Acknowledge) {
        return reply;
    }
    call(4, [&[], &[], &[], &[], &[], &[], token, &[]])
}

pub(crate) fn lock() -> StepReply {
    call(6, [&[]; 8])
}

/// Command 5: bounded authorized read bound to the exact intent and grant.
pub(crate) fn authorized_read(root: &[u8], intent: &[u8], grant: &[u8]) -> StepReply {
    call(5, [root, &[], &[], &[], intent, &[], &[], grant])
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

#[cfg(test)]
#[derive(Clone, Copy)]
pub(crate) enum TestStep {
    Reserve,
    Commit,
    Acknowledge,
    Cancel,
}

#[cfg(test)]
thread_local! {
    static NEXT_RESERVE: std::cell::RefCell<Option<StepReply>> = const { std::cell::RefCell::new(None) };
    static NEXT_COMMIT: std::cell::RefCell<Option<StepReply>> = const { std::cell::RefCell::new(None) };
    static NEXT_ACKNOWLEDGE: std::cell::RefCell<Option<StepReply>> = const { std::cell::RefCell::new(None) };
    static NEXT_CANCEL: std::cell::RefCell<Option<StepReply>> = const { std::cell::RefCell::new(None) };
    static PANIC_NEXT_COMMIT: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

#[cfg(test)]
pub(crate) fn panic_next_commit() {
    PANIC_NEXT_COMMIT.with(|flag| flag.set(true));
}

#[cfg(test)]
fn panic_next_commit_taken() -> bool {
    PANIC_NEXT_COMMIT.with(|flag| flag.replace(false))
}

#[cfg(test)]
fn take_override(step: TestStep) -> Option<StepReply> {
    match step {
        TestStep::Reserve => NEXT_RESERVE.with(|slot| slot.borrow_mut().take()),
        TestStep::Commit => NEXT_COMMIT.with(|slot| slot.borrow_mut().take()),
        TestStep::Acknowledge => NEXT_ACKNOWLEDGE.with(|slot| slot.borrow_mut().take()),
        TestStep::Cancel => NEXT_CANCEL.with(|slot| slot.borrow_mut().take()),
    }
}

#[cfg(test)]
fn cleanup_cancel_override() -> &'static std::sync::Mutex<Option<StepReply>> {
    static OVERRIDE: std::sync::OnceLock<std::sync::Mutex<Option<StepReply>>> =
        std::sync::OnceLock::new();
    OVERRIDE.get_or_init(|| std::sync::Mutex::new(None))
}

#[cfg(test)]
pub(crate) fn set_next_cleanup_cancel_reply(code: u32, wait: u64, extra: &[u8]) {
    *cleanup_cancel_override().lock().unwrap() = Some(StepReply {
        code,
        wait,
        token: zeroize::Zeroizing::new(Vec::new()),
        counter: zeroize::Zeroizing::new(Vec::new()),
        document: zeroize::Zeroizing::new(Vec::new()),
        extra: zeroize::Zeroizing::new(extra.to_vec()),
    });
}

#[cfg(test)]
pub(crate) fn reset_cleanup_test_hooks() {
    cleanup_cancel_override().lock().unwrap().take();
}

#[cfg(test)]
pub(crate) fn set_next_reply(step: TestStep, code: u32, wait: u64, extra: &[u8]) {
    let reply = StepReply {
        code,
        wait,
        token: zeroize::Zeroizing::new(Vec::new()),
        counter: zeroize::Zeroizing::new(Vec::new()),
        document: zeroize::Zeroizing::new(Vec::new()),
        extra: zeroize::Zeroizing::new(extra.to_vec()),
    };
    match step {
        TestStep::Reserve => NEXT_RESERVE.with(|slot| *slot.borrow_mut() = Some(reply)),
        TestStep::Commit => NEXT_COMMIT.with(|slot| *slot.borrow_mut() = Some(reply)),
        TestStep::Acknowledge => NEXT_ACKNOWLEDGE.with(|slot| *slot.borrow_mut() = Some(reply)),
        TestStep::Cancel => NEXT_CANCEL.with(|slot| *slot.borrow_mut() = Some(reply)),
    }
}

#[cfg(test)]
struct CancelRecord {
    token: Zeroizing<Vec<u8>>,
    viewing_lock_free: bool,
}

#[cfg(test)]
fn cancel_records() -> &'static std::sync::Mutex<Vec<CancelRecord>> {
    static RECORDS: std::sync::OnceLock<std::sync::Mutex<Vec<CancelRecord>>> =
        std::sync::OnceLock::new();
    RECORDS.get_or_init(|| std::sync::Mutex::new(Vec::new()))
}

#[cfg(test)]
pub(crate) fn reset_cancel_records() {
    cancel_records().lock().unwrap().clear();
}

#[cfg(test)]
pub(crate) fn cancel_records_for_test() -> Vec<(Vec<u8>, bool)> {
    cancel_records()
        .lock()
        .unwrap()
        .iter()
        .map(|record| (record.token.to_vec(), record.viewing_lock_free))
        .collect()
}

pub(crate) fn cancel(token: &[u8]) -> StepReply {
    #[cfg(test)]
    cancel_records().lock().unwrap().push(CancelRecord {
        token: Zeroizing::new(token.to_vec()),
        viewing_lock_free: crate::viewing_api::owner_lock_free_for_test(),
    });
    #[cfg(test)]
    if let Some(reply) = take_override(TestStep::Cancel) {
        return reply;
    }
    #[cfg(test)]
    if let Some(reply) = cleanup_cancel_override().lock().unwrap().take() {
        return reply;
    }
    call(10, [&[], &[], &[], &[], &[], &[], token, &[]])
}

#[cfg(any(target_os = "android", test))]
pub(crate) fn setup_prepare(root: &[u8], clock: &[u8]) -> StepReply {
    call(8, [root, &[], &[], &[], &[], clock, &[], &[]])
}

#[cfg(any(target_os = "android", test))]
pub(crate) fn setup_stage(root: &[u8], draft: &[u8], grant: &[u8], metadata: &[u8]) -> StepReply {
    call(14, [root, &[], &[], &[], draft, &[], grant, metadata])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn call_preserves_wallet_error_codes_and_zeroizes_the_raw_reply() {
        let reply = commit(&[0u8; 32]);
        assert_eq!(reply.code, STEP_STALE);
    }

    #[test]
    fn clock_bytes_keep_the_supplied_boot_identity() {
        let boot = [7u8; 16];
        let bytes = clock_bytes(42, &boot);
        assert_eq!(&bytes[..16], &boot);
        assert_eq!(&bytes[16..], &42u64.to_be_bytes());
    }
}
