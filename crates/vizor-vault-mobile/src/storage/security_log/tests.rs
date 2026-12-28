use super::*;
use crate::{
    VaultPolicyResult,
    storage::{
        VAULT_POLICY_OP_BOOTSTRAP, VAULT_POLICY_OP_READ, VAULT_POLICY_OP_READ_CACHED,
        VAULT_POLICY_OP_SET, VAULT_POLICY_SETTING_AUTO_LOCK,
        VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION, VAULT_STORAGE_AREA_POLICY,
        VAULT_STORAGE_AREA_SECURITY_LOG, VAULT_STORAGE_AREA_VAULT, VaultStorageProtection,
        files::{FaultStage, arm_fault, arm_fault_after, clear_fault},
        vault_policy_setting_logged, vault_storage_install,
    },
    viewing_api::{
        admission::VAULT_FACT_DEVICE_SAFE,
        lifecycle::{
            LIFECYCLE_ACTIVE, LIFECYCLE_FLAG_ADMITTED, LIFECYCLE_FLAG_DRAIN,
            LIFECYCLE_FLAG_USER_LEAVE_CONSUMED, LIFECYCLE_INACTIVE, vault_lifecycle_event,
        },
    },
    wallet_api::{
        COMMITTED_CHANGED, INVALID, MISMATCH, OK, PENDING, STALE, STORAGE, UNCERTAIN, UNCHANGED,
        VAULT_WALLET_COMMAND_COMMIT, vault_wallet_call,
    },
};
use std::{
    ffi::{c_char, c_void},
    fs, io,
    os::unix::{
        ffi::OsStrExt,
        fs::{PermissionsExt, symlink},
    },
    path::{Path, PathBuf},
};
use zeroize::Zeroizing;

const DAY: u32 = 20_000;
const FIXTURE: &str = "../../fixtures/app/security_log_v1.json";

struct TestDirs {
    root: PathBuf,
    vault: PathBuf,
    log: PathBuf,
    policy: PathBuf,
}

impl TestDirs {
    fn new() -> Self {
        let mut nonce = [0_u8; 16];
        getrandom::fill(&mut nonce).unwrap();
        let root = std::env::temp_dir().join(format!("vault-s7c-test-{}", hex::encode(nonce)));
        fs::create_dir_all(&root).unwrap();
        Self {
            vault: root.join("vault"),
            log: root.join("security-log"),
            policy: root.join("policy"),
            root,
        }
    }

    fn install(&self, area: u32, path: &Path, protection: Option<&VaultStorageProtection>) {
        let bytes = path.as_os_str().as_bytes();
        let ptr = protection.map_or(std::ptr::null(), |value| value as *const _);
        // SAFETY: `bytes` and optional `protection` stay live for this call.
        let status = unsafe { vault_storage_install(area, bytes.as_ptr(), bytes.len(), ptr) };
        assert_eq!(status, VaultNativeStatus::Ok, "install area {area}");
    }

    fn install_all(&self) {
        self.install(VAULT_STORAGE_AREA_VAULT, &self.vault, None);
        self.install(VAULT_STORAGE_AREA_SECURITY_LOG, &self.log, None);
        self.install(VAULT_STORAGE_AREA_POLICY, &self.policy, None);
    }
}

impl Drop for TestDirs {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

struct WalletReply {
    code: u32,
    token: Vec<u8>,
    extra: Zeroizing<Vec<u8>>,
}

fn wallet_call(command: u32, f: [&[u8]; 8]) -> WalletReply {
    let mut input = Zeroizing::new(Vec::new());
    for field in f {
        input.extend_from_slice(&(field.len() as u32).to_be_bytes());
        input.extend_from_slice(field);
    }
    // SAFETY: `input` is immutable and live until `vault_wallet_call` returns.
    let result = unsafe { vault_wallet_call(command, input.as_ptr(), input.len()) };
    assert_eq!(result.status, VaultNativeStatus::Ok);
    // SAFETY: returned allocation is valid until freed once below.
    let bytes = Zeroizing::new(unsafe {
        std::slice::from_raw_parts(result.response.data, result.response.len).to_vec()
    });
    // SAFETY: exact allocation returned by `vault_wallet_call`.
    unsafe { crate::vault_mobile_free(result.response) };
    let code = u32::from_be_bytes(bytes[..4].try_into().unwrap());
    let token = bytes[12..44].to_vec();
    let mut cursor = 44;
    let mut next = || {
        let n = u32::from_be_bytes(bytes[cursor..cursor + 4].try_into().unwrap()) as usize;
        cursor += 4;
        let out = bytes[cursor..cursor + n].to_vec();
        cursor += n;
        out
    };
    let _counter = next();
    let _doc = next();
    let extra = Zeroizing::new(next());
    WalletReply { code, token, extra }
}

fn test_clock(ms: u64) -> [u8; 24] {
    let mut bytes = [0x11_u8; 24];
    bytes[16..].copy_from_slice(&ms.to_be_bytes());
    bytes
}

fn synthetic_material(seed_offset: u16) -> Zeroizing<[u8; 80]> {
    // Public synthetic BIP-39 test words (all-zero words except checksum word).
    // Offset 0 -> checksum 102; iterate valid 24-word checksums for second wallet.
    let mut words = [0_u16; 24];
    words[0] = seed_offset;
    for last in 0..2048_u16 {
        words[23] = last;
        if let Ok(draft) = vizor_vault_store::native_vault::VaultDraft::restore(&words) {
            return draft
                .complete_restore()
                .unwrap()
                .protected_payload()
                .unwrap();
        }
    }
    unreachable!("valid synthetic BIP-39 checksum exists");
}

fn setup_store_and_open_wallet(pin: &[u8], seed_offset: u16) -> (Zeroizing<Vec<u8>>, [u8; 8]) {
    let root = wallet_call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]]).extra;
    assert_eq!(root.len(), 64);
    assert_eq!(
        wallet_call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).code,
        OK
    );
    let session = add_wallet_and_open(&root, pin, seed_offset, 1_000);
    (root, session)
}

fn add_wallet_and_open(root: &[u8], pin: &[u8], seed_offset: u16, now_ms: u64) -> [u8; 8] {
    let clk = test_clock(now_ms);
    let reserved = wallet_call(2, [root, &[], &[], &[], &[], &clk, &[], &[6]]);
    assert_eq!(reserved.code, OK);
    let probed = wallet_call(3, [root, &[], &[], pin, &[], &clk, &reserved.token, &[]]);
    assert_eq!(probed.code, PENDING);
    assert_eq!(
        wallet_call(
            VAULT_WALLET_COMMAND_COMMIT,
            [&[], &[], &[], &[], &[], &[], &probed.token, &[]]
        )
        .code,
        OK
    );
    let auth = wallet_call(4, [&[], &[], &[], &[], &[], &[], &probed.token, &[]]);
    assert_eq!(auth.code, OK);
    let mat = synthetic_material(seed_offset);
    let staged = wallet_call(
        9,
        [root, &[], &[], &[], mat.as_slice(), &[], &auth.token, &[]],
    );
    assert_eq!(staged.code, PENDING);
    assert_eq!(
        wallet_call(
            VAULT_WALLET_COMMAND_COMMIT,
            [&[], &[], &[], &[], &[], &[], &staged.token, &[]]
        )
        .code,
        OK
    );
    let done = wallet_call(4, [&[], &[], &[], &[], &[], &[], &staged.token, &[]]);
    assert_eq!(done.code, OK);
    current_session()
}

fn current_session() -> [u8; 8] {
    let reply = wallet_call(15, [&[]; 8]);
    assert_eq!(reply.code, OK);
    reply.extra.as_slice().try_into().unwrap()
}

fn current_wallet_id() -> [u8; 16] {
    let reply = wallet_call(22, [&[]; 8]);
    assert_eq!(reply.code, OK);
    reply.extra[1..17].try_into().unwrap()
}

fn lock_wallet() {
    assert_eq!(wallet_call(6, [&[]; 8]).code, OK);
}

fn unlock_wallet(root: &[u8], pin: &[u8], now_ms: u64) -> (u32, Zeroizing<Vec<u8>>) {
    let clk = test_clock(now_ms);
    let reserved = wallet_call(2, [root, &[], &[], &[], &[], &clk, &[], &[1]]);
    assert_eq!(reserved.code, OK);
    let probed = wallet_call(3, [root, &[], &[], pin, &[], &clk, &reserved.token, &[]]);
    assert_eq!(probed.code, PENDING);
    assert_eq!(
        wallet_call(
            VAULT_WALLET_COMMAND_COMMIT,
            [&[], &[], &[], &[], &[], &[], &probed.token, &[]]
        )
        .code,
        OK
    );
    let done = wallet_call(4, [&[], &[], &[], &[], &[], &[], &probed.token, &[]]);
    (done.code, done.extra)
}

fn change_passcode(root: &[u8], old_pin: &[u8], new_pin: &[u8], now_ms: u64) -> [u8; 8] {
    let clk = test_clock(now_ms);
    let r1 = wallet_call(2, [root, &[], &[], &[], &[], &clk, &[], &[3]]);
    assert_eq!(r1.code, OK);
    let p1 = wallet_call(3, [root, &[], &[], old_pin, &[], &clk, &r1.token, &[]]);
    assert_eq!(p1.code, PENDING);
    assert_eq!(
        wallet_call(
            VAULT_WALLET_COMMAND_COMMIT,
            [&[], &[], &[], &[], &[], &[], &p1.token, &[]]
        )
        .code,
        OK
    );
    let auth = wallet_call(4, [&[], &[], &[], &[], &[], &[], &p1.token, &[]]);
    assert_eq!(auth.code, OK);

    let r2 = wallet_call(2, [root, &[], &[], &[], &[], &clk, &auth.token, &[4]]);
    assert_eq!(r2.code, OK);
    let p2 = wallet_call(3, [root, &[], &[], new_pin, &[], &clk, &r2.token, &[]]);
    assert_eq!(p2.code, PENDING);
    assert_eq!(
        wallet_call(
            VAULT_WALLET_COMMAND_COMMIT,
            [&[], &[], &[], &[], &[], &[], &p2.token, &[]]
        )
        .code,
        OK
    );
    let done = wallet_call(4, [&[], &[], &[], &[], &[], &[], &p2.token, &[]]);
    assert_eq!(done.code, OK);
    current_session()
}

fn stage_removal(root: &[u8], pin: &[u8], now_ms: u64) -> Vec<u8> {
    let clk = test_clock(now_ms);
    let reserved = wallet_call(2, [root, &[], &[], &[], &[], &clk, &[], &[5]]);
    assert_eq!(reserved.code, OK);
    let probed = wallet_call(3, [root, &[], &[], pin, &[], &clk, &reserved.token, &[]]);
    assert_eq!(probed.code, PENDING);
    probed.token
}

fn open_hidden(passphrase: &[u8], seed_offset: u16) {
    let begun = crate::vault_passphrase_context_begin();
    assert_eq!(begun.status, VaultNativeStatus::Ok);
    // SAFETY: `passphrase` stays live and immutable for this call.
    assert_eq!(
        unsafe {
            crate::vault_passphrase_context_submit(
                begun.context.clone(),
                passphrase.as_ptr(),
                passphrase.len(),
                passphrase.as_ptr(),
                passphrase.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    let mat = synthetic_material(seed_offset);
    // SAFETY: `mat` stays live and immutable for this call.
    assert_eq!(
        unsafe {
            crate::vault_custody_passphrase_context_prepare(
                begun.context.clone(),
                mat.as_ptr(),
                mat.len(),
            )
        },
        VaultNativeStatus::Ok
    );
    assert_eq!(
        crate::vault_passphrase_context_commit(begun.context),
        VaultNativeStatus::Ok
    );
}

fn close_hidden() {
    let closing = crate::vault_passphrase_context_close_begin();
    assert_eq!(closing.status, VaultNativeStatus::Ok);
    assert_eq!(
        crate::vault_passphrase_context_close_commit(closing.close),
        VaultNativeStatus::Ok
    );
}

fn read_rows(
    session: &[u8; 8],
    day: u32,
    facts: u32,
) -> Result<Vec<(u8, u32, u8)>, VaultNativeStatus> {
    // SAFETY: `session` is a live 8-byte array for this call.
    let res = unsafe { vault_security_log_read(session.as_ptr(), session.len(), day, facts) };
    if res.status != VaultNativeStatus::Ok {
        assert!(res.response.data.is_null() && res.response.len == 0);
        return Err(res.status);
    }
    // SAFETY: returned allocation is valid until freed once below.
    let raw = unsafe { std::slice::from_raw_parts(res.response.data, res.response.len).to_vec() };
    // SAFETY: exact allocation returned by `vault_security_log_read`.
    unsafe { crate::vault_mobile_free(res.response) };
    assert!(raw.len() >= 2 && raw[0] == 1);
    let count = usize::from(raw[1]);
    assert_eq!(raw.len(), 2 + count * 6);
    let mut rows = Vec::with_capacity(count);
    for chunk in raw[2..].chunks_exact(6) {
        let day = u32::from_be_bytes(chunk[1..5].try_into().unwrap());
        rows.push((chunk[0], day, chunk[5]));
    }
    Ok(rows)
}

fn signal(source: u32, session: &[u8], day: u32, facts: u32) -> VaultLifecycleResult {
    // SAFETY: `session` slice is live for this call.
    unsafe { vault_security_signal(source, session.as_ptr(), session.len(), day, facts) }
}

fn set_foreground(active: bool) {
    let event = if active {
        LIFECYCLE_ACTIVE
    } else {
        LIFECYCLE_INACTIVE
    };
    let facts = if active {
        VAULT_FACT_FOREGROUND | VAULT_FACT_DEVICE_SAFE
    } else {
        VAULT_FACT_DEVICE_SAFE
    };
    let res = vault_lifecycle_event(event, 100, facts, 0);
    assert_eq!(res.status, VaultNativeStatus::Ok);
}

#[test]
fn all_nine_sources_map_to_expected_kinds_and_invalid_inputs_are_refused() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (root, session) = setup_store_and_open_wallet(b"012345", 0);

    // 1 & 2: RECORD sources (SETUP_CREATED, SETUP_RESTORED).
    let created = vault_security_event(
        VAULT_SECURITY_EVENT_RECORD,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
        DAY,
    );
    assert_eq!(created.status, VaultNativeStatus::Ok);
    assert_eq!(created.effects, 0);
    assert_eq!(created.flags, VAULT_SECURITY_FLAG_LOG_FLUSH);
    let restored = vault_security_event(
        VAULT_SECURITY_EVENT_RECORD,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_SETUP_RESTORED),
        DAY,
    );
    assert_eq!(restored.status, VaultNativeStatus::Ok);
    assert_eq!(restored.flags, VAULT_SECURITY_FLAG_LOG_FLUSH);

    // 3, 5, 6, 7: BEGIN -> END sources (same session).
    for source in [
        VAULT_SECURITY_SOURCE_ROUND_RESPONSE,
        VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED,
        VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED,
        VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED,
    ] {
        let begun = vault_security_event(
            VAULT_SECURITY_EVENT_BEGIN,
            VAULT_FACT_FOREGROUND,
            u64::from(source),
            0,
        );
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_ne!(begun.ticket, 0);
        let ended = vault_security_event(
            VAULT_SECURITY_EVENT_END,
            VAULT_FACT_FOREGROUND,
            begun.ticket,
            DAY,
        );
        assert_eq!(ended.status, VaultNativeStatus::Ok);
        assert_eq!(ended.flags, VAULT_SECURITY_FLAG_LOG_FLUSH);
    }

    // 8 & 9: SIGNAL sources (NETWORK, IGNORED).
    for source in [VAULT_SECURITY_SOURCE_NETWORK, VAULT_SECURITY_SOURCE_IGNORED] {
        let sig = signal(source, &session, DAY, VAULT_FACT_FOREGROUND);
        assert_eq!(sig.status, VaultNativeStatus::Ok);
        assert_eq!(sig.effects, 0);
        assert_eq!(sig.flags, VAULT_SECURITY_FLAG_LOG_FLUSH);
    }
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);

    // 4: PASSCODE_CHANGED advances epoch by +1.
    let begun = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_PASSCODE_CHANGED),
        0,
    );
    assert_ne!(begun.ticket, 0);
    let next_session = change_passcode(&root, b"012345", b"654321", 2_000);
    let ended = vault_security_event(
        VAULT_SECURITY_EVENT_END,
        VAULT_FACT_FOREGROUND,
        begun.ticket,
        DAY,
    );
    assert_eq!(ended.status, VaultNativeStatus::Ok);
    assert_eq!(ended.flags, VAULT_SECURITY_FLAG_LOG_FLUSH);
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);

    // Newest first; BIOMETRICS + SIGNING merged into count 2 on same day.
    let rows = read_rows(&next_session, DAY, VAULT_FACT_FOREGROUND).unwrap();
    assert_eq!(
        rows,
        vec![
            (ActivityKind::Settings as u8, DAY, 1),
            (ActivityKind::Ignored as u8, DAY, 1),
            (ActivityKind::Network as u8, DAY, 1),
            (ActivityKind::PhraseViewed as u8, DAY, 1),
            (ActivityKind::Settings as u8, DAY, 2),
            (ActivityKind::Signed as u8, DAY, 1),
            (ActivityKind::Restored as u8, DAY, 1),
            (ActivityKind::Created as u8, DAY, 1),
        ]
    );

    // Refusal of unknown events, unknown sources, mismatched source/event pairs,
    // unknown fact bits, out-of-range days and malformed sessions.
    assert_eq!(
        vault_security_event(99, VAULT_FACT_FOREGROUND, 0, DAY).status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        vault_security_event(VAULT_SECURITY_EVENT_BEGIN, VAULT_FACT_FOREGROUND, 0, DAY).status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_BEGIN,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
            DAY
        )
        .status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_RECORD,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
            DAY
        )
        .status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_FLUSH_PENDING,
            VAULT_FACT_FOREGROUND,
            1,
            DAY
        )
        .status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_RECORD,
            VAULT_FACT_FOREGROUND | 4,
            u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
            DAY
        )
        .status,
        VaultNativeStatus::InvalidInput
    );
    for bad_day in [ACTIVITY_MAX_DAY + 1, u32::MAX] {
        assert_eq!(
            vault_security_event(
                VAULT_SECURITY_EVENT_RECORD,
                VAULT_FACT_FOREGROUND,
                u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
                bad_day
            )
            .status,
            VaultNativeStatus::InvalidInput
        );
        assert_eq!(
            signal(
                VAULT_SECURITY_SOURCE_NETWORK,
                &next_session,
                bad_day,
                VAULT_FACT_FOREGROUND
            )
            .status,
            VaultNativeStatus::InvalidInput
        );
        assert_eq!(
            read_rows(&next_session, bad_day, VAULT_FACT_FOREGROUND),
            Err(VaultNativeStatus::InvalidInput)
        );
    }
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_ROUND_RESPONSE,
            &next_session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &[0; 8],
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .status,
        VaultNativeStatus::InvalidInput
    );
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &[1; 7],
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .status,
        VaultNativeStatus::InvalidInput
    );
    // SAFETY: null pointer check must reject without dereferencing.
    assert_eq!(
        unsafe {
            vault_security_signal(
                VAULT_SECURITY_SOURCE_NETWORK,
                std::ptr::null(),
                8,
                DAY,
                VAULT_FACT_FOREGROUND,
            )
        }
        .status,
        VaultNativeStatus::InvalidInput
    );
    // SAFETY: null pointer check must reject without dereferencing.
    assert_eq!(
        unsafe { vault_security_log_read(std::ptr::null(), 8, DAY, VAULT_FACT_FOREGROUND) }.status,
        VaultNativeStatus::InvalidInput
    );
}

#[test]
fn log_flush_flag_owns_its_own_bit_apart_from_lifecycle_flags() {
    assert_eq!(VAULT_SECURITY_FLAG_LOG_FLUSH, 16);
    let lifecycle =
        LIFECYCLE_FLAG_ADMITTED | LIFECYCLE_FLAG_DRAIN | LIFECYCLE_FLAG_USER_LEAVE_CONSUMED;
    assert_eq!(VAULT_SECURITY_FLAG_LOG_FLUSH & lifecycle, 0);
    // Bit 8 is reserved by the selected-mailbox lifecycle flag in native tables.
    assert_eq!(VAULT_SECURITY_FLAG_LOG_FLUSH & 8, 0);
}

#[test]
fn capture_eligibility_duplicate_end_cancel_and_capture_cap() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (_root, session) = setup_store_and_open_wallet(b"012345", 0);

    // Not foreground or cleanup fault at BEGIN -> ticket 0.
    for facts in [
        0,
        VAULT_FACT_CLEANUP_FAULT,
        VAULT_FACT_FOREGROUND | VAULT_FACT_CLEANUP_FAULT,
    ] {
        let begun = vault_security_event(
            VAULT_SECURITY_EVENT_BEGIN,
            facts,
            u64::from(VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
            0,
        );
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        assert_eq!(begun.ticket, 0);
    }

    // AutoLock inactive refuses BEGIN even if native facts say FOREGROUND.
    set_foreground(false);
    let inactive = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
        0,
    );
    assert_eq!(inactive.ticket, 0);
    set_foreground(true);

    // Duplicate END on one ticket records exactly once.
    let begun = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
        0,
    );
    assert_ne!(begun.ticket, 0);
    let first = vault_security_event(
        VAULT_SECURITY_EVENT_END,
        VAULT_FACT_FOREGROUND,
        begun.ticket,
        DAY,
    );
    assert_eq!(first.flags, VAULT_SECURITY_FLAG_LOG_FLUSH);
    let second = vault_security_event(
        VAULT_SECURITY_EVENT_END,
        VAULT_FACT_FOREGROUND,
        begun.ticket,
        DAY,
    );
    assert_eq!(second.flags, 0);

    // CANCEL removes the ticket so a subsequent END records nothing.
    let cancelled = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED),
        0,
    );
    assert_ne!(cancelled.ticket, 0);
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_CANCEL,
            VAULT_FACT_FOREGROUND,
            cancelled.ticket,
            0
        )
        .status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_END,
            VAULT_FACT_FOREGROUND,
            cancelled.ticket,
            DAY
        )
        .flags,
        0
    );

    // END when not foreground or faulted drops the ticket without recording.
    for end_facts in [0, VAULT_FACT_FOREGROUND | VAULT_FACT_CLEANUP_FAULT] {
        let t = vault_security_event(
            VAULT_SECURITY_EVENT_BEGIN,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED),
            0,
        )
        .ticket;
        assert_ne!(t, 0);
        let res = vault_security_event(VAULT_SECURITY_EVENT_END, end_facts, t, DAY);
        assert_eq!(res.flags, 0);
    }

    // Bounded capture table caps at 64.
    for _ in 0..70 {
        assert_ne!(
            vault_security_event(
                VAULT_SECURITY_EVENT_BEGIN,
                VAULT_FACT_FOREGROUND,
                u64::from(VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
                0,
            )
            .ticket,
            0
        );
    }
    assert_eq!(captures_len_for_test(), 64);

    // Only the one valid ROUND_RESPONSE row was recorded.
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::Signed as u8, DAY, 1)]
    );

    // Locked wallet refuses BEGIN and RECORD.
    lock_wallet();
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_BEGIN,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
            0,
        )
        .ticket,
        0
    );
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_RECORD,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
            DAY,
        )
        .flags,
        0
    );
}

#[test]
fn passcode_change_requires_exact_successor_session_and_same_wallet() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (root, session1) = setup_store_and_open_wallet(b"012345", 0);

    // Same epoch (no change happened) is refused for PASSCODE_CHANGED.
    let t_same = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_PASSCODE_CHANGED),
        0,
    )
    .ticket;
    assert_ne!(t_same, 0);
    assert_eq!(
        vault_security_event(VAULT_SECURITY_EVENT_END, VAULT_FACT_FOREGROUND, t_same, DAY).flags,
        0
    );

    // Two epoch advances (epoch + 2) is refused for PASSCODE_CHANGED.
    let t_skip = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_PASSCODE_CHANGED),
        0,
    )
    .ticket;
    let _ = change_passcode(&root, b"012345", b"111111", 2_000);
    let session3 = change_passcode(&root, b"111111", b"222222", 3_000);
    assert_eq!(
        vault_security_event(VAULT_SECURITY_EVENT_END, VAULT_FACT_FOREGROUND, t_skip, DAY).flags,
        0
    );
    assert!(
        read_rows(&session3, DAY, VAULT_FACT_FOREGROUND)
            .unwrap()
            .is_empty()
    );

    // Exact +1 successor on same wallet succeeds, while non-passcode sources
    // captured before Lock/reopen or wallet switch are rejected.
    let t_bio = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED),
        0,
    )
    .ticket;
    let t_pc = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_PASSCODE_CHANGED),
        0,
    )
    .ticket;
    let session4 = change_passcode(&root, b"222222", b"333333", 4_000);
    assert_ne!(session1, session4);
    assert_eq!(
        vault_security_event(VAULT_SECURITY_EVENT_END, VAULT_FACT_FOREGROUND, t_bio, DAY).flags,
        0,
        "biometrics capture must not match a newer session epoch"
    );
    assert_eq!(
        vault_security_event(VAULT_SECURITY_EVENT_END, VAULT_FACT_FOREGROUND, t_pc, DAY).flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(
        read_rows(&session4, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::Settings as u8, DAY, 1)]
    );

    // Switching to another wallet invalidates any pending PASSCODE_CHANGED ticket
    // even if wallet_epoch happens to be +1.
    assert_eq!(wallet_call(17, [&[]; 8]).code, OK);
    assert_eq!(wallet_call(18, [&[]; 8]).code, OK);
    let session_w2 = add_wallet_and_open(&root, b"444444", 1, 5_000);
    // Capture on wallet 2, lock, unlock wallet 1 -> wallet_id differs!
    let t_cross = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_PASSCODE_CHANGED),
        0,
    )
    .ticket;
    lock_wallet();
    assert_eq!(unlock_wallet(&root, b"333333", 6_000).0, OK);
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_END,
            VAULT_FACT_FOREGROUND,
            t_cross,
            DAY
        )
        .flags,
        0
    );
    assert_ne!(session_w2, current_session());
}

#[test]
fn hidden_vault_logs_stay_in_memory_only_and_isolate_from_standard_log() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (_root, session) = setup_store_and_open_wallet(b"012345", 0);

    // Bootstrap auto-lock so policy_setting_logged sees a known previous delay.
    let boot = vault_policy_setting_logged(
        VAULT_POLICY_SETTING_AUTO_LOCK,
        VAULT_POLICY_OP_BOOTSTRAP,
        0,
        0,
        DAY,
    );
    assert_eq!(boot.status, VaultNativeStatus::Ok);

    // Capture a base ticket before opening hidden -> must not complete in hidden.
    let base_ticket = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
        0,
    )
    .ticket;
    assert_ne!(base_ticket, 0);

    open_hidden(b"extra-secret-word", 0);

    // Base ticket cannot complete while hidden is open.
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_END,
            VAULT_FACT_FOREGROUND,
            base_ticket,
            DAY
        )
        .flags,
        0
    );

    // Base-only sources are refused while hidden is open.
    for source in [
        VAULT_SECURITY_SOURCE_PASSCODE_CHANGED,
        VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED,
        VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED,
        VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED,
    ] {
        assert_eq!(
            vault_security_event(
                VAULT_SECURITY_EVENT_BEGIN,
                VAULT_FACT_FOREGROUND,
                u64::from(source),
                0,
            )
            .ticket,
            0
        );
    }
    for source in [
        VAULT_SECURITY_SOURCE_SETUP_CREATED,
        VAULT_SECURITY_SOURCE_SETUP_RESTORED,
    ] {
        assert_eq!(
            vault_security_event(
                VAULT_SECURITY_EVENT_RECORD,
                VAULT_FACT_FOREGROUND,
                u64::from(source),
                DAY,
            )
            .flags,
            0
        );
    }

    // Allowed in hidden: ROUND_RESPONSE, NETWORK, IGNORED, and Auto-lock SET.
    let signed_t = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
        0,
    )
    .ticket;
    assert_ne!(signed_t, 0);
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_END,
            VAULT_FACT_FOREGROUND,
            signed_t,
            DAY
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    let policy = vault_policy_setting_logged(
        VAULT_POLICY_SETTING_AUTO_LOCK,
        VAULT_POLICY_OP_SET,
        60,
        VAULT_FACT_FOREGROUND,
        DAY,
    );
    assert_eq!(policy.status, VaultNativeStatus::Ok);
    assert_eq!(policy.flags, VAULT_SECURITY_FLAG_LOG_FLUSH);

    // Capture a hidden ticket and queue a signal, then test stale generation after reopen.
    let hidden_ticket = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
        0,
    )
    .ticket;
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);

    // Zero files created on disk in the security-log directory!
    assert_eq!(fs::read_dir(&dirs.log).unwrap().count(), 0);
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![
            (ActivityKind::Settings as u8, DAY, 1),
            (ActivityKind::Network as u8, DAY, 1),
            (ActivityKind::Signed as u8, DAY, 1),
        ]
    );

    // Enqueue one hidden job and keep a hidden capture ticket, then close &
    // reopen hidden BEFORE flushing: both queued work and the ticket must be
    // dropped when the hidden context retires, so the stale generation cannot
    // land in the replacement hidden context.
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_IGNORED,
            &session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(hidden_entries_for_test(), (1, 1));
    close_hidden();
    assert_eq!(hidden_entries_for_test(), (0, 0));

    // Hidden ticket captured before close cannot complete on base.
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_END,
            VAULT_FACT_FOREGROUND,
            hidden_ticket,
            DAY
        )
        .flags,
        0
    );
    // Base log is completely empty and no file exists.
    assert!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND)
            .unwrap()
            .is_empty()
    );
    assert_eq!(fs::read_dir(&dirs.log).unwrap().count(), 0);

    // Reopening hidden starts empty; the earlier stale queued job is dropped.
    open_hidden(b"extra-secret-word", 0);
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND)
            .unwrap()
            .is_empty()
    );
    close_hidden();

    // Lock also drops queued hidden events and hidden capture tickets.
    open_hidden(b"extra-secret-word", 0);
    let locked_ticket = vault_security_event(
        VAULT_SECURITY_EVENT_BEGIN,
        VAULT_FACT_FOREGROUND,
        u64::from(VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
        0,
    )
    .ticket;
    assert_ne!(locked_ticket, 0);
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(hidden_entries_for_test(), (1, 1));
    lock_wallet();
    assert_eq!(hidden_entries_for_test(), (0, 0));
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_END,
            VAULT_FACT_FOREGROUND,
            locked_ticket,
            DAY
        )
        .flags,
        0
    );
}

#[test]
fn security_signal_requires_exact_open_session_and_valid_source() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (_root, session) = setup_store_and_open_wallet(b"012345", 0);

    let mut wrong_session = session;
    wrong_session[1] ^= 1;
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &wrong_session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .status,
        VaultNativeStatus::Unavailable
    );
    assert_eq!(
        signal(VAULT_SECURITY_SOURCE_NETWORK, &session, DAY, 0).status,
        VaultNativeStatus::Unavailable
    );
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session,
            DAY,
            VAULT_FACT_FOREGROUND | VAULT_FACT_CLEANUP_FAULT
        )
        .status,
        VaultNativeStatus::Unavailable
    );
    assert_eq!(queue_len_for_test(), 0);

    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_IGNORED,
            &session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![
            (ActivityKind::Ignored as u8, DAY, 1),
            (ActivityKind::Network as u8, DAY, 1),
        ]
    );
    assert_eq!(
        read_rows(&wrong_session, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::ViewingStale)
    );
    assert_eq!(
        read_rows(&session, DAY, 0),
        Err(VaultNativeStatus::Unavailable)
    );
}

#[test]
fn policy_setting_logged_records_only_changed_writes_and_never_fails_on_bad_day() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (_root, session) = setup_store_and_open_wallet(b"012345", 0);

    // Bootstrap both settings: reads/bootstraps record nothing.
    let al_boot = vault_policy_setting_logged(
        VAULT_POLICY_SETTING_AUTO_LOCK,
        VAULT_POLICY_OP_BOOTSTRAP,
        0,
        0,
        DAY,
    );
    assert_eq!(
        al_boot,
        VaultPolicyResult {
            status: VaultNativeStatus::Ok,
            value: 30,
            flags: 0,
        }
    );
    let ot_boot = vault_policy_setting_logged(
        VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
        VAULT_POLICY_OP_BOOTSTRAP,
        0,
        0,
        DAY,
    );
    assert_eq!(
        ot_boot,
        VaultPolicyResult {
            status: VaultNativeStatus::Ok,
            value: 0,
            flags: 0,
        }
    );
    assert_eq!(
        vault_policy_setting_logged(
            VAULT_POLICY_SETTING_AUTO_LOCK,
            VAULT_POLICY_OP_READ,
            0,
            0,
            DAY,
        ),
        VaultPolicyResult {
            status: VaultNativeStatus::Ok,
            value: 30,
            flags: 0,
        }
    );
    assert_eq!(
        vault_policy_setting_logged(
            VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
            VAULT_POLICY_OP_READ_CACHED,
            0,
            0,
            DAY,
        ),
        VaultPolicyResult {
            status: VaultNativeStatus::Ok,
            value: 0,
            flags: 0,
        }
    );
    assert_eq!(queue_len_for_test(), 0);

    // Auto-lock 30 -> 60 records Settings; 60 -> 60 is a no-op.
    let set60 = vault_policy_setting_logged(
        VAULT_POLICY_SETTING_AUTO_LOCK,
        VAULT_POLICY_OP_SET,
        60,
        VAULT_FACT_FOREGROUND,
        DAY,
    );
    assert_eq!(set60.status, VaultNativeStatus::Ok);
    assert_eq!(set60.value, 60);
    assert_eq!(set60.flags, VAULT_SECURITY_FLAG_LOG_FLUSH);

    let noop = vault_policy_setting_logged(
        VAULT_POLICY_SETTING_AUTO_LOCK,
        VAULT_POLICY_OP_SET,
        60,
        VAULT_FACT_FOREGROUND,
        DAY,
    );
    assert_eq!(noop.status, VaultNativeStatus::Ok);
    assert_eq!(noop.flags, 0);

    // Invalid day still persists the setting, only skips logging.
    let bad_day = vault_policy_setting_logged(
        VAULT_POLICY_SETTING_AUTO_LOCK,
        VAULT_POLICY_OP_SET,
        0,
        VAULT_FACT_FOREGROUND,
        ACTIVITY_MAX_DAY + 1,
    );
    assert_eq!(bad_day.status, VaultNativeStatus::Ok);
    assert_eq!(bad_day.value, 0);
    assert_eq!(bad_day.flags, 0);

    // One-time address verification 0 -> 1 records Settings; 1 -> 1 is a no-op.
    let ot_on = vault_policy_setting_logged(
        VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
        VAULT_POLICY_OP_SET,
        1,
        VAULT_FACT_FOREGROUND,
        DAY,
    );
    assert_eq!(ot_on.status, VaultNativeStatus::Ok);
    assert_eq!(ot_on.value, 1);
    assert_eq!(ot_on.flags, VAULT_SECURITY_FLAG_LOG_FLUSH);

    let ot_noop = vault_policy_setting_logged(
        VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
        VAULT_POLICY_OP_SET,
        1,
        VAULT_FACT_FOREGROUND,
        DAY,
    );
    assert_eq!(ot_noop.status, VaultNativeStatus::Ok);
    assert_eq!(ot_noop.flags, 0);

    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::Settings as u8, DAY, 2)]
    );

    // With no wallet open, policy still persists with flags == 0.
    lock_wallet();
    let locked_set = vault_policy_setting_logged(
        VAULT_POLICY_SETTING_AUTO_LOCK,
        VAULT_POLICY_OP_SET,
        30,
        VAULT_FACT_FOREGROUND,
        DAY,
    );
    assert_eq!(locked_set.status, VaultNativeStatus::Ok);
    assert_eq!(locked_set.value, 30);
    assert_eq!(locked_set.flags, 0);
}

#[test]
fn record_order_queue_cap_day_bounds_and_retention_rules() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (_root, session) = setup_store_and_open_wallet(b"012345", 0);

    // Day 0 and ACTIVITY_MAX_DAY both work; order is newest first.
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_RECORD,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
            0,
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session,
            0,
            VAULT_FACT_FOREGROUND
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(
        read_rows(&session, 0, VAULT_FACT_FOREGROUND).unwrap(),
        vec![
            (ActivityKind::Network as u8, 0, 1),
            (ActivityKind::Created as u8, 0, 1),
        ]
    );
    // 90 days kept, 91 days expired on read.
    assert_eq!(
        read_rows(&session, 90, VAULT_FACT_FOREGROUND)
            .unwrap()
            .len(),
        2
    );
    assert!(
        read_rows(&session, 91, VAULT_FACT_FOREGROUND)
            .unwrap()
            .is_empty()
    );

    // Write at ACTIVITY_MAX_DAY; backward clock at DAY keeps it visible.
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_IGNORED,
            &session,
            ACTIVITY_MAX_DAY,
            VAULT_FACT_FOREGROUND
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::Ignored as u8, ACTIVITY_MAX_DAY, 1)]
    );

    // Queue cap at 64 drops overflow without failing caller.
    for _ in 0..70 {
        let res = signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session,
            ACTIVITY_MAX_DAY,
            VAULT_FACT_FOREGROUND,
        );
        assert_eq!(res.status, VaultNativeStatus::Ok);
        assert_eq!(res.flags, VAULT_SECURITY_FLAG_LOG_FLUSH);
    }
    assert_eq!(queue_len_for_test(), QUEUE_CAPACITY);
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert_eq!(queue_len_for_test(), 0);
    let rows = read_rows(&session, ACTIVITY_MAX_DAY, VAULT_FACT_FOREGROUND).unwrap();
    assert_eq!(rows[0], (ActivityKind::Network as u8, ACTIVITY_MAX_DAY, 64));
}

#[test]
fn waiting_cleared_failures_saturate_wait_across_hidden_and_respect_landed_rule() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (root, _session) = setup_store_and_open_wallet(b"012345", 0);

    // Lock, enter 3 wrong PINs, then unlock -> ACK notes 3 waiting failures.
    lock_wallet();
    for i in 0..3 {
        let (code, extra) = unlock_wallet(&root, b"999999", 2_000 + i * 10);
        assert_eq!(code, MISMATCH);
        assert!(extra.is_empty());
    }
    let (code, extra) = unlock_wallet(&root, b"012345", 3_000);
    assert_eq!(code, OK);
    assert!(extra.is_empty());
    assert_eq!(waiting_failures_for_test(), 3);

    let session = current_session();

    // Open hidden vault: FLUSH_PENDING, SIGNAL and read must NOT write waiting
    // failures into the hidden log or consume waiting_failures!
    open_hidden(b"extra", 0);
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_FLUSH_PENDING,
            VAULT_FACT_FOREGROUND,
            0,
            DAY
        )
        .flags,
        0
    );
    assert_eq!(waiting_failures_for_test(), 3);
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .status,
        VaultNativeStatus::Ok
    );
    assert_eq!(waiting_failures_for_test(), 3);
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::Network as u8, DAY, 1)]
    );
    assert_eq!(waiting_failures_for_test(), 3);
    close_hidden();

    // Pre-rename failure restores waiting_failures so nothing is lost.
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_FLUSH_PENDING,
            VAULT_FACT_FOREGROUND,
            0,
            DAY
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(waiting_failures_for_test(), 0);
    arm_fault(FaultStage::BeforeRename, || {
        Err(io::Error::other("pre-rename"))
    });
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    clear_fault();
    assert_eq!(
        waiting_failures_for_test(),
        3,
        "pre-rename failure must put the count back"
    );

    // Post-rename ("landed") failure does NOT restore waiting_failures.
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_FLUSH_PENDING,
            VAULT_FACT_FOREGROUND,
            0,
            DAY
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    arm_fault(FaultStage::BeforeDirectorySync, || {
        Err(io::Error::other("dir-sync"))
    });
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    clear_fault();
    assert_eq!(
        waiting_failures_for_test(),
        0,
        "once renamed (landed), count must never be put back"
    );
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::FailedUnlock as u8, DAY, 3)]
    );

    // Saturation at 255 and write-before-read via vault_security_log_read.
    note_cleared_failures(200);
    note_cleared_failures(100);
    assert_eq!(waiting_failures_for_test(), 255);
    assert_eq!(
        read_rows(&session, DAY + 1, VAULT_FACT_FOREGROUND).unwrap(),
        vec![
            (ActivityKind::FailedUnlock as u8, DAY + 1, 255),
            (ActivityKind::FailedUnlock as u8, DAY, 3),
        ]
    );
    assert_eq!(waiting_failures_for_test(), 0);

    // Waiting count survives Lock and lands in the next standard vault opened.
    note_cleared_failures(5);
    lock_wallet();
    assert_eq!(waiting_failures_for_test(), 5);
    assert_eq!(unlock_wallet(&root, b"012345", 4_000).0, OK);
    let reopened = current_session();
    assert_eq!(
        read_rows(&reopened, DAY + 2, VAULT_FACT_FOREGROUND).unwrap()[0],
        (ActivityKind::FailedUnlock as u8, DAY + 2, 5)
    );
}

#[test]
fn delete_commit_retires_log_before_document_and_releases_only_on_exact_unchanged_proof() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (root, session) = setup_store_and_open_wallet(b"012345", 0);
    let wallet_id = current_wallet_id();
    let hex_key = key_hex(&wallet_key(&wallet_id));

    // Write an initial log file + an abandoned legacy temp file.
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_RECORD,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
            DAY,
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    let log_file = dirs.log.join(&hex_key);
    let legacy_tmp = dirs.log.join(format!(".{hex_key}.tmp"));
    assert!(log_file.exists());
    fs::write(&legacy_tmp, [0_u8; 4]).unwrap();

    // Case A: log retire failure blocks removal commit BEFORE document changes;
    // cancel proves unchanged and releases retirement.
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    let token_a = stage_removal(&root, b"012345", 2_000);
    arm_fault(FaultStage::BeforeUnlink, || Err(io::Error::other("unlink")));
    let commit_a = wallet_call(
        VAULT_WALLET_COMMAND_COMMIT,
        [&[], &[], &[], &[], &[], &[], &token_a, &[]],
    );
    clear_fault();
    assert_eq!(commit_a.code, STORAGE);
    assert_eq!(commit_a.extra.as_slice(), &[UNCHANGED]);
    // Queued write is fenced while retired.
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::ViewingStale)
    );
    // Cancel proves unchanged -> releases fence.
    let cancel_a = wallet_call(10, [&[], &[], &[], &[], &[], &[], &token_a, &[]]);
    assert_eq!(cancel_a.code, OK);
    assert_eq!(cancel_a.extra.as_slice(), &[UNCHANGED]);
    // Queue a pre-retire-like job with the old revision by staging a second
    // signal before retire, cancelling without flushing in between, then flushing
    // after release so only `revision != expected_revision` drops it.
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    let token_a2 = stage_removal(&root, b"012345", 2_500);
    arm_fault(FaultStage::BeforeUnlink, || Err(io::Error::other("unlink")));
    let commit_a2 = wallet_call(
        VAULT_WALLET_COMMAND_COMMIT,
        [&[], &[], &[], &[], &[], &[], &token_a2, &[]],
    );
    clear_fault();
    assert_eq!(commit_a2.code, STORAGE);
    assert_eq!(commit_a2.extra.as_slice(), &[UNCHANGED]);
    let cancel_a2 = wallet_call(10, [&[], &[], &[], &[], &[], &[], &token_a2, &[]]);
    assert_eq!(cancel_a2.code, OK);
    assert_eq!(cancel_a2.extra.as_slice(), &[UNCHANGED]);
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    // Log is usable again; queued pre-retire write was dropped by revision fence.
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::Created as u8, DAY, 1)]
    );

    // Case B: retire succeeds (deletes file + temp), then persist_document fails
    // pre-rename -> document unchanged -> cancel releases retirement.
    let token_b = stage_removal(&root, b"012345", 3_000);
    // Skip 1 BeforeRename (counter write in commit), fail the 2nd (document write).
    arm_fault_after(FaultStage::BeforeRename, 1, || {
        Err(io::Error::other("pre-doc-rename"))
    });
    let commit_b = wallet_call(
        VAULT_WALLET_COMMAND_COMMIT,
        [&[], &[], &[], &[], &[], &[], &token_b, &[]],
    );
    clear_fault();
    assert_eq!(commit_b.code, STORAGE);
    assert_eq!(commit_b.extra.as_slice(), &[UNCHANGED]);
    assert!(!log_file.exists(), "retire deleted final log file");
    assert!(!legacy_tmp.exists(), "retire deleted temp log file");
    // Still fenced before cancel.
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::ViewingStale)
    );
    let cancel_b = wallet_call(10, [&[], &[], &[], &[], &[], &[], &token_b, &[]]);
    assert_eq!(cancel_b.code, OK);
    assert_eq!(cancel_b.extra.as_slice(), &[UNCHANGED]);
    // Released: new writes succeed.
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_IGNORED,
            &session,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .status,
        VaultNativeStatus::Ok
    );
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::Ignored as u8, DAY, 1)]
    );

    // Case C: post-rename (uncertain) document failure retains retirement permanently.
    let token_c = stage_removal(&root, b"012345", 4_000);
    arm_fault_after(FaultStage::BeforeDirectorySync, 1, || {
        Err(io::Error::other("doc-dir-sync"))
    });
    let commit_c = wallet_call(
        VAULT_WALLET_COMMAND_COMMIT,
        [&[], &[], &[], &[], &[], &[], &token_c, &[]],
    );
    clear_fault();
    assert_eq!(commit_c.code, STORAGE);
    assert_eq!(commit_c.extra.as_slice(), &[UNCERTAIN]);
    assert!(!log_file.exists());
    // Cancel reports UNCERTAIN and does NOT release the retirement fence.
    let cancel_c = wallet_call(10, [&[], &[], &[], &[], &[], &[], &token_c, &[]]);
    assert_eq!(cancel_c.code, OK);
    assert_eq!(cancel_c.extra.as_slice(), &[UNCERTAIN]);
    assert!(
        LOG_STATE
            .lock()
            .unwrap()
            .retired
            .contains(&wallet_key(&wallet_id))
    );

    // Case D: clean removal commit deletes log and retains retirement permanently.
    crate::storage::reset_for_test();
    let dirs2 = TestDirs::new();
    dirs2.install_all();
    let (root2, session2) = setup_store_and_open_wallet(b"012345", 0);
    let wid2 = current_wallet_id();
    let key2 = wallet_key(&wid2);
    let log_file2 = dirs2.log.join(key_hex(&key2));
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session2,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .status,
        VaultNativeStatus::Ok
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(log_file2.exists());
    // Queue one event before the clean delete, without flushing it.
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_IGNORED,
            &session2,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    let token_d = stage_removal(&root2, b"012345", 5_000);
    let commit_d = wallet_call(
        VAULT_WALLET_COMMAND_COMMIT,
        [&[], &[], &[], &[], &[], &[], &token_d, &[]],
    );
    assert_eq!(commit_d.code, OK);
    assert_eq!(commit_d.extra.as_slice(), &[COMMITTED_CHANGED]);
    assert!(!log_file2.exists());
    // Before ACK, a new event and a read are refused and flushing the queued
    // pre-delete event creates no file.
    assert_eq!(
        signal(
            VAULT_SECURITY_SOURCE_NETWORK,
            &session2,
            DAY,
            VAULT_FACT_FOREGROUND
        )
        .status,
        VaultNativeStatus::Unavailable
    );
    assert_eq!(
        read_rows(&session2, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::ViewingStale)
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(!log_file2.exists());
    assert_eq!(
        wallet_call(4, [&[], &[], &[], &[], &[], &[], &token_d, &[]]).code,
        OK
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(!log_file2.exists());
    assert!(LOG_STATE.lock().unwrap().retired.contains(&key2));
}

#[test]
fn deleting_one_wallet_keeps_another_wallets_log_readable() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (root, _session_a) = setup_store_and_open_wallet(b"012345", 0);
    let wallet_a = current_wallet_id();
    let key_a = wallet_key(&wallet_a);
    let file_a = dirs.log.join(key_hex(&key_a));
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_RECORD,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
            DAY,
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(file_a.exists());

    assert_eq!(wallet_call(17, [&[]; 8]).code, OK);
    assert_eq!(wallet_call(18, [&[]; 8]).code, OK);
    let session_b = add_wallet_and_open(&root, b"444444", 1, 4_000);
    let wallet_b = current_wallet_id();
    assert_ne!(wallet_a, wallet_b);
    let key_b = wallet_key(&wallet_b);
    let file_b = dirs.log.join(key_hex(&key_b));
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_RECORD,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
            DAY,
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(file_b.exists());
    assert_eq!(
        read_rows(&session_b, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::Created as u8, DAY, 1)]
    );

    lock_wallet();
    assert_eq!(unlock_wallet(&root, b"012345", 5_000).0, OK);
    assert_eq!(current_wallet_id(), wallet_a);
    let token = stage_removal(&root, b"012345", 6_000);
    let commit = wallet_call(
        VAULT_WALLET_COMMAND_COMMIT,
        [&[], &[], &[], &[], &[], &[], &token, &[]],
    );
    assert_eq!(commit.code, OK);
    assert_eq!(commit.extra.as_slice(), &[COMMITTED_CHANGED]);
    assert_eq!(
        wallet_call(4, [&[], &[], &[], &[], &[], &[], &token, &[]]).code,
        OK
    );
    assert!(!file_a.exists(), "removed wallet A log is deleted");
    assert!(file_b.exists(), "wallet B log is untouched by deleting A");

    lock_wallet();
    assert_eq!(unlock_wallet(&root, b"444444", 7_000).0, OK);
    assert_eq!(current_wallet_id(), wallet_b);
    let session_b = current_session();
    assert_eq!(
        read_rows(&session_b, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::Created as u8, DAY, 1)],
        "wallet B log remains readable after deleting wallet A"
    );
}

#[test]
fn delete_waits_for_a_running_log_write_and_keeps_the_fence() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (root, _session) = setup_store_and_open_wallet(b"012345", 0);
    let wallet_id = current_wallet_id();
    let log_file = dirs.log.join(key_hex(&wallet_key(&wallet_id)));
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_RECORD,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
            DAY,
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(log_file.exists());
    let token = stage_removal(&root, b"012345", 2_000);
    let commit_token = token.clone();
    // A log write in progress holds LOG_DIR; the delete must wait for it to
    // finish before unlinking the log and writing the removal document.
    let dir_hold = LOG_DIR.lock().unwrap();
    let (done_tx, done_rx) = std::sync::mpsc::channel();
    let (started_tx, started_rx) = std::sync::mpsc::channel();
    let commit = std::thread::spawn(move || {
        started_tx.send(()).unwrap();
        let reply = wallet_call(
            VAULT_WALLET_COMMAND_COMMIT,
            [&[], &[], &[], &[], &[], &[], &token, &[]],
        );
        done_tx.send((reply.code, reply.extra.to_vec())).unwrap();
    });
    started_rx
        .recv_timeout(std::time::Duration::from_secs(5))
        .unwrap();
    assert!(
        done_rx
            .recv_timeout(std::time::Duration::from_millis(150))
            .is_err(),
        "delete must wait for the running log write"
    );
    drop(dir_hold);
    let (code, extra) = done_rx
        .recv_timeout(std::time::Duration::from_secs(5))
        .unwrap();
    commit.join().unwrap();
    assert_eq!(code, OK);
    assert_eq!(extra.as_slice(), &[COMMITTED_CHANGED]);
    assert!(!log_file.exists());
    assert!(
        LOG_STATE
            .lock()
            .unwrap()
            .retired
            .contains(&wallet_key(&wallet_id))
    );
    assert_eq!(
        wallet_call(4, [&[], &[], &[], &[], &[], &[], &commit_token, &[]]).code,
        OK
    );
}

#[test]
fn failed_commit_releases_fence_on_proved_non_change_paths() {
    let _guard = crate::global_c_abi_test_guard();
    for case in [
        "ack_after_failed_commit",
        "second_commit_after_failed_commit",
    ] {
        crate::storage::reset_for_test();
        let dirs = TestDirs::new();
        dirs.install_all();
        let (root, _session) = setup_store_and_open_wallet(b"012345", 0);
        let wallet_id = current_wallet_id();
        let key = wallet_key(&wallet_id);
        let log_file = dirs.log.join(key_hex(&key));
        assert_eq!(
            vault_security_event(
                VAULT_SECURITY_EVENT_RECORD,
                VAULT_FACT_FOREGROUND,
                u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
                DAY,
            )
            .flags,
            VAULT_SECURITY_FLAG_LOG_FLUSH
        );
        assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
        assert!(log_file.exists());
        let token = stage_removal(&root, b"012345", 2_000);
        // Counter write succeeds, then the removal document write fails before
        // rename; the staged owner still holds its retired log wallet.
        arm_fault_after(FaultStage::BeforeRename, 1, || {
            Err(io::Error::other("pre-doc-rename"))
        });
        let first = wallet_call(
            VAULT_WALLET_COMMAND_COMMIT,
            [&[], &[], &[], &[], &[], &[], &token, &[]],
        );
        clear_fault();
        assert_eq!(first.code, STORAGE);
        assert_eq!(first.extra.as_slice(), &[UNCHANGED]);
        assert!(LOG_STATE.lock().unwrap().retired.contains(&key));
        assert_eq!(
            read_rows(&_session, DAY, VAULT_FACT_FOREGROUND),
            Err(VaultNativeStatus::ViewingStale)
        );
        match case {
            "ack_after_failed_commit" => {
                let ack = wallet_call(4, [&[], &[], &[], &[], &[], &[], &token, &[]]);
                assert_ne!(ack.code, OK);
                assert!(
                    !LOG_STATE.lock().unwrap().retired.contains(&key),
                    "ACK after failed commit must release the proved non-change fence"
                );
            }
            "second_commit_after_failed_commit" => {
                crate::viewing_api::wallet_selection::request_lock_for_test();
                let second = wallet_call(
                    VAULT_WALLET_COMMAND_COMMIT,
                    [&[], &[], &[], &[], &[], &[], &token, &[]],
                );
                assert_eq!(second.code, STALE);
                assert_eq!(second.extra.as_slice(), &[UNCHANGED]);
                assert!(
                    !LOG_STATE.lock().unwrap().retired.contains(&key),
                    "a second commit that proves no change must release the fence"
                );
            }
            _ => unreachable!(),
        }
    }
}

#[test]
fn lock_between_failed_commit_and_cancel_keeps_release_proof() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (root, _session) = setup_store_and_open_wallet(b"012345", 0);
    let wallet_id = current_wallet_id();
    let key = wallet_key(&wallet_id);
    let log_file = dirs.log.join(key_hex(&key));
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_RECORD,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
            DAY,
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(log_file.exists());
    let token = stage_removal(&root, b"012345", 2_000);
    arm_fault_after(FaultStage::BeforeRename, 1, || {
        Err(io::Error::other("pre-doc-rename"))
    });
    let failed = wallet_call(
        VAULT_WALLET_COMMAND_COMMIT,
        [&[], &[], &[], &[], &[], &[], &token, &[]],
    );
    clear_fault();
    assert_eq!(failed.code, STORAGE);
    assert_eq!(failed.extra.as_slice(), &[UNCHANGED]);
    assert!(!log_file.exists());
    assert!(LOG_STATE.lock().unwrap().retired.contains(&key));
    // Lock while the failed staged owner still holds the retired wallet.
    lock_wallet();
    assert!(LOG_STATE.lock().unwrap().retired.contains(&key));
    let cancel = wallet_call(10, [&[], &[], &[], &[], &[], &[], &token, &[]]);
    assert_eq!(cancel.code, OK);
    assert_eq!(cancel.extra.as_slice(), &[UNCHANGED]);
    assert!(
        !LOG_STATE.lock().unwrap().retired.contains(&key),
        "cancel after Lock must release the unchanged-document fence"
    );
}

#[test]
fn expiry_between_failed_commit_and_cancel_keeps_release_proof() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install_all();
    let (root, _session) = setup_store_and_open_wallet(b"012345", 0);
    let wallet_id = current_wallet_id();
    let key = wallet_key(&wallet_id);
    let log_file = dirs.log.join(key_hex(&key));
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_RECORD,
            VAULT_FACT_FOREGROUND,
            u64::from(VAULT_SECURITY_SOURCE_SETUP_CREATED),
            DAY,
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(log_file.exists());
    let token = stage_removal(&root, b"012345", 2_000);
    arm_fault_after(FaultStage::BeforeRename, 1, || {
        Err(io::Error::other("pre-doc-rename"))
    });
    let failed = wallet_call(
        VAULT_WALLET_COMMAND_COMMIT,
        [&[], &[], &[], &[], &[], &[], &token, &[]],
    );
    clear_fault();
    assert_eq!(failed.code, STORAGE);
    assert_eq!(failed.extra.as_slice(), &[UNCHANGED]);
    assert!(!log_file.exists());
    assert!(LOG_STATE.lock().unwrap().retired.contains(&key));
    let before = crate::storage::with_wallet(|files| {
        Ok(files.document()?.map(|document| document.to_vec()))
    })
    .unwrap();
    crate::wallet_api::mark_entry_deadline_expired_for_test();
    let cancel = wallet_call(10, [&[], &[], &[], &[], &[], &[], &token, &[]]);
    assert_eq!(cancel.code, OK);
    assert_eq!(cancel.extra.as_slice(), &[UNCHANGED]);
    assert!(
        !LOG_STATE.lock().unwrap().retired.contains(&key),
        "expiry after a failed commit must release the proved unchanged fence"
    );
    assert_eq!(
        crate::storage::with_wallet(|files| {
            Ok(files.document()?.map(|document| document.to_vec()))
        })
        .unwrap(),
        before
    );
}

#[test]
fn temporary_log_files_are_cleaned_at_install_and_retire() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    fs::create_dir_all(&dirs.log).unwrap();
    fs::set_permissions(&dirs.log, fs::Permissions::from_mode(0o700)).unwrap();
    let install_legacy = dirs.log.join(format!(".{}.tmp", "a".repeat(64)));
    let install_staged = dirs
        .log
        .join(format!(".{}.{}.tmp", "b".repeat(64), "c".repeat(16)));
    let unrelated = dirs.log.join("keep-me");
    fs::write(&install_legacy, b"legacy").unwrap();
    fs::write(&install_staged, b"staged").unwrap();
    fs::write(&unrelated, b"keep").unwrap();
    dirs.install(VAULT_STORAGE_AREA_VAULT, &dirs.vault, None);
    dirs.install(VAULT_STORAGE_AREA_SECURITY_LOG, &dirs.log, None);
    dirs.install(VAULT_STORAGE_AREA_POLICY, &dirs.policy, None);
    assert!(!install_legacy.exists());
    assert!(!install_staged.exists());
    assert!(unrelated.exists());

    let (root, _session) = setup_store_and_open_wallet(b"012345", 0);
    let wallet_id = current_wallet_id();
    let hex_key = key_hex(&wallet_key(&wallet_id));
    let retire_staged = dirs.log.join(format!(".{hex_key}.0123456789abcdef.tmp"));
    fs::write(&retire_staged, b"staged").unwrap();
    fs::set_permissions(&retire_staged, fs::Permissions::from_mode(0o600)).unwrap();
    let token = stage_removal(&root, b"012345", 2_000);
    let commit = wallet_call(
        VAULT_WALLET_COMMAND_COMMIT,
        [&[], &[], &[], &[], &[], &[], &token, &[]],
    );
    assert_eq!(commit.code, OK);
    assert_eq!(commit.extra.as_slice(), &[COMMITTED_CHANGED]);
    assert!(!retire_staged.exists());
    assert_eq!(
        wallet_call(4, [&[], &[], &[], &[], &[], &[], &token, &[]]).code,
        OK
    );
}

#[derive(Default)]
struct ProtectionProbe {
    apply_fail: bool,
    verify_fail: bool,
    apply_calls: usize,
    verify_calls: usize,
}

unsafe extern "C" fn probe_apply(context: *mut c_void, _path: *const c_char, _dir: u32) -> u32 {
    // SAFETY: tests pass a live `ProtectionProbe` pointer as context.
    let probe = unsafe { &mut *context.cast::<ProtectionProbe>() };
    probe.apply_calls += 1;
    u32::from(probe.apply_fail)
}

unsafe extern "C" fn probe_verify(context: *mut c_void, _path: *const c_char, _dir: u32) -> u32 {
    // SAFETY: tests pass a live `ProtectionProbe` pointer as context.
    let probe = unsafe { &mut *context.cast::<ProtectionProbe>() };
    probe.verify_calls += 1;
    u32::from(probe.verify_fail)
}

#[test]
fn file_attacks_tampering_and_protection_callbacks_fail_closed() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    let mut probe = Box::new(ProtectionProbe::default());
    let protection = VaultStorageProtection {
        context: (&mut *probe as *mut ProtectionProbe).cast::<c_void>(),
        apply: Some(probe_apply),
        verify: Some(probe_verify),
    };
    dirs.install(VAULT_STORAGE_AREA_VAULT, &dirs.vault, None);
    dirs.install(
        VAULT_STORAGE_AREA_SECURITY_LOG,
        &dirs.log,
        Some(&protection),
    );
    dirs.install(VAULT_STORAGE_AREA_POLICY, &dirs.policy, None);

    let (_root, session) = setup_store_and_open_wallet(b"012345", 0);
    let key_name = key_hex(&wallet_key(&current_wallet_id()));
    let path = dirs.log.join(&key_name);

    // Apply failure prevents write and restores FailedUnlock count.
    probe.apply_fail = true;
    note_cleared_failures(4);
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_FLUSH_PENDING,
            VAULT_FACT_FOREGROUND,
            0,
            DAY
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(!path.exists());
    assert_eq!(waiting_failures_for_test(), 4);
    probe.apply_fail = false;

    // Post-rename verify failure counts as landed (does not restore FailedUnlock).
    probe.verify_fail = true;
    assert_eq!(
        vault_security_event(
            VAULT_SECURITY_EVENT_FLUSH_PENDING,
            VAULT_FACT_FOREGROUND,
            0,
            DAY
        )
        .flags,
        VAULT_SECURITY_FLAG_LOG_FLUSH
    );
    assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
    assert!(path.exists());
    assert_eq!(waiting_failures_for_test(), 0);
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::Unavailable)
    );
    probe.verify_fail = false;
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND).unwrap(),
        vec![(ActivityKind::FailedUnlock as u8, DAY, 4)]
    );

    // 1-bit ciphertext tamper -> Unavailable, never empty.
    let mut bytes = fs::read(&path).unwrap();
    assert_eq!(bytes.len(), security_log_sealed_bytes());
    bytes[25] ^= 1;
    fs::write(&path, &bytes).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::Unavailable)
    );

    // Wrong size -> Unavailable.
    fs::write(&path, [1_u8; 3]).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::Unavailable)
    );

    // Bad mode (0640) -> Unavailable.
    fs::write(&path, &bytes).unwrap();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o640)).unwrap();
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::Unavailable)
    );

    // Symlink -> Unavailable.
    fs::remove_file(&path).unwrap();
    let outside = dirs.root.join("outside");
    fs::write(&outside, vec![0_u8; security_log_sealed_bytes()]).unwrap();
    fs::set_permissions(&outside, fs::Permissions::from_mode(0o600)).unwrap();
    symlink(&outside, &path).unwrap();
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::Unavailable)
    );

    // Hardlink -> Unavailable.
    fs::remove_file(&path).unwrap();
    fs::hard_link(&outside, &path).unwrap();
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::Unavailable)
    );

    // FIFO -> Unavailable.
    fs::remove_file(&path).unwrap();
    let fifo = CString::new(path.as_os_str().as_bytes()).unwrap();
    // SAFETY: `fifo` is a live NUL-terminated path in the test directory.
    assert_eq!(unsafe { libc::mkfifo(fifo.as_ptr(), 0o600) }, 0);
    assert_eq!(
        read_rows(&session, DAY, VAULT_FACT_FOREGROUND),
        Err(VaultNativeStatus::Unavailable)
    );

    // Reset before dropping `probe` so no dangling callback context remains.
    crate::storage::reset_for_test();
}

#[test]
fn retired_log_commands_are_invalid_and_uninstalled_delete_fails_closed() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let dirs = TestDirs::new();
    dirs.install(VAULT_STORAGE_AREA_VAULT, &dirs.vault, None);
    dirs.install(VAULT_STORAGE_AREA_POLICY, &dirs.policy, None);
    let (root, session) = setup_store_and_open_wallet(b"012345", 0);
    let wallet_id = current_wallet_id();
    for command in [25, 28, 29, 30, 31, 32] {
        assert_eq!(
            wallet_call(command, [&[][..]; 8]).code,
            INVALID,
            "retired command {command}"
        );
    }

    // ACK carries no cleared-failure extra byte; the count lives in Rust memory.
    lock_wallet();
    for i in 105..108 {
        assert_eq!(unlock_wallet(&root, b"999999", 2_100 + i).0, MISMATCH);
    }
    let (code, extra) = unlock_wallet(&root, b"012345", 3_000);
    assert_eq!(code, OK);
    assert!(extra.is_empty());
    assert_eq!(waiting_failures_for_test(), 3);

    let before = crate::storage::with_wallet(|files| {
        Ok(files.document()?.map(|document| document.to_vec()))
    })
    .unwrap();
    assert!(before.is_some());
    let token = stage_removal(&root, b"012345", 4_000);
    let committed = wallet_call(
        VAULT_WALLET_COMMAND_COMMIT,
        [&[], &[], &[], &[], &[], &[], &token, &[]],
    );
    assert_eq!(committed.code, STORAGE);
    assert_eq!(committed.extra.as_slice(), &[UNCHANGED]);
    let after = crate::storage::with_wallet(|files| {
        Ok(files.document()?.map(|document| document.to_vec()))
    })
    .unwrap();
    assert_eq!(before, after, "uninstalled log must refuse deletion");
    let cancelled = wallet_call(10, [&[], &[], &[], &[], &[], &[], &token, &[]]);
    assert_eq!(cancelled.code, OK);
    assert_eq!(cancelled.extra.as_slice(), &[UNCHANGED]);
    assert!(!dirs.log.exists());
    let _ = session;
    let _ = wallet_id;
    crate::storage::reset_for_test();
}

#[test]
fn poisoned_log_dir_or_state_refuses_delete_before_document_mutation() {
    let _guard = crate::global_c_abi_test_guard();
    for poison in ["dir", "state"] {
        crate::storage::reset_for_test();
        let dirs = TestDirs::new();
        dirs.install_all();
        let (root, _session) = setup_store_and_open_wallet(b"012345", 0);
        let before = crate::storage::with_wallet(|files| {
            Ok(files.document()?.map(|document| document.to_vec()))
        })
        .unwrap();
        assert!(before.is_some());
        let token = stage_removal(&root, b"012345", 4_000);
        let poisoned = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            if poison == "dir" {
                let _guard = LOG_DIR.lock().unwrap();
                panic!("poison log dir");
            } else {
                let _guard = LOG_STATE.lock().unwrap();
                panic!("poison log state");
            }
        }));
        assert!(poisoned.is_err());
        let refused = wallet_call(
            VAULT_WALLET_COMMAND_COMMIT,
            [&[], &[], &[], &[], &[], &[], &token, &[]],
        );
        assert_eq!(refused.code, STORAGE, "poison {poison}");
        assert_eq!(refused.extra.as_slice(), &[UNCHANGED], "poison {poison}");
        let unchanged = crate::storage::with_wallet(|files| {
            Ok(files.document()?.map(|document| document.to_vec()))
        })
        .unwrap();
        assert_eq!(
            before, unchanged,
            "poisoned log {poison} must refuse deletion"
        );
        let cancelled = wallet_call(10, [&[], &[], &[], &[], &[], &[], &token, &[]]);
        assert_eq!(cancelled.code, OK, "poison {poison}");
        assert_eq!(
            cancelled.extra.as_slice(),
            &[UNCHANGED],
            "poison {poison} cancellation proves unchanged"
        );
        lock_wallet();
        crate::storage::reset_for_test();
    }
}

fn record_fixture_json() -> String {
    let sources: [(&str, u32); 9] = [
        ("setupCreated", VAULT_SECURITY_SOURCE_SETUP_CREATED),
        ("setupRestored", VAULT_SECURITY_SOURCE_SETUP_RESTORED),
        ("roundResponse", VAULT_SECURITY_SOURCE_ROUND_RESPONSE),
        ("passcodeChanged", VAULT_SECURITY_SOURCE_PASSCODE_CHANGED),
        (
            "biometricsConfigured",
            VAULT_SECURITY_SOURCE_BIOMETRICS_CONFIGURED,
        ),
        (
            "signingSettingsConfigured",
            VAULT_SECURITY_SOURCE_SIGNING_SETTINGS_CONFIGURED,
        ),
        ("phrasePublished", VAULT_SECURITY_SOURCE_PHRASE_PUBLISHED),
        ("network", VAULT_SECURITY_SOURCE_NETWORK),
        ("ignored", VAULT_SECURITY_SOURCE_IGNORED),
    ];
    let events: [(&str, u32); 5] = [
        ("begin", VAULT_SECURITY_EVENT_BEGIN),
        ("end", VAULT_SECURITY_EVENT_END),
        ("cancel", VAULT_SECURITY_EVENT_CANCEL),
        ("record", VAULT_SECURITY_EVENT_RECORD),
        ("flushPending", VAULT_SECURITY_EVENT_FLUSH_PENDING),
    ];
    let facts_table: [(&str, u32); 2] = [
        ("foreground", VAULT_FACT_FOREGROUND),
        ("cleanupFault", VAULT_FACT_CLEANUP_FAULT),
    ];
    let table = |rows: &[(&str, u32)]| {
        let items: Vec<_> = rows.iter().map(|(k, v)| format!("\"{k}\": {v}")).collect();
        format!("{{{}}}", items.join(", "))
    };

    let mut cases = Vec::new();
    let fact_matrix = [
        VAULT_FACT_FOREGROUND,
        0,
        VAULT_FACT_FOREGROUND | VAULT_FACT_CLEANUP_FAULT,
    ];
    for context in ["base", "hidden", "locked"] {
        for &(source_name, source_code) in &sources {
            for &facts in &fact_matrix {
                let _ = wallet_call(6, [&[]; 8]);
                crate::storage::reset_for_test();
                let dirs = TestDirs::new();
                dirs.install_all();
                let (root, session) = setup_store_and_open_wallet(b"012345", 0);
                if context == "hidden" {
                    open_hidden(b"fixture-extra", 0);
                } else if context == "locked" {
                    lock_wallet();
                }

                let mut active_session = session;
                let res = match source_code {
                    VAULT_SECURITY_SOURCE_SETUP_CREATED | VAULT_SECURITY_SOURCE_SETUP_RESTORED => {
                        vault_security_event(
                            VAULT_SECURITY_EVENT_RECORD,
                            facts,
                            u64::from(source_code),
                            DAY,
                        )
                    }
                    VAULT_SECURITY_SOURCE_NETWORK | VAULT_SECURITY_SOURCE_IGNORED => {
                        signal(source_code, &session, DAY, facts)
                    }
                    _ => {
                        let begun = vault_security_event(
                            VAULT_SECURITY_EVENT_BEGIN,
                            facts,
                            u64::from(source_code),
                            0,
                        );
                        if source_code == VAULT_SECURITY_SOURCE_PASSCODE_CHANGED
                            && context == "base"
                            && begun.ticket != 0
                        {
                            active_session = change_passcode(&root, b"012345", b"654321", 2_000);
                        }
                        vault_security_event(VAULT_SECURITY_EVENT_END, facts, begun.ticket, DAY)
                    }
                };
                let flushed = res.flags & VAULT_SECURITY_FLAG_LOG_FLUSH != 0;
                assert_eq!(vault_security_log_flush(), VaultNativeStatus::Ok);
                let recorded_kind: Option<u8> = if context == "locked" {
                    None
                } else {
                    read_rows(&active_session, DAY, VAULT_FACT_FOREGROUND)
                        .ok()
                        .and_then(|rows| rows.first().map(|row| row.0))
                };
                let kind_json = recorded_kind.map_or("null".to_owned(), |k| k.to_string());
                cases.push(format!(
                    "    {{\"context\": \"{context}\", \"source\": \"{source_name}\", \"facts\": {facts}, \"status\": {}, \"flush\": {flushed}, \"recorded\": {}, \"kind\": {kind_json}}}",
                    res.status as u32,
                    recorded_kind.is_some(),
                ));
            }
        }
    }

    format!(
        "{{\n  \"version\": 1,\n  \"events\": {},\n  \"sources\": {},\n  \"facts\": {},\n  \"cases\": [\n{}\n  ]\n}}\n",
        table(&events),
        table(&sources),
        table(&facts_table),
        cases.join(",\n"),
    )
}

#[test]
fn security_log_v1_fixture_matches_rust_owner() {
    let _guard = crate::global_c_abi_test_guard();
    let generated = record_fixture_json();
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join(FIXTURE);
    if std::env::var_os("VAULT_WRITE_ADAPTER_CONTRACTS").is_some() {
        fs::write(&path, &generated).unwrap();
    }
    let committed = fs::read_to_string(&path).unwrap_or_else(|_| {
        panic!(
            "missing {}; run with VAULT_WRITE_ADAPTER_CONTRACTS=1",
            path.display()
        )
    });
    assert_eq!(
        committed, generated,
        "fixtures/app/security_log_v1.json drifted from Rust security log owner"
    );
}
