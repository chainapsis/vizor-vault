use super::*;
use crate::storage::{
    files::{FaultStage, arm_fault, arm_fault_after},
    with_wallet,
};
use std::{
    fs, io,
    os::unix::fs::{MetadataExt, PermissionsExt, symlink},
    path::PathBuf,
};
use zeroize::Zeroizing;

struct Fixture {
    root: PathBuf,
    directory: PathBuf,
}

impl Fixture {
    fn new() -> Self {
        Self::with_protection(std::ptr::null())
    }

    fn with_protection(protection: *const crate::storage::VaultStorageProtection) -> Self {
        let mut nonce = [0u8; 16];
        getrandom::fill(&mut nonce).unwrap();
        let root = std::env::temp_dir().join(format!("vault-wallet-flow-{}", hex::encode(nonce)));
        fs::create_dir_all(&root).unwrap();
        let directory = root.join("vault-root-v1");
        crate::storage::reset_for_test();
        use std::os::unix::ffi::OsStrExt;
        let path = directory.as_os_str().as_bytes().to_vec();
        // SAFETY: path is live; a supplied protection descriptor outlives install.
        let status = unsafe {
            crate::vault_storage_install(
                crate::storage::VAULT_STORAGE_AREA_VAULT,
                path.as_ptr(),
                path.len(),
                protection,
            )
        };
        assert_eq!(status, crate::native_api::VaultNativeStatus::Ok);
        Self { root, directory }
    }

    fn reopen(&mut self) {
        crate::storage::reset_for_test();
        use std::os::unix::ffi::OsStrExt;
        let path = self.directory.as_os_str().as_bytes().to_vec();
        // SAFETY: path is live; the test keeps the same directory across a store reopen.
        let status = unsafe {
            crate::vault_storage_install(
                crate::storage::VAULT_STORAGE_AREA_VAULT,
                path.as_ptr(),
                path.len(),
                std::ptr::null(),
            )
        };
        assert_eq!(status, crate::native_api::VaultNativeStatus::Ok);
    }

    fn path(&self, name: &str) -> PathBuf {
        self.directory.join(name)
    }

    fn store(&self, name: &str, bytes: &[u8]) {
        let path = self.directory.join(name);
        fs::write(&path, bytes).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
    }

    fn read(&self, name: &str) -> Option<Vec<u8>> {
        fs::read(self.path(name)).ok()
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        crate::storage::reset_for_test();
        let _ = fs::remove_dir_all(&self.root);
    }
}

struct Reply {
    code: u32,
    wait: u64,
    token: Vec<u8>,
    counter: Vec<u8>,
    doc: Vec<u8>,
    extra: Zeroizing<Vec<u8>>,
}

fn call(command: u32, fields: [&[u8]; 8]) -> Reply {
    let mut input = Zeroizing::new(Vec::new());
    for field in fields {
        input.extend_from_slice(&(field.len() as u32).to_be_bytes());
        input.extend_from_slice(field);
    }
    // SAFETY: The owned immutable bounded input stays live until the ABI returns.
    let result = unsafe { crate::vault_wallet_call(command, input.as_ptr(), input.len()) };
    assert_eq!(result.status, crate::native_api::VaultNativeStatus::Ok);
    // SAFETY: The successful ABI result owns this allocation until paired free.
    let bytes = Zeroizing::new(unsafe {
        std::slice::from_raw_parts(result.response.data, result.response.len).to_vec()
    });
    // SAFETY: This exact successful allocation is freed once.
    unsafe { crate::vault_mobile_free(result.response) };
    let code = u32::from_be_bytes(bytes[..4].try_into().unwrap());
    let token = bytes[12..44].to_vec();
    let mut cursor = 44;
    let mut next = || {
        let n = u32::from_be_bytes(bytes[cursor..cursor + 4].try_into().unwrap()) as usize;
        cursor += 4;
        let value = bytes[cursor..cursor + n].to_vec();
        cursor += n;
        value
    };
    Reply {
        code,
        wait: u64::from_be_bytes(bytes[4..12].try_into().unwrap()),
        token,
        counter: next(),
        doc: next(),
        extra: Zeroizing::new(next()),
    }
}

fn clock() -> [u8; 24] {
    let mut bytes = [0; 24];
    bytes[..16].fill(1);
    bytes
}

fn material() -> Zeroizing<[u8; 80]> {
    let mut words = [0; 24];
    words[23] = 102;
    vizor_vault_store::native_vault::VaultDraft::restore_for_network(
        &words,
        vizor_vault_protocol::NetworkId::Mainnet,
    )
    .unwrap()
    .complete_restore()
    .unwrap()
    .protected_payload()
    .unwrap()
}

fn bootstrap(f: &Fixture) -> (Vec<u8>, Vec<u8>) {
    assert_eq!(call(6, [&[]; 8]).code, 0);
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).doc;
    assert_eq!(f.read("wallets.bin"), Some(empty.clone()));
    assert_eq!(f.read("root.prepare"), None);
    (root, empty)
}

fn commit(token: &[u8]) -> Reply {
    call(33, [&[], &[], &[], &[], &[], &[], token, &[]])
}

fn ack(token: &[u8]) -> Reply {
    call(4, [&[], &[], &[], &[], &[], &[], token, &[]])
}

fn cancel(token: &[u8]) -> Reply {
    call(10, [&[], &[], &[], &[], &[], &[], token, &[]])
}

fn reserve(root: &[u8]) -> Reply {
    let now = clock();
    call(
        2,
        [
            root,
            &[],
            &[],
            &[],
            &[],
            &now,
            &[],
            &[crate::wallet_api::ENTRY_ADD],
        ],
    )
}

fn probe(root: &[u8], reserved: &Reply) -> Reply {
    let now = clock();
    call(
        3,
        [
            root,
            &[],
            &[],
            b"012345",
            material().as_slice(),
            &now,
            &reserved.token,
            &[],
        ],
    )
}

fn finish_add(root: &[u8], empty: &[u8], prepared: &Reply, committed: &Reply) -> Reply {
    call(
        9,
        [
            root,
            empty,
            &prepared.counter,
            &[],
            material().as_slice(),
            &[],
            &committed.token,
            &[],
        ],
    )
}

fn positive_token(token: &[u8]) -> bool {
    token.len() == 32 && token.iter().any(|byte| *byte != 0)
}

fn settlement(reply: &Reply) -> u8 {
    assert_eq!(reply.extra.len(), 1);
    reply.extra[0]
}

fn restored_counter_state(root: &[u8], bytes: Option<&[u8]>) -> (u32, u64) {
    let root = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(root).unwrap();
    let now = vizor_vault_store::multi_wallet::Clock {
        boot: [1; 16],
        milliseconds: 0,
    };
    let budget =
        vizor_vault_store::multi_wallet::AttemptBudget::restore(&root, bytes, true, now).unwrap();
    (budget.failures(), budget.remaining_delay_ms())
}

fn max_delay_counter(root: &[u8]) -> Vec<u8> {
    let root = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(root).unwrap();
    let now = vizor_vault_store::multi_wallet::Clock {
        boot: [1; 16],
        milliseconds: 0,
    };
    let budget =
        vizor_vault_store::multi_wallet::AttemptBudget::restore(&root, None, true, now).unwrap();
    assert_eq!(
        budget.remaining_delay_ms(),
        vizor_vault_store::multi_wallet::FAILURE_DECAY_MS
    );
    budget.seal(&root).unwrap()
}

fn reserve_unlock(root: &[u8]) -> Reply {
    let now = clock();
    call(
        2,
        [
            root,
            &[],
            &[],
            &[],
            &[],
            &now,
            &[],
            &[crate::wallet_api::ENTRY_UNLOCK],
        ],
    )
}

fn probe_pin(root: &[u8], token: &[u8], pin: &[u8]) -> Reply {
    let now = clock();
    call(3, [root, &[], &[], pin, &[], &now, token, &[]])
}

fn establish_reset_and_one_failure(root: &[u8]) -> Vec<u8> {
    // A successful unlock consumes the once-per-hour history reset.
    let reserved = reserve_unlock(root);
    assert_eq!(reserved.code, crate::wallet_api::OK);
    let prepared = probe_pin(root, &reserved.token, b"012345");
    assert_eq!(prepared.code, crate::wallet_api::PENDING);
    assert_eq!(cancel(&prepared.token).code, crate::wallet_api::OK);
    // One wrong submission is then durably charged and survives later refunds.
    let reserved = reserve_unlock(root);
    assert_eq!(reserved.code, crate::wallet_api::OK);
    let wrong = probe_pin(root, &reserved.token, b"000000");
    assert_eq!(wrong.code, crate::wallet_api::PENDING);
    let committed = commit(&wrong.token);
    assert_eq!(committed.code, crate::wallet_api::OK);
    assert_eq!(settlement(&committed), crate::wallet_api::UNCHANGED);
    assert_eq!(cancel(&wrong.token).code, crate::wallet_api::OK);
    let counter = crate::storage::with_wallet(|files| files.counter())
        .unwrap()
        .unwrap()
        .to_vec();
    assert!(restored_counter_state(root, Some(counter.as_slice())).0 > 0);
    counter
}

fn arm_counter_fault(stage: FaultStage, bad_readback: bool, path: PathBuf) {
    if bad_readback {
        arm_fault(FaultStage::AfterRename, move || {
            fs::write(&path, vec![0u8; COUNTER_BYTES])
        });
    } else {
        arm_fault(stage, || Err(io::Error::other("injected counter stage")));
    }
}

fn prepare_staged(root: &[u8], empty: &[u8]) -> (Reply, Reply, Reply, Reply) {
    let reserved = reserve(root);
    assert_eq!(reserved.code, crate::wallet_api::OK);
    let prepared = probe(root, &reserved);
    assert_eq!(prepared.code, crate::wallet_api::PENDING);
    assert_eq!(commit(&prepared.token).code, crate::wallet_api::OK);
    let committed = ack(&prepared.token);
    assert_eq!(committed.code, crate::wallet_api::OK);
    let staged = finish_add(root, empty, &prepared, &committed);
    assert_eq!(staged.code, crate::wallet_api::PENDING);
    (reserved, prepared, committed, staged)
}

fn occupy(_f: &Fixture, root: &[u8], empty: &[u8]) {
    let (_reserved, _prepared, _committed, staged) = prepare_staged(root, empty);
    assert_eq!(commit(&staged.token).code, crate::wallet_api::OK);
    assert_eq!(ack(&staged.token).code, crate::wallet_api::OK);
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
}

fn occupied_with_unusable_counter(attack: &str) -> (Fixture, Vec<u8>, PathBuf, Vec<u8>) {
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    occupy(&f, &root, &empty);
    let counter_path = f.path("attempts.bin");
    let original = f.read("attempts.bin").unwrap();
    let outside = f.root.join(format!("outside-{attack}"));
    match attack {
        "short" => fs::write(&counter_path, &original[..17]).unwrap(),
        "mode" => fs::set_permissions(&counter_path, fs::Permissions::from_mode(0o644)).unwrap(),
        "hard-link" => fs::hard_link(&counter_path, &outside).unwrap(),
        "symlink" => {
            fs::write(&outside, &original).unwrap();
            fs::set_permissions(&outside, fs::Permissions::from_mode(0o600)).unwrap();
            fs::remove_file(&counter_path).unwrap();
            symlink(&outside, &counter_path).unwrap();
        }
        "fifo" => {
            fs::remove_file(&counter_path).unwrap();
            let path = std::ffi::CString::new(counter_path.to_str().unwrap()).unwrap();
            // SAFETY: path is live, NUL terminated and inside the fixture directory.
            assert_eq!(unsafe { libc::mkfifo(path.as_ptr(), 0o600) }, 0);
        }
        _ => unreachable!(),
    }
    (f, root, outside, original)
}

#[test]
fn reserve_commit_ack_success_persists_counter_and_document() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    // Old field contract is rejected only when document/counter are supplied.
    let rejected = call(
        2,
        [
            &root,
            &empty,
            &[],
            &[],
            &[],
            &clock(),
            &[],
            &[crate::wallet_api::ENTRY_ADD],
        ],
    );
    assert_eq!(rejected.code, crate::wallet_api::INVALID);
    let reserved = reserve(&root);
    assert_eq!(reserved.code, crate::wallet_api::OK);
    assert!(positive_token(&reserved.token));
    assert_eq!(reserved.counter.len(), COUNTER_BYTES);
    assert_eq!(f.read("attempts.bin"), Some(reserved.counter.clone()));
    let prepared = probe(&root, &reserved);
    assert_eq!(prepared.code, crate::wallet_api::PENDING);
    assert_eq!(prepared.doc, empty);
    let prepared_commit = commit(&prepared.token);
    assert_eq!(prepared_commit.code, crate::wallet_api::OK);
    assert_eq!(settlement(&prepared_commit), crate::wallet_api::UNCHANGED);
    let committed = ack(&prepared.token);
    assert_eq!(committed.code, crate::wallet_api::OK);
    let staged = finish_add(&root, &empty, &prepared, &committed);
    assert_eq!(staged.code, crate::wallet_api::PENDING);
    assert_eq!(staged.doc.len(), DOCUMENT_BYTES);
    let staged_commit = commit(&staged.token);
    assert_eq!(staged_commit.code, crate::wallet_api::OK);
    assert_eq!(
        settlement(&staged_commit),
        crate::wallet_api::COMMITTED_CHANGED
    );
    assert_eq!(f.read("wallets.bin"), Some(staged.doc.clone()));
    assert_eq!(f.read("attempts.bin"), Some(staged.counter.clone()));
    let done = ack(&staged.token);
    assert_eq!(done.code, crate::wallet_api::OK);
    assert!(done.extra.is_empty());
}

#[test]
fn reserve_write_failure_returns_storage_without_a_token() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, _) = bootstrap(&f);
    arm_fault(FaultStage::BeforeRename, || {
        Err(io::Error::other("injected counter write failure"))
    });
    let reserved = reserve(&root);
    assert_eq!(reserved.code, crate::wallet_api::STORAGE);
    assert!(!positive_token(&reserved.token));
    assert_eq!(f.read("attempts.bin"), None);
}

#[test]
fn reserve_readback_failure_returns_storage_without_a_token() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, _) = bootstrap(&f);
    let path = f.path("attempts.bin");
    arm_fault(FaultStage::AfterRename, move || {
        fs::write(&path, vec![0u8; COUNTER_BYTES])
    });
    let reserved = reserve(&root);
    assert_eq!(reserved.code, crate::wallet_api::STORAGE);
    assert!(!positive_token(&reserved.token));
}

#[test]
fn commit_document_write_failure_keeps_original_and_allows_cancel() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    let (_reserved, _prepared, _committed, staged) = prepare_staged(&root, &empty);
    // Skip the counter rename; fail the following document rename before it happens.
    arm_fault_after(FaultStage::BeforeRename, 1, || {
        Err(io::Error::other("injected document write failure"))
    });
    let failed = commit(&staged.token);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    assert_eq!(settlement(&failed), crate::wallet_api::UNCHANGED);
    assert_eq!(f.read("wallets.bin"), Some(empty.clone()));
    assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    let closed = cancel(&staged.token);
    assert_eq!(closed.code, crate::wallet_api::OK);
    assert_eq!(settlement(&closed), crate::wallet_api::UNCHANGED);
    assert_eq!(f.read("wallets.bin"), Some(empty));
}

#[test]
fn commit_document_readback_failure_latches_uncertainty_and_refuses_cancel() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    let (_reserved, _prepared, _committed, staged) = prepare_staged(&root, &empty);
    let path = f.path("wallets.bin");
    arm_fault_after(FaultStage::AfterRename, 1, move || {
        fs::write(&path, vec![0u8; DOCUMENT_BYTES])
    });
    let failed = commit(&staged.token);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    assert_eq!(settlement(&failed), crate::wallet_api::UNCERTAIN);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    let closed = cancel(&staged.token);
    assert_eq!(closed.code, crate::wallet_api::OK);
    assert_eq!(settlement(&closed), crate::wallet_api::UNCERTAIN);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert_ne!(f.read("wallets.bin"), Some(empty));
}

#[test]
fn cancel_at_reserve_probe_and_before_commit_keeps_files_unchanged() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    // Cancel directly after reserve: the counter checkpoint is already durable
    // and is not refunded.
    let reserved = reserve(&root);
    assert_eq!(reserved.code, crate::wallet_api::OK);
    let closed = cancel(&reserved.token);
    assert_eq!(closed.code, crate::wallet_api::OK);
    assert_eq!(settlement(&closed), crate::wallet_api::UNCHANGED);
    assert_eq!(f.read("attempts.bin"), Some(reserved.counter.clone()));
    assert_eq!(f.read("wallets.bin"), Some(empty.clone()));
    // Cancel after probe before commit leaves the document untouched and the
    // prepared owner retirable without a native proof field.
    let reserved = reserve(&root);
    assert_eq!(reserved.code, crate::wallet_api::OK);
    let prepared = probe(&root, &reserved);
    assert_eq!(prepared.code, crate::wallet_api::PENDING);
    let closed = cancel(&prepared.token);
    assert_eq!(closed.code, crate::wallet_api::OK);
    assert_eq!(settlement(&closed), crate::wallet_api::UNCHANGED);
    assert_eq!(f.read("wallets.bin"), Some(empty));
}

#[test]
fn cancel_after_durable_commit_locks_instead_of_forgetting_document_change() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    let (_reserved, _prepared, _committed, staged) = prepare_staged(&root, &empty);
    let committed = commit(&staged.token);
    assert_eq!(committed.code, crate::wallet_api::OK);
    assert_eq!(settlement(&committed), crate::wallet_api::COMMITTED_CHANGED);
    assert_eq!(f.read("wallets.bin"), Some(staged.doc.clone()));
    let closed = cancel(&staged.token);
    assert_eq!(closed.code, crate::wallet_api::OK);
    assert_eq!(settlement(&closed), crate::wallet_api::COMMITTED_CHANGED);
    assert_eq!(f.read("wallets.bin"), Some(staged.doc));
}

#[test]
fn cancel_after_success_remembers_result_and_unknown_handle_is_distinct() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    let (_reserved, _prepared, _committed, staged) = prepare_staged(&root, &empty);
    assert_eq!(commit(&staged.token).code, crate::wallet_api::OK);
    assert_eq!(ack(&staged.token).code, crate::wallet_api::OK);
    let remembered = cancel(&staged.token);
    assert_eq!(remembered.code, crate::wallet_api::OK);
    assert_eq!(
        settlement(&remembered),
        crate::wallet_api::COMMITTED_CHANGED
    );
    let unknown = cancel(&[9u8; 32]);
    assert_eq!(unknown.code, crate::wallet_api::OK);
    assert_eq!(settlement(&unknown), crate::wallet_api::UNKNOWN_HANDLE);
}

#[test]
fn commit_counter_failure_is_unchanged_and_cancel_proves_unchanged() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    let (_reserved, _prepared, _committed, staged) = prepare_staged(&root, &empty);
    arm_fault(FaultStage::BeforeRename, || {
        Err(io::Error::other("injected counter failure"))
    });
    let failed = commit(&staged.token);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    assert_eq!(settlement(&failed), crate::wallet_api::UNCHANGED);
    assert_eq!(f.read("wallets.bin"), Some(empty.clone()));
    assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    let closed = cancel(&staged.token);
    assert_eq!(closed.code, crate::wallet_api::OK);
    assert_eq!(settlement(&closed), crate::wallet_api::UNCHANGED);
    assert_eq!(f.read("wallets.bin"), Some(empty));
}

#[test]
fn lock_retiring_a_durable_commit_remembers_committed_changed_for_cancel() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    let (_reserved, _prepared, _committed, staged) = prepare_staged(&root, &empty);
    let committed = commit(&staged.token);
    assert_eq!(committed.code, crate::wallet_api::OK);
    assert_eq!(settlement(&committed), crate::wallet_api::COMMITTED_CHANGED);
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    let closed = cancel(&staged.token);
    assert_eq!(closed.code, crate::wallet_api::OK);
    assert_eq!(settlement(&closed), crate::wallet_api::COMMITTED_CHANGED);
    assert_eq!(f.read("wallets.bin"), Some(staged.doc));
}

#[test]
fn commit_retry_after_document_failure_accepts_its_staged_counter_once() {
    for counter_fault_after_rename in [false, true] {
        let _guard = crate::global_c_abi_test_guard();
        let f = Fixture::new();
        let (root, empty) = bootstrap(&f);
        let (_reserved, _prepared, _committed, staged) = prepare_staged(&root, &empty);
        let before_commit = f.read("attempts.bin").unwrap();
        if counter_fault_after_rename {
            arm_fault(FaultStage::AfterRename, || {
                Err(io::Error::other("injected counter sync failure"))
            });
        } else {
            arm_fault_after(FaultStage::BeforeRename, 1, || {
                Err(io::Error::other("injected document failure"))
            });
        }
        let failed = commit(&staged.token);
        assert_eq!(failed.code, crate::wallet_api::STORAGE);
        assert_eq!(settlement(&failed), crate::wallet_api::UNCHANGED);
        assert_eq!(f.read("wallets.bin"), Some(empty.clone()));
        if counter_fault_after_rename {
            assert_eq!(f.read("attempts.bin"), Some(staged.counter.clone()));
        } else {
            assert_eq!(f.read("attempts.bin"), Some(before_commit.clone()));
        }
        let retried = commit(&staged.token);
        assert_eq!(retried.code, crate::wallet_api::OK);
        assert_eq!(settlement(&retried), crate::wallet_api::COMMITTED_CHANGED);
        assert_eq!(f.read("wallets.bin"), Some(staged.doc.clone()));
        assert_eq!(f.read("attempts.bin"), Some(staged.counter.clone()));
        assert_eq!(ack(&staged.token).code, crate::wallet_api::OK);
    }
}

#[test]
fn commit_write_stage_matrix_classifies_next_start_and_keeps_counter_forward() {
    for stage in [
        FaultStage::BeforeWrite,
        FaultStage::BeforeRename,
        FaultStage::AfterRename,
        FaultStage::BeforeDirectorySync,
    ] {
        let _guard = crate::global_c_abi_test_guard();
        let mut f = Fixture::new();
        let (root, empty) = bootstrap(&f);
        let (_reserved, _prepared, _committed, staged) = prepare_staged(&root, &empty);
        arm_fault_after(stage, 1, || {
            Err(io::Error::other("injected document failure"))
        });
        let failed = commit(&staged.token);
        assert_eq!(failed.code, crate::wallet_api::STORAGE, "{stage:?}");
        let replaced = matches!(
            stage,
            FaultStage::AfterRename | FaultStage::BeforeDirectorySync
        );
        assert_eq!(
            settlement(&failed),
            if replaced {
                crate::wallet_api::UNCERTAIN
            } else {
                crate::wallet_api::UNCHANGED
            },
            "{stage:?}"
        );
        // The counter is written before the document and never moves back.
        assert_eq!(
            f.read("attempts.bin"),
            Some(staged.counter.clone()),
            "{stage:?}"
        );
        let classified = with_wallet(|files| Ok(files.observe(RootFact::Absent).state)).unwrap();
        assert_eq!(
            classified,
            if replaced {
                OrphanState::Uncertain
            } else {
                OrphanState::DocumentOnly
            },
            "{stage:?}"
        );
        let doc = f.read("wallets.bin");
        if replaced {
            assert_eq!(doc, Some(staged.doc.clone()), "{stage:?}");
            assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
        } else {
            assert_eq!(doc, Some(empty.clone()), "{stage:?}");
            assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
        }
        // Reopen the store as the next start does; the surviving document stays
        // visible as an orphan rather than disappearing with the in-memory latch.
        f.reopen();
        assert_eq!(
            with_wallet(|files| Ok(files.observe(RootFact::Absent).state)).unwrap(),
            OrphanState::DocumentOnly,
            "{stage:?}"
        );
        let stored = with_wallet(|files| files.document_required()).unwrap();
        let opened = vizor_vault_store::multi_wallet::VaultDocument::open(
            &vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&root).unwrap(),
            &stored[..],
        )
        .unwrap();
        assert_eq!(opened.occupied() != 0, replaced, "{stage:?}");
    }
}

#[test]
fn reserve_and_probe_complete_beside_storage_writes_and_lock_under_timeout() {
    use std::sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
        mpsc,
    };
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    occupy(&f, &root, &empty);
    let (entered_tx, entered_rx) = mpsc::channel();
    let (worker_tx, worker_rx) = mpsc::channel();
    let (marker_started_tx, marker_started_rx) = mpsc::channel();
    let (marker_done_tx, marker_done_rx) = mpsc::channel();
    let (lock_started_tx, lock_started_rx) = mpsc::channel();
    let (lock_tx, lock_rx) = mpsc::channel();
    let release = Arc::new(AtomicBool::new(false));
    let worker_release = Arc::clone(&release);
    let worker_root = root.clone();
    let worker = std::thread::spawn(move || {
        arm_fault(FaultStage::BeforeWrite, move || {
            let _ = entered_tx.send(());
            while !worker_release.load(Ordering::SeqCst) {
                std::thread::yield_now();
            }
            Ok(())
        });
        let reserved = reserve_unlock(&worker_root);
        let probe_code = if reserved.code == crate::wallet_api::OK {
            probe_pin(&worker_root, &reserved.token, b"012345").code
        } else {
            reserved.code
        };
        let _ = worker_tx.send((reserved.code, probe_code));
    });
    entered_rx
        .recv_timeout(std::time::Duration::from_secs(5))
        .expect("worker reached the storage callback inside its gate hold");
    let marker = std::thread::spawn(move || {
        let _ = marker_started_tx.send(());
        for round in 0..32u8 {
            let _ = with_wallet(|files| files.test_write_marker(&[round; 64]));
        }
        let _ = marker_done_tx.send(());
    });
    marker_started_rx
        .recv_timeout(std::time::Duration::from_secs(5))
        .expect("storage writer started");
    let lock_thread = std::thread::spawn(move || {
        let _ = lock_started_tx.send(());
        let code = call(6, [&[]; 8]).code;
        let _ = lock_tx.send(code);
    });
    lock_started_rx
        .recv_timeout(std::time::Duration::from_secs(5))
        .expect("lock requester started");
    // Both the storage writer and Lock are now waiting on the worker's held
    // GATE/storage leaf; releasing it forces the overlap deterministically.
    std::thread::sleep(std::time::Duration::from_millis(25));
    release.store(true, Ordering::SeqCst);
    let answer = worker_rx
        .recv_timeout(std::time::Duration::from_secs(5))
        .expect("reserve/probe completed beside storage writes and Lock");
    assert_eq!(answer.0, crate::wallet_api::OK);
    assert!(
        matches!(
            answer.1,
            crate::wallet_api::PENDING | crate::wallet_api::STALE
        ),
        "probe outcome racing with Lock: {}",
        answer.1
    );
    let lock_code = lock_rx
        .recv_timeout(std::time::Duration::from_secs(5))
        .expect("Lock completed without timing out");
    assert!(
        matches!(
            lock_code,
            crate::wallet_api::OK | crate::wallet_api::PENDING
        ),
        "Lock outcome racing with active probe: {lock_code}"
    );
    marker_done_rx
        .recv_timeout(std::time::Duration::from_secs(5))
        .expect("storage writer completed without timing out");
    worker.join().unwrap();
    marker.join().unwrap();
    lock_thread.join().unwrap();
    for _ in 0..64 {
        let settled = call(6, [&[]; 8]);
        if settled.code == crate::wallet_api::OK {
            break;
        }
        assert_eq!(settled.code, crate::wallet_api::PENDING);
    }
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(crate::viewing_api::wallet_selection::begin_action().is_err());
    assert!(f.read("wallet-test-marker").is_some());
}

#[test]
fn reserve_recovers_each_unusable_counter_without_prior_validate() {
    for attack in ["short", "mode", "hard-link", "symlink", "fifo"] {
        let _guard = crate::global_c_abi_test_guard();
        let (f, root, outside, original) = occupied_with_unusable_counter(attack);
        let now = clock();
        // Reserve alone, with no earlier command 8, unlinks the unusable fixed
        // name and returns the maximum-delay checkpoint without a token.
        let delayed = call(
            2,
            [
                &root,
                &[],
                &[],
                &[],
                &[],
                &now,
                &[],
                &[crate::wallet_api::ENTRY_UNLOCK],
            ],
        );
        assert_eq!(delayed.code, crate::wallet_api::DELAYED, "{attack}");
        assert_eq!(
            delayed.wait,
            vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
            "{attack}"
        );
        assert!(delayed.token.iter().all(|byte| *byte == 0), "{attack}");
        assert_eq!(delayed.counter.len(), COUNTER_BYTES, "{attack}");
        assert_eq!(
            f.read("attempts.bin"),
            Some(delayed.counter.clone()),
            "{attack}"
        );
        let meta = fs::symlink_metadata(f.path("attempts.bin")).unwrap();
        assert!(
            meta.is_file() && meta.nlink() == 1 && meta.mode() & 0o777 == 0o600,
            "{attack}"
        );
        if matches!(attack, "hard-link" | "symlink") {
            assert_eq!(
                fs::read(&outside).unwrap(),
                original,
                "{attack}: other entry stays intact"
            );
        }
        let again = call(
            2,
            [
                &root,
                &[],
                &[],
                &[],
                &[],
                &now,
                &[],
                &[crate::wallet_api::ENTRY_UNLOCK],
            ],
        );
        assert_eq!(again.code, crate::wallet_api::DELAYED, "{attack}");
        assert_eq!(
            again.wait,
            vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
            "{attack}"
        );
        assert!(again.token.iter().all(|byte| *byte == 0), "{attack}");
    }
}

#[test]
fn validate_unlinks_each_unusable_counter_without_following_links() {
    for attack in ["short", "mode", "hard-link", "symlink", "fifo"] {
        let _guard = crate::global_c_abi_test_guard();
        let (f, root, outside, original) = occupied_with_unusable_counter(attack);
        let now = clock();
        let validated = call(8, [&root, &[], &[], &[], &[], &now, &[], &[]]);
        assert_eq!(validated.code, crate::wallet_api::OK, "{attack}");
        assert_eq!(f.read("attempts.bin"), None, "{attack}");
        if matches!(attack, "hard-link" | "symlink") {
            assert_eq!(
                fs::read(&outside).unwrap(),
                original,
                "{attack}: other entry stays intact"
            );
        }
        let delayed = call(
            2,
            [
                &root,
                &[],
                &[],
                &[],
                &[],
                &now,
                &[],
                &[crate::wallet_api::ENTRY_UNLOCK],
            ],
        );
        assert_eq!(delayed.code, crate::wallet_api::DELAYED, "{attack}");
        assert_eq!(
            delayed.wait,
            vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
            "{attack}"
        );
        assert!(delayed.token.iter().all(|byte| *byte == 0), "{attack}");
    }
}

#[test]
fn reserve_keeps_the_counter_after_one_transient_read_failure() {
    use std::sync::atomic::{AtomicUsize, Ordering};
    static FAIL_ONCE: AtomicUsize = AtomicUsize::new(0);
    unsafe extern "C" fn apply(
        _: *mut std::ffi::c_void,
        _: *const std::ffi::c_char,
        _: u32,
    ) -> u32 {
        0
    }
    unsafe extern "C" fn verify(
        context: *mut std::ffi::c_void,
        path: *const std::ffi::c_char,
        directory: u32,
    ) -> u32 {
        if directory != 0 {
            return 0;
        }
        // SAFETY: the installed descriptor keeps this live C string valid.
        let Ok(path) = (unsafe { std::ffi::CStr::from_ptr(path) }).to_str() else {
            return 0;
        };
        if path.ends_with("/attempts.bin") {
            // SAFETY: the test passes the address of FAIL_ONCE as context.
            let counter = unsafe { &*(context as *const AtomicUsize) };
            if counter
                .compare_exchange(1, 0, Ordering::SeqCst, Ordering::SeqCst)
                .is_ok()
            {
                return 1;
            }
        }
        0
    }
    let _guard = crate::global_c_abi_test_guard();
    FAIL_ONCE.store(0, Ordering::SeqCst);
    let protection = crate::storage::VaultStorageProtection {
        context: std::ptr::addr_of!(FAIL_ONCE) as *mut std::ffi::c_void,
        apply: Some(apply),
        verify: Some(verify),
    };
    let f = Fixture::with_protection(&protection);
    let (root, empty) = bootstrap(&f);
    occupy(&f, &root, &empty);
    FAIL_ONCE.store(1, Ordering::SeqCst);
    let now = clock();
    let reserved = call(
        2,
        [
            &root,
            &[],
            &[],
            &[],
            &[],
            &now,
            &[],
            &[crate::wallet_api::ENTRY_UNLOCK],
        ],
    );
    assert_eq!(reserved.code, crate::wallet_api::OK);
    assert!(positive_token(&reserved.token));
    assert_eq!(FAIL_ONCE.load(Ordering::SeqCst), 0);
    assert_eq!(f.read("attempts.bin"), Some(reserved.counter));
}

fn wrapped_root_record() -> Vec<u8> {
    let mut bytes = vec![0u8; ROOT_RECORD_BYTES];
    bytes[..8].copy_from_slice(b"VVROOT01");
    bytes[8] = 0;
    bytes[9] = 1;
    bytes[10] = 2;
    for (index, byte) in bytes[11..].iter_mut().enumerate() {
        *byte = (index as u8).wrapping_add(1);
    }
    bytes
}

#[test]
fn observe_and_root_record_commands_report_android_wrapped_states() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    let observe = |fact: u8| call(34, [&[], &[], &[], &[], &[], &[], &[], &[fact]]);
    // Empty, pending journal, wrapped setup interrupted, then root-only.
    {
        let _f = Fixture::new();
        let empty = observe(0);
        assert_eq!(empty.code, crate::wallet_api::OK);
        assert_eq!(empty.extra.as_slice(), &[OrphanState::Absent.code(), 0]);
        let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
            .extra
            .to_vec();
        let pending = observe(0);
        assert_eq!(
            pending.extra.as_slice(),
            &[OrphanState::PrepareOnly.code(), OBSERVE_JOURNAL_PENDING]
        );
        let interrupted = observe(2);
        assert_eq!(
            interrupted.extra.as_slice(),
            &[
                OrphanState::InterruptedSetup.code(),
                OBSERVE_JOURNAL_PENDING
            ]
        );
        let store_id = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&root)
            .unwrap()
            .store_id();
        let record = wrapped_root_record();
        assert_eq!(
            call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]).code,
            crate::wallet_api::OK
        );
        let root_only = observe(2);
        assert_eq!(
            root_only.extra.as_slice(),
            &[
                OrphanState::RootOnly.code(),
                OBSERVE_ROOT_RECORD | OBSERVE_JOURNAL_FINISHED
            ]
        );
        let read = call(36, [&[]; 8]);
        assert_eq!(read.code, crate::wallet_api::OK);
        assert_eq!(read.extra.as_slice(), record.as_slice());
        assert_eq!(
            call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]).code,
            crate::wallet_api::OK
        );
        let both = observe(2);
        assert_eq!(
            both.extra.as_slice(),
            &[
                OrphanState::Both.code(),
                OBSERVE_ROOT_RECORD | OBSERVE_DOCUMENT
            ]
        );
        with_wallet(|files| {
            files.latch_uncertainty();
            Ok(())
        })
        .unwrap();
        let uncertain = observe(2);
        assert_eq!(
            uncertain.extra.as_slice(),
            &[
                OrphanState::Uncertain.code(),
                OBSERVE_ROOT_RECORD | OBSERVE_DOCUMENT | OBSERVE_UNCERTAIN
            ]
        );
    }
    // Document without the wrapped root is custody missing; other root facts
    // preserve the legacy document-only and both answers.
    {
        let f = Fixture::new();
        bootstrap(&f);
        let missing = observe(2);
        assert_eq!(
            missing.extra.as_slice(),
            &[OrphanState::CustodyMissing.code(), OBSERVE_DOCUMENT]
        );
        assert_eq!(observe(1).extra[0], OrphanState::Both.code());
        assert_eq!(observe(0).extra[0], OrphanState::DocumentOnly.code());
        let none = call(36, [&[]; 8]);
        assert_eq!(none.code, crate::wallet_api::STORAGE);
        assert_eq!(
            call(36, [&[1], &[], &[], &[], &[], &[], &[], &[]]).code,
            crate::wallet_api::INVALID
        );
        assert_eq!(
            call(34, [&[], &[], &[], &[], &[], &[], &[], &[3]]).code,
            crate::wallet_api::INVALID
        );
    }
    // Malformed journal is corrupt; a vanished directory is unavailable.
    {
        let f = Fixture::new();
        bootstrap(&f);
        fs::write(f.path("root.prepare"), vec![0u8; JOURNAL_BYTES]).unwrap();
        assert_eq!(observe(0).extra[0], OrphanState::Corrupt.code());
    }
    {
        let f = Fixture::new();
        fs::rename(&f.directory, f.root.join("gone")).unwrap();
        assert_eq!(observe(0).extra[0], OrphanState::Unavailable.code());
    }
}

#[test]
fn empty_document_after_last_wallet_deletion_stays_setup_eligible_both() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    let f = Fixture::new();
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let store_id = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&root)
        .unwrap()
        .store_id();
    let record = wrapped_root_record();
    assert_eq!(
        call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]).code,
        crate::wallet_api::OK
    );
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(empty.code, crate::wallet_api::OK);
    // Deleting the last wallet leaves this empty document present beside a
    // surviving attempts counter; it must remain Both and setup-eligible, not
    // become CustodyMissing merely because no wallets occupy the document.
    f.store("attempts.bin", &[3u8; COUNTER_BYTES]);
    let observed = call(34, [&[], &[], &[], &[], &[], &[], &[], &[2]]);
    assert_eq!(observed.code, crate::wallet_api::OK);
    assert_eq!(
        observed.extra.as_slice(),
        &[
            OrphanState::Both.code(),
            OBSERVE_ROOT_RECORD | OBSERVE_DOCUMENT | OBSERVE_COUNTER
        ]
    );
    let hint = call(7, [&[]; 8]);
    assert_eq!(hint.code, crate::wallet_api::OK);
    assert_eq!(hint.extra.as_slice(), &[0]);
}

#[test]
fn observe_maps_protection_mismatch_to_corrupt_and_unreadable_to_unavailable() {
    use std::sync::atomic::{AtomicU32, Ordering};
    static STATUS: AtomicU32 = AtomicU32::new(0);
    static TARGET: std::sync::Mutex<String> = std::sync::Mutex::new(String::new());
    unsafe extern "C" fn apply(
        _: *mut std::ffi::c_void,
        _: *const std::ffi::c_char,
        _: u32,
    ) -> u32 {
        0
    }
    unsafe extern "C" fn verify(
        context: *mut std::ffi::c_void,
        path: *const std::ffi::c_char,
        directory: u32,
    ) -> u32 {
        if directory != 0 {
            return 0;
        }
        // SAFETY: installed descriptor keeps this C string live for the call.
        let Ok(path) = (unsafe { std::ffi::CStr::from_ptr(path) }).to_str() else {
            return 0;
        };
        let target = TARGET.lock().unwrap();
        if path.ends_with(&format!("/{target}")) {
            // SAFETY: the test passes the address of STATUS as context.
            return unsafe { &*(context as *const AtomicU32) }.load(Ordering::SeqCst);
        }
        0
    }
    for file in ["root.prepare", "wallets.bin"] {
        for (code, expected) in [(1, OrphanState::Unavailable), (2, OrphanState::Corrupt)] {
            let _guard = crate::global_c_abi_test_guard();
            STATUS.store(0, Ordering::SeqCst);
            *TARGET.lock().unwrap() = file.to_string();
            let protection = crate::storage::VaultStorageProtection {
                context: std::ptr::addr_of!(STATUS) as *mut std::ffi::c_void,
                apply: Some(apply),
                verify: Some(verify),
            };
            let f = Fixture::with_protection(&protection);
            if file == "wallets.bin" {
                bootstrap(&f);
            } else {
                assert_eq!(
                    call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]]).code,
                    crate::wallet_api::OK
                );
            }
            let before = f.read(file).expect("target file exists");
            STATUS.store(code, Ordering::SeqCst);
            let observed = call(34, [&[], &[], &[], &[], &[], &[], &[], &[0]]);
            assert_eq!(observed.code, crate::wallet_api::OK, "{file} code {code}");
            assert_eq!(
                observed.extra.as_slice(),
                &[expected.code(), 0],
                "{file} code {code}"
            );
            assert_eq!(f.read(file), Some(before), "{file} code {code}");
        }
    }
}

#[test]
fn finished_journal_without_root_or_counter_still_allows_setup() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    let f = Fixture::new();
    let store_id = [7u8; 16];
    with_wallet(|files| {
        files.prepare_root(&store_id)?;
        files.finish_root(&store_id)
    })
    .unwrap();
    let finished = f.read("root.prepare").expect("finished journal");
    assert_eq!(finished[8], 1);
    let observed = call(34, [&[], &[], &[], &[], &[], &[], &[], &[0]]);
    assert_eq!(
        observed.extra.as_slice(),
        &[OrphanState::PrepareOnly.code(), OBSERVE_JOURNAL_FINISHED]
    );
    // Command 0 clears the finished journal and starts a new setup journal.
    let created = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]]);
    assert_eq!(created.code, crate::wallet_api::OK);
    let restarted = f.read("root.prepare").expect("new pending journal");
    assert_eq!(restarted[8], 0);
    assert_ne!(restarted, finished);
    assert_eq!(f.read("wallets.bin"), None);
}

#[test]
fn lost_document_refuses_setup_and_preserves_root_record_and_counter() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    let mut f = Fixture::new();
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let store_id = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&root)
        .unwrap()
        .store_id();
    let record = wrapped_root_record();
    assert_eq!(
        call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]).code,
        crate::wallet_api::OK
    );
    let empty = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(empty.code, crate::wallet_api::OK);
    let counter = vec![4u8; COUNTER_BYTES];
    f.store("attempts.bin", &counter);
    fs::remove_file(f.path("wallets.bin")).unwrap();
    let lost = call(34, [&[], &[], &[], &[], &[], &[], &[], &[2]]);
    assert_eq!(lost.code, crate::wallet_api::OK);
    assert_eq!(
        lost.extra.as_slice(),
        &[
            OrphanState::CustodyMissing.code(),
            OBSERVE_ROOT_RECORD | OBSERVE_COUNTER
        ]
    );
    // Both the Android setup command (Absent or WrappedKey fact) and the
    // keyless path refuse without touching root.bin, counter or creating a document.
    for fact in [0u8, 1, 2] {
        let refused = call(0, [&[], &[], &[], &[], &[], &[], &[], &[fact]]);
        assert_eq!(refused.code, crate::wallet_api::STORAGE, "fact {fact}");
        assert_eq!(f.read("root.bin"), Some(record.clone()), "fact {fact}");
        assert_eq!(f.read("attempts.bin"), Some(counter.clone()), "fact {fact}");
        assert_eq!(f.read("wallets.bin"), None, "fact {fact}");
        assert_eq!(f.read("root.prepare"), None, "fact {fact}");
    }
    // A process restart reports the same lost custody state without mutation.
    f.reopen();
    let restarted = call(34, [&[], &[], &[], &[], &[], &[], &[], &[2]]);
    assert_eq!(
        restarted.extra.as_slice(),
        &[
            OrphanState::CustodyMissing.code(),
            OBSERVE_ROOT_RECORD | OBSERVE_COUNTER
        ]
    );
    assert_eq!(f.read("root.bin"), Some(record));
    assert_eq!(f.read("attempts.bin"), Some(counter));
    assert_eq!(f.read("wallets.bin"), None);
}

#[test]
fn root_creation_refuses_existing_root_and_wires_prepare_only_cleanup() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    let missing = Fixture::new();
    assert_eq!(
        call(0, [&[]; 8]).code,
        crate::wallet_api::INVALID,
        "root fact is mandatory"
    );
    drop(missing);
    let f = Fixture::new();
    let first = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]]);
    assert_eq!(first.code, crate::wallet_api::OK);
    let first_journal = f.read("root.prepare").unwrap();
    // Pending-only setup is cleaned through clear_prepare_only and reconciled.
    let second = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]]);
    assert_eq!(second.code, crate::wallet_api::OK);
    let second_journal = f.read("root.prepare").unwrap();
    assert_ne!(first_journal, second_journal);
    with_wallet(|files| {
        files.latch_uncertainty();
        Ok(())
    })
    .unwrap();
    let third = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]]);
    assert_eq!(third.code, crate::wallet_api::OK);
    assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert!(with_wallet(|files| Ok(files.root_record()?.is_none())).unwrap());

    // An existing wrapped root refuses command 0 and preserves its journal.
    let f = Fixture::new();
    let generated = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let store_id = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&generated)
        .unwrap()
        .store_id();
    let record = wrapped_root_record();
    assert_eq!(
        call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]).code,
        crate::wallet_api::OK
    );
    let journal = f.read("root.prepare").unwrap();
    let refused = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]]);
    assert_eq!(refused.code, crate::wallet_api::STORAGE);
    assert_eq!(f.read("root.prepare"), Some(journal));
    assert_eq!(f.read("root.bin"), Some(record));

    // A native root fact present with a pending journal also refuses unchanged.
    let f = Fixture::new();
    let generated = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let _ = generated;
    let journal = f.read("root.prepare").unwrap();
    let refused = call(0, [&[], &[], &[], &[], &[], &[], &[], &[1]]);
    assert_eq!(refused.code, crate::wallet_api::STORAGE);
    assert_eq!(f.read("root.prepare"), Some(journal));

    // A stray counter blocks empty reconciliation and is not cleared with the journal.
    let f = Fixture::new();
    let generated = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let _ = generated;
    let journal = f.read("root.prepare").unwrap();
    let counter = vec![4u8; COUNTER_BYTES];
    f.store("attempts.bin", &counter);
    let refused = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]]);
    assert_eq!(refused.code, crate::wallet_api::STORAGE);
    assert_eq!(f.read("root.prepare"), Some(journal));
    assert_eq!(f.read("attempts.bin"), Some(counter));
}

#[test]
fn discard_counter_unlink_stages_keep_or_remove_fixed_name_and_reopen_delayed() {
    for stage in [
        FaultStage::BeforeUnlink,
        FaultStage::AfterUnlink,
        FaultStage::BeforeCommitDirectorySync,
    ] {
        let _guard = crate::global_c_abi_test_guard();
        let mut f = Fixture::new();
        let (root, empty) = bootstrap(&f);
        occupy(&f, &root, &empty);
        arm_fault(stage, || Err(io::Error::other("injected unlink fault")));
        let result = with_wallet(|files| files.discard_counter());
        assert!(result.is_err(), "{stage:?}");
        match stage {
            FaultStage::BeforeUnlink => {
                assert!(f.read("attempts.bin").is_some(), "{stage:?}");
            }
            FaultStage::AfterUnlink | FaultStage::BeforeCommitDirectorySync => {
                assert_eq!(f.read("attempts.bin"), None, "{stage:?}");
            }
            _ => unreachable!(),
        }
        f.reopen();
        if f.read("attempts.bin").is_none() {
            let delayed = reserve_unlock(&root);
            assert_eq!(delayed.code, crate::wallet_api::DELAYED, "{stage:?}");
            assert_eq!(
                delayed.wait,
                vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
                "{stage:?}"
            );
            assert!(delayed.token.iter().all(|byte| *byte == 0), "{stage:?}");
        } else {
            let again = reserve_unlock(&root);
            assert_eq!(again.code, crate::wallet_api::OK, "{stage:?}");
            assert!(again.token.iter().any(|byte| *byte != 0), "{stage:?}");
            assert!(
                restored_counter_state(&root, Some(again.counter.as_slice())).0 > 0,
                "{stage:?}"
            );
        }
    }
}

#[test]
fn counter_write_stage_matrix_fails_without_token_and_keeps_durable_state() {
    let stages = [
        (FaultStage::BeforeWrite, false),
        (FaultStage::BeforeRename, false),
        (FaultStage::AfterRename, false),
        (FaultStage::BeforeDirectorySync, false),
        (FaultStage::AfterRename, true),
    ];
    // Reserve from an existing counter on an occupied store.
    for (stage, bad_readback) in stages {
        let _guard = crate::global_c_abi_test_guard();
        let mut f = Fixture::new();
        let (root, empty) = bootstrap(&f);
        occupy(&f, &root, &empty);
        let existing = f.read("attempts.bin").unwrap();
        let (base, _) = restored_counter_state(&root, Some(existing.as_slice()));
        assert!(base > 0, "{stage:?}");
        arm_counter_fault(stage, bad_readback, f.path("attempts.bin"));
        let failed = reserve_unlock(&root);
        assert_eq!(failed.code, crate::wallet_api::STORAGE, "{stage:?}");
        assert!(failed.token.iter().all(|byte| *byte == 0), "{stage:?}");
        let disk = f.read("attempts.bin");
        if bad_readback {
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()),
                (9, vizor_vault_store::multi_wallet::FAILURE_DECAY_MS),
                "{stage:?}"
            );
        } else if matches!(stage, FaultStage::BeforeWrite | FaultStage::BeforeRename) {
            assert_eq!(disk, Some(existing.clone()), "{stage:?}");
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()).0,
                base,
                "{stage:?}"
            );
        } else {
            assert_ne!(disk, Some(existing.clone()), "{stage:?}");
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()).0,
                base + 1,
                "{stage:?}"
            );
        }
        f.reopen();
        let again = reserve_unlock(&root);
        if bad_readback {
            assert_eq!(again.code, crate::wallet_api::DELAYED, "{stage:?}");
            assert_eq!(
                again.wait,
                vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
                "{stage:?}"
            );
            assert!(again.token.iter().all(|byte| *byte == 0), "{stage:?}");
        } else {
            assert_eq!(again.code, crate::wallet_api::OK, "{stage:?}");
            assert!(again.token.iter().any(|byte| *byte != 0), "{stage:?}");
            let expected = restored_counter_state(&root, disk.as_deref()).0 + 1;
            assert_eq!(
                restored_counter_state(&root, Some(again.counter.as_slice())).0,
                expected,
                "{stage:?}"
            );
        }
    }
    // Probe's early counter write from an existing charged counter.
    for (stage, bad_readback) in stages {
        let _guard = crate::global_c_abi_test_guard();
        let mut f = Fixture::new();
        let (root, empty) = bootstrap(&f);
        occupy(&f, &root, &empty);
        let existing = establish_reset_and_one_failure(&root);
        let reserved = reserve_unlock(&root);
        assert_eq!(reserved.code, crate::wallet_api::OK);
        let before = f.read("attempts.bin").unwrap();
        assert_ne!(before, existing);
        let (base, _) = restored_counter_state(&root, Some(before.as_slice()));
        assert!(base > 0, "{stage:?}");
        arm_counter_fault(stage, bad_readback, f.path("attempts.bin"));
        let failed = probe_pin(&root, &reserved.token, b"012345");
        assert_eq!(failed.code, crate::wallet_api::STORAGE, "{stage:?}");
        assert!(failed.token.iter().all(|byte| *byte == 0), "{stage:?}");
        let disk = f.read("attempts.bin");
        if bad_readback {
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()),
                (9, vizor_vault_store::multi_wallet::FAILURE_DECAY_MS),
                "{stage:?}"
            );
        } else if matches!(stage, FaultStage::BeforeWrite | FaultStage::BeforeRename) {
            assert_eq!(disk, Some(before.clone()), "{stage:?}");
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()).0,
                base,
                "{stage:?}"
            );
        } else {
            assert_ne!(disk, Some(before.clone()), "{stage:?}");
            assert!(
                restored_counter_state(&root, disk.as_deref()).0 > 0,
                "{stage:?}"
            );
        }
        f.reopen();
        let again = reserve_unlock(&root);
        if bad_readback {
            assert_eq!(again.code, crate::wallet_api::DELAYED, "{stage:?}");
            assert_eq!(
                again.wait,
                vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
                "{stage:?}"
            );
            assert!(again.token.iter().all(|byte| *byte == 0), "{stage:?}");
        } else {
            assert_eq!(again.code, crate::wallet_api::OK, "{stage:?}");
            assert!(again.token.iter().any(|byte| *byte != 0), "{stage:?}");
            assert!(
                restored_counter_state(&root, Some(again.counter.as_slice())).0 > 0,
                "{stage:?}"
            );
        }
    }
    // Commit's counter write from an existing charged counter on an occupied store.
    for (stage, bad_readback) in stages {
        let _guard = crate::global_c_abi_test_guard();
        let mut f = Fixture::new();
        let (root, empty) = bootstrap(&f);
        occupy(&f, &root, &empty);
        establish_reset_and_one_failure(&root);
        let document = f.read("wallets.bin").unwrap();
        let reserved = reserve_unlock(&root);
        assert_eq!(reserved.code, crate::wallet_api::OK);
        let prepared = probe_pin(&root, &reserved.token, b"012345");
        assert_eq!(prepared.code, crate::wallet_api::PENDING);
        let existing = f.read("attempts.bin").unwrap();
        let (base, _) = restored_counter_state(&root, Some(existing.as_slice()));
        assert!(base > 0, "{stage:?}");
        arm_counter_fault(stage, bad_readback, f.path("attempts.bin"));
        let failed = commit(&prepared.token);
        assert_eq!(failed.code, crate::wallet_api::STORAGE, "{stage:?}");
        assert!(failed.token.iter().all(|byte| *byte == 0), "{stage:?}");
        assert_eq!(
            settlement(&failed),
            crate::wallet_api::UNCHANGED,
            "{stage:?}"
        );
        assert_eq!(f.read("wallets.bin"), Some(document.clone()), "{stage:?}");
        let disk = f.read("attempts.bin");
        if bad_readback {
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()),
                (9, vizor_vault_store::multi_wallet::FAILURE_DECAY_MS),
                "{stage:?}"
            );
        } else if matches!(stage, FaultStage::BeforeWrite | FaultStage::BeforeRename) {
            assert_eq!(disk, Some(existing.clone()), "{stage:?}");
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()).0,
                base,
                "{stage:?}"
            );
        } else {
            // Commit rewrites the already sealed staged checkpoint bytes, so the
            // same charged history survives an after-rename failure.
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()).0,
                base,
                "{stage:?}"
            );
            assert!(base > 0, "{stage:?}");
        }
        assert_eq!(cancel(&prepared.token).code, crate::wallet_api::OK);
        f.reopen();
        let again = reserve_unlock(&root);
        if bad_readback {
            assert_eq!(again.code, crate::wallet_api::DELAYED, "{stage:?}");
            assert_eq!(
                again.wait,
                vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
                "{stage:?}"
            );
            assert!(again.token.iter().all(|byte| *byte == 0), "{stage:?}");
        } else {
            assert_eq!(again.code, crate::wallet_api::OK, "{stage:?}");
            assert!(again.token.iter().any(|byte| *byte != 0), "{stage:?}");
            assert!(
                restored_counter_state(&root, Some(again.counter.as_slice())).0 > 0,
                "{stage:?}"
            );
        }
    }
    // Delayed reserve path 1: no counter on an occupied document.
    for (stage, bad_readback) in stages {
        let _guard = crate::global_c_abi_test_guard();
        let mut f = Fixture::new();
        let (root, empty) = bootstrap(&f);
        occupy(&f, &root, &empty);
        fs::remove_file(f.path("attempts.bin")).unwrap();
        arm_counter_fault(stage, bad_readback, f.path("attempts.bin"));
        let failed = reserve_unlock(&root);
        assert_eq!(failed.code, crate::wallet_api::STORAGE, "{stage:?}");
        assert!(failed.token.iter().all(|byte| *byte == 0), "{stage:?}");
        let disk = f.read("attempts.bin");
        match (bad_readback, stage) {
            (true, _) => assert_eq!(
                restored_counter_state(&root, disk.as_deref()),
                (9, vizor_vault_store::multi_wallet::FAILURE_DECAY_MS),
                "{stage:?}"
            ),
            (false, FaultStage::BeforeWrite | FaultStage::BeforeRename) => {
                assert_eq!(disk, None, "{stage:?}");
            }
            _ => assert_eq!(
                restored_counter_state(&root, disk.as_deref()),
                (9, vizor_vault_store::multi_wallet::FAILURE_DECAY_MS),
                "{stage:?}"
            ),
        }
        f.reopen();
        let again = reserve_unlock(&root);
        assert_eq!(again.code, crate::wallet_api::DELAYED, "{stage:?}");
        assert_eq!(
            again.wait,
            vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
            "{stage:?}"
        );
        assert!(again.token.iter().all(|byte| *byte == 0), "{stage:?}");
        assert_eq!(
            restored_counter_state(&root, f.read("attempts.bin").as_deref()),
            (9, vizor_vault_store::multi_wallet::FAILURE_DECAY_MS),
            "{stage:?}"
        );
    }
    // Delayed reserve path 2: budget.begin reports the existing maximum delay.
    for (stage, bad_readback) in stages {
        let _guard = crate::global_c_abi_test_guard();
        let mut f = Fixture::new();
        let (root, empty) = bootstrap(&f);
        occupy(&f, &root, &empty);
        let existing = max_delay_counter(&root);
        f.store("attempts.bin", &existing);
        arm_counter_fault(stage, bad_readback, f.path("attempts.bin"));
        let failed = reserve_unlock(&root);
        assert_eq!(failed.code, crate::wallet_api::STORAGE, "{stage:?}");
        assert!(failed.token.iter().all(|byte| *byte == 0), "{stage:?}");
        let disk = f.read("attempts.bin");
        if bad_readback {
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()),
                (9, vizor_vault_store::multi_wallet::FAILURE_DECAY_MS),
                "{stage:?}"
            );
        } else if matches!(stage, FaultStage::BeforeWrite | FaultStage::BeforeRename) {
            assert_eq!(disk, Some(existing.clone()), "{stage:?}");
        } else {
            assert_ne!(disk, Some(existing.clone()), "{stage:?}");
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()),
                (9, vizor_vault_store::multi_wallet::FAILURE_DECAY_MS),
                "{stage:?}"
            );
        }
        f.reopen();
        let again = reserve_unlock(&root);
        assert_eq!(again.code, crate::wallet_api::DELAYED, "{stage:?}");
        assert_eq!(
            again.wait,
            vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
            "{stage:?}"
        );
        assert!(again.token.iter().all(|byte| *byte == 0), "{stage:?}");
        assert_eq!(
            restored_counter_state(&root, f.read("attempts.bin").as_deref()),
            (9, vizor_vault_store::multi_wallet::FAILURE_DECAY_MS),
            "{stage:?}"
        );
    }
}

#[test]
fn root_record_retry_recovers_post_rename_faults_and_keeps_root_on_mismatch() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    for journal_fault in [false, true] {
        let f = Fixture::new();
        let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
            .extra
            .to_vec();
        let store_id = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&root)
            .unwrap()
            .store_id();
        let record = wrapped_root_record();
        if journal_fault {
            arm_fault_after(FaultStage::AfterRename, 1, || {
                Err(io::Error::other("journal finish fault"))
            });
        } else {
            arm_fault(FaultStage::AfterRename, || {
                Err(io::Error::other("root record fault"))
            });
        }
        let failed = call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]);
        assert_eq!(failed.code, crate::wallet_api::STORAGE);
        assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
        assert_eq!(f.read("root.bin"), Some(record.clone()));
        // Retrying the same command rereads and finishes without deleting root.
        let retried = call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]);
        assert_eq!(retried.code, crate::wallet_api::OK);
        assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
        assert_eq!(f.read("root.bin"), Some(record.clone()));
        let created = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
        assert_eq!(created.code, crate::wallet_api::OK);
        assert!(f.read("wallets.bin").is_some());
        assert_eq!(f.read("root.bin"), Some(record));
    }
    // A readback corruption stays a definite corrupt state and never deletes
    // the existing root; retry with a different envelope is refused unchanged.
    let f = Fixture::new();
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let store_id = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&root)
        .unwrap()
        .store_id();
    let record = wrapped_root_record();
    let path = f.path("root.bin");
    arm_fault(FaultStage::AfterRename, move || {
        fs::write(&path, vec![0u8; ROOT_RECORD_BYTES])
    });
    let failed = call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    let retried = call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]);
    assert_eq!(retried.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert_eq!(f.read("root.bin"), Some(vec![0u8; ROOT_RECORD_BYTES]));
    let observed = call(34, [&[], &[], &[], &[], &[], &[], &[], &[2]]);
    assert_eq!(observed.extra[0], OrphanState::Corrupt.code());
}

#[test]
fn protection_unread_keeps_counter_but_confirmed_mismatch_discards_it() {
    use std::sync::atomic::{AtomicU32, Ordering};
    static STATUS: AtomicU32 = AtomicU32::new(0);
    unsafe extern "C" fn apply(
        _: *mut std::ffi::c_void,
        _: *const std::ffi::c_char,
        _: u32,
    ) -> u32 {
        0
    }
    unsafe extern "C" fn verify(
        context: *mut std::ffi::c_void,
        path: *const std::ffi::c_char,
        directory: u32,
    ) -> u32 {
        if directory != 0 {
            return 0;
        }
        // SAFETY: installed descriptor keeps this C string live for the call.
        let Ok(path) = (unsafe { std::ffi::CStr::from_ptr(path) }).to_str() else {
            return 0;
        };
        if path.ends_with("/attempts.bin") {
            // SAFETY: the test passes the address of STATUS as context.
            return unsafe { &*(context as *const AtomicU32) }.load(Ordering::SeqCst);
        }
        0
    }
    for confirmed in [false, true] {
        let _guard = crate::global_c_abi_test_guard();
        STATUS.store(0, Ordering::SeqCst);
        let protection = crate::storage::VaultStorageProtection {
            context: std::ptr::addr_of!(STATUS) as *mut std::ffi::c_void,
            apply: Some(apply),
            verify: Some(verify),
        };
        let f = Fixture::with_protection(&protection);
        let (root, empty) = bootstrap(&f);
        occupy(&f, &root, &empty);
        let existing = f.read("attempts.bin").unwrap();
        STATUS.store(if confirmed { 2 } else { 1 }, Ordering::SeqCst);
        let validated = call(8, [&root, &[], &[], &[], &[], &clock(), &[], &[]]);
        if confirmed {
            assert_eq!(validated.code, crate::wallet_api::OK);
            assert_eq!(f.read("attempts.bin"), None);
        } else {
            assert_eq!(validated.code, crate::wallet_api::STORAGE);
            assert_eq!(f.read("attempts.bin"), Some(existing));
        }
    }
}

#[test]
fn mode_zero_counter_is_structural_and_recovers_to_maximum_delay() {
    let _guard = crate::global_c_abi_test_guard();
    let mut f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    occupy(&f, &root, &empty);
    let path = f.path("attempts.bin");
    fs::set_permissions(&path, fs::Permissions::from_mode(0o000)).unwrap();
    let validated = call(8, [&root, &[], &[], &[], &[], &clock(), &[], &[]]);
    assert_eq!(validated.code, crate::wallet_api::OK);
    assert_eq!(f.read("attempts.bin"), None);
    f.reopen();
    let delayed = call(
        2,
        [
            &root,
            &[],
            &[],
            &[],
            &[],
            &clock(),
            &[],
            &[crate::wallet_api::ENTRY_UNLOCK],
        ],
    );
    assert_eq!(delayed.code, crate::wallet_api::DELAYED);
    assert_eq!(
        delayed.wait,
        vizor_vault_store::multi_wallet::FAILURE_DECAY_MS
    );
    assert!(delayed.token.iter().all(|byte| *byte == 0));
}

#[test]
fn validate_uses_one_storage_hold() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    occupy(&f, &root, &empty);
    crate::storage::reset_wallet_hold_count();
    let validated = call(8, [&root, &[], &[], &[], &[], &clock(), &[], &[]]);
    assert_eq!(validated.code, crate::wallet_api::OK);
    assert_eq!(crate::storage::wallet_hold_count(), 1);
}

#[test]
fn vault_storage_install_removes_abandoned_wallet_temporaries() {
    let _guard = crate::global_c_abi_test_guard();
    let mut f = Fixture::new();
    f.store(".wallets.bin.0123456789abcdef.tmp", &[7u8; 32]);
    f.store(".attempts.bin.fedcba9876543210.tmp", &[1u8; 4]);
    f.store(".root.bin.0123456789abcdef.tmp", &[8u8; 16]);
    f.store(".wallets.bin.nothex.tmp", &[2u8; 4]);
    f.reopen();
    assert!(!f.path(".wallets.bin.0123456789abcdef.tmp").exists());
    assert!(!f.path(".attempts.bin.fedcba9876543210.tmp").exists());
    assert!(!f.path(".root.bin.0123456789abcdef.tmp").exists());
    assert_eq!(
        fs::read(f.path(".wallets.bin.nothex.tmp")).unwrap(),
        vec![2u8; 4]
    );
}

#[test]
fn setup_retry_recovers_no_document_post_rename_faults_without_deleting_root() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    // Root record post-rename fault: retry the finalization command directly.
    let f = Fixture::new();
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let store_id = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&root)
        .unwrap()
        .store_id();
    let record = wrapped_root_record();
    arm_fault_after(FaultStage::AfterRename, 0, || {
        Err(io::Error::other("root record post-rename fault"))
    });
    let failed = call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert_eq!(f.read("root.bin"), Some(record.clone()));
    let recovered = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(recovered.code, crate::wallet_api::OK);
    assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert!(f.read("wallets.bin").is_some());
    assert_eq!(f.read("root.bin"), Some(record));
    assert_eq!(f.read("root.prepare"), None);

    // Keychain-root setup: journal finish fault in command 1, no root.bin.
    let f = Fixture::new();
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    arm_fault_after(FaultStage::AfterRename, 0, || {
        Err(io::Error::other("journal finish post-rename fault"))
    });
    let failed = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert_eq!(f.read("wallets.bin"), None);
    assert_eq!(f.read("root.bin"), None);
    let recovered = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(recovered.code, crate::wallet_api::OK);
    assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert!(f.read("wallets.bin").is_some());
    assert_eq!(f.read("root.prepare"), None);

    // First-document post-rename fault leaves a valid document and latch; the
    // authenticated validate command clears it without a restart.
    let f = Fixture::new();
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    arm_fault_after(FaultStage::AfterRename, 1, || {
        Err(io::Error::other("first document post-rename fault"))
    });
    let failed = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert!(f.read("wallets.bin").is_some());
    let recovered = call(8, [&root, &[], &[], &[], &[], &clock(), &[], &[]]);
    assert_eq!(recovered.code, crate::wallet_api::OK);
    assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert!(f.read("wallets.bin").is_some());

    // Corrupt root record stays storage and reports corrupt without deleting it.
    let f = Fixture::new();
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let store_id = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&root)
        .unwrap()
        .store_id();
    let record = wrapped_root_record();
    let path = f.path("root.bin");
    arm_fault(FaultStage::AfterRename, move || {
        fs::write(&path, vec![0u8; ROOT_RECORD_BYTES])
    });
    let failed = call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    let retried = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(retried.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert_eq!(f.read("root.bin"), Some(vec![0u8; ROOT_RECORD_BYTES]));
    assert_eq!(f.read("wallets.bin"), None);
    let observed = call(34, [&[], &[], &[], &[], &[], &[], &[], &[2]]);
    assert_eq!(observed.extra[0], OrphanState::Corrupt.code());

    // Journal post-rename fault in command 0 is cleaned by a retry of command 0.
    let f = Fixture::new();
    arm_fault_after(FaultStage::AfterRename, 0, || {
        Err(io::Error::other("prepare journal post-rename fault"))
    });
    let failed = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]]);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    let retried = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]]);
    assert_eq!(retried.code, crate::wallet_api::OK);
    assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert!(f.read("root.prepare").is_some());
}

#[test]
fn root_record_command_validates_envelope_before_writing() {
    let _guard = crate::global_c_abi_test_guard();
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    let f = Fixture::new();
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let store_id = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&root)
        .unwrap()
        .store_id();
    let journal = f.read("root.prepare").unwrap();
    for bad in [vec![0u8; ROOT_RECORD_BYTES], {
        let mut value = wrapped_root_record();
        value[10] = 3;
        value
    }] {
        let refused = call(35, [&bad, &[], &[], &[], &[], &[], &[], &store_id]);
        assert_eq!(refused.code, crate::wallet_api::STORAGE);
        assert_eq!(f.read("root.bin"), None);
        assert_eq!(f.read("root.prepare"), Some(journal.clone()));
        assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    }
    let record = wrapped_root_record();
    let written = call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]);
    assert_eq!(written.code, crate::wallet_api::OK);
    assert_eq!(f.read("root.bin"), Some(record));
}

#[test]
fn commit_counter_write_stage_matrix_wrong_pin_keeps_charged_state() {
    let stages = [
        (FaultStage::BeforeWrite, false),
        (FaultStage::BeforeRename, false),
        (FaultStage::AfterRename, false),
        (FaultStage::BeforeDirectorySync, false),
        (FaultStage::AfterRename, true),
    ];
    for (stage, bad_readback) in stages {
        let _guard = crate::global_c_abi_test_guard();
        let mut f = Fixture::new();
        let (root, empty) = bootstrap(&f);
        occupy(&f, &root, &empty);
        establish_reset_and_one_failure(&root);
        let document = f.read("wallets.bin").unwrap();
        let reserved = reserve_unlock(&root);
        assert_eq!(reserved.code, crate::wallet_api::OK);
        let wrong = probe_pin(&root, &reserved.token, b"000000");
        assert_eq!(wrong.code, crate::wallet_api::PENDING);
        let existing = f.read("attempts.bin").unwrap();
        let (base, _) = restored_counter_state(&root, Some(existing.as_slice()));
        assert!(base > 0, "{stage:?}");
        arm_counter_fault(stage, bad_readback, f.path("attempts.bin"));
        let failed = commit(&wrong.token);
        assert_eq!(failed.code, crate::wallet_api::STORAGE, "{stage:?}");
        assert!(failed.token.iter().all(|byte| *byte == 0), "{stage:?}");
        assert_eq!(
            settlement(&failed),
            crate::wallet_api::UNCHANGED,
            "{stage:?}"
        );
        assert_eq!(f.read("wallets.bin"), Some(document.clone()), "{stage:?}");
        let disk = f.read("attempts.bin");
        if bad_readback {
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()),
                (9, vizor_vault_store::multi_wallet::FAILURE_DECAY_MS),
                "{stage:?}"
            );
        } else if matches!(stage, FaultStage::BeforeWrite | FaultStage::BeforeRename) {
            assert_eq!(disk, Some(existing.clone()), "{stage:?}");
            assert_eq!(
                restored_counter_state(&root, disk.as_deref()).0,
                base,
                "{stage:?}"
            );
        } else {
            assert_ne!(disk, Some(existing.clone()), "{stage:?}");
            assert!(
                restored_counter_state(&root, disk.as_deref()).0 > 0,
                "{stage:?}"
            );
        }
        assert_eq!(cancel(&wrong.token).code, crate::wallet_api::OK);
        f.reopen();
        let again = reserve_unlock(&root);
        if bad_readback {
            assert_eq!(again.code, crate::wallet_api::DELAYED, "{stage:?}");
            assert_eq!(
                again.wait,
                vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
                "{stage:?}"
            );
            assert!(again.token.iter().all(|byte| *byte == 0), "{stage:?}");
        } else {
            assert_eq!(again.code, crate::wallet_api::OK, "{stage:?}");
            assert!(again.token.iter().any(|byte| *byte != 0), "{stage:?}");
            assert!(
                restored_counter_state(&root, Some(again.counter.as_slice())).0 > 0,
                "{stage:?}"
            );
        }
    }
}

#[test]
fn recovery_paths_refuse_different_root_or_store_id_without_clearing_latch() {
    let _guard = crate::global_c_abi_test_guard();
    // Command 35: different envelope and different store id both keep root/latch.
    let f = Fixture::new();
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    let store_id = vizor_vault_store::multi_wallet::RootRecord::from_protected_record(&root)
        .unwrap()
        .store_id();
    let record = wrapped_root_record();
    let mut other_record = record.clone();
    other_record[60] ^= 1;
    arm_fault_after(FaultStage::AfterRename, 0, || {
        Err(io::Error::other("root record post-rename fault"))
    });
    let failed = call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    let wrong_envelope = call(35, [&other_record, &[], &[], &[], &[], &[], &[], &store_id]);
    assert_eq!(wrong_envelope.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert_eq!(f.read("root.bin"), Some(record.clone()));
    let wrong_store = call(35, [&record, &[], &[], &[], &[], &[], &[], &[9u8; 16]]);
    assert_eq!(wrong_store.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert_eq!(f.read("root.bin"), Some(record.clone()));
    let recovered = call(35, [&record, &[], &[], &[], &[], &[], &[], &store_id]);
    assert_eq!(recovered.code, crate::wallet_api::OK);
    assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert_eq!(f.read("root.bin"), Some(record));

    // Command 1: different root (store id) keeps latch and leaves no document.
    let f = Fixture::new();
    let root = call(0, [&[], &[], &[], &[], &[], &[], &[], &[0]])
        .extra
        .to_vec();
    arm_fault_after(FaultStage::AfterRename, 0, || {
        Err(io::Error::other("journal finish post-rename fault"))
    });
    let failed = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(failed.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    let other_root = vizor_vault_store::multi_wallet::RootRecord::generate()
        .unwrap()
        .protected_record()
        .unwrap()
        .to_vec();
    let wrong_root = call(1, [&other_root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(wrong_root.code, crate::wallet_api::STORAGE);
    assert!(with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert_eq!(f.read("wallets.bin"), None);
    let recovered = call(1, [&root, &[], &[], &[], &[], &[], &[], &[]]);
    assert_eq!(recovered.code, crate::wallet_api::OK);
    assert!(!with_wallet(|files| Ok(files.is_uncertain())).unwrap());
    assert!(f.read("wallets.bin").is_some());
}

#[test]
fn lock_does_not_read_storage() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let (root, empty) = bootstrap(&f);
    occupy(&f, &root, &empty);
    let reserved = reserve_unlock(&root);
    assert_eq!(reserved.code, crate::wallet_api::OK);
    let prepared = probe_pin(&root, &reserved.token, b"012345");
    assert_eq!(prepared.code, crate::wallet_api::PENDING);
    crate::storage::reset_wallet_hold_count();
    assert_eq!(call(6, [&[]; 8]).code, crate::wallet_api::OK);
    assert_eq!(crate::storage::wallet_hold_count(), 0);
    assert!(!crate::wallet_api::gate_entry_present_for_test());
    assert!(crate::viewing_api::wallet_selection::begin_action().is_err());
}
