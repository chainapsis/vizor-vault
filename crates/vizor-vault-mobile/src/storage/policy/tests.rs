use super::*;
use crate::storage::files::{FaultStage, arm_fault, arm_fault_after};
use std::{cell::RefCell, fs, os::unix::fs::PermissionsExt, path::PathBuf, rc::Rc};

struct Fixture {
    root: PathBuf,
    directory: PathBuf,
}

impl Fixture {
    fn new() -> Self {
        let mut nonce = [0u8; 16];
        getrandom::fill(&mut nonce).unwrap();
        let root = std::env::temp_dir().join(format!("vault-policy-{}", hex::encode(nonce)));
        fs::create_dir_all(&root).unwrap();
        let directory = root.join("vault-policy-v1");
        let value = Self { root, directory };
        crate::viewing_api::reset_for_test();
        assert_eq!(value.install(None), VaultNativeStatus::Ok);
        value
    }

    fn path(&self) -> Vec<u8> {
        use std::os::unix::ffi::OsStrExt;
        self.directory.as_os_str().as_bytes().to_vec()
    }

    fn install(
        &self,
        protection: Option<&crate::storage::VaultStorageProtection>,
    ) -> VaultNativeStatus {
        crate::storage::reset_for_test();
        let path = self.path();
        let protection = protection.map_or(std::ptr::null(), |value| value as *const _);
        // SAFETY: path is live for this call and optional protection points to a
        // valid descriptor for the duration of the call.
        unsafe {
            crate::vault_storage_install(
                crate::storage::VAULT_STORAGE_AREA_POLICY,
                path.as_ptr(),
                path.len(),
                protection,
            )
        }
    }

    fn file(name: &CStr) -> String {
        name.to_str().unwrap().to_owned()
    }

    fn write(&self, name: &CStr, bytes: &[u8]) {
        let path = self.directory.join(Fixture::file(name));
        fs::write(&path, bytes).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
    }

    fn read(&self, name: &CStr) -> Option<Vec<u8>> {
        fs::read(self.directory.join(Fixture::file(name))).ok()
    }

    fn exists(&self, name: &CStr) -> bool {
        self.directory.join(Fixture::file(name)).exists()
    }

    fn cold_one_time(&self) -> (VaultNativeStatus, bool, u32) {
        OWNER.lock().unwrap().one_time = OneTimeState::new();
        POLICY.reset_for_test();
        crate::viewing_api::reset_for_test();
        let (status, out) = policy_setting(
            VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
            VAULT_POLICY_OP_READ,
            0,
            0,
        );
        (status, POLICY.enabled(), out)
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.root);
    }
}

const FOREGROUND: u32 = crate::viewing_api::admission::VAULT_FACT_FOREGROUND;

fn one_time(op: u32, value: u32) -> (VaultNativeStatus, u32) {
    policy_setting(
        VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
        op,
        value,
        FOREGROUND,
    )
}

fn auto_lock(op: u32, value: u32) -> (VaultNativeStatus, u32) {
    policy_setting(VAULT_POLICY_SETTING_AUTO_LOCK, op, value, FOREGROUND)
}

#[test]
fn mobile_policy_ignores_persisted_one_time_opt_in_and_refuses_reactivation() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    f.write(ONE_TIME_FILE, &[1, 1]);
    for (op, value, expected) in [
        (VAULT_POLICY_OP_BOOTSTRAP, 0, VaultNativeStatus::Ok),
        (VAULT_POLICY_OP_READ, 0, VaultNativeStatus::Ok),
        (
            VAULT_POLICY_OP_SET,
            1,
            VaultNativeStatus::OneTimeAddressVerificationDisabled,
        ),
        (VAULT_POLICY_OP_SET, 2, VaultNativeStatus::InvalidInput),
        (VAULT_POLICY_OP_READ_CACHED, 0, VaultNativeStatus::Ok),
    ] {
        let result = crate::vault_policy_setting_logged(
            VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
            op,
            value,
            FOREGROUND,
            0,
        );
        assert_eq!(
            (result.status, result.value, result.flags),
            (expected, 0, 0)
        );
        assert_eq!(
            POLICY.capture(true),
            Err(VaultNativeStatus::OneTimeAddressVerificationDisabled)
        );
        assert!(POLICY.capture(false).is_ok());
    }
    assert_eq!(f.read(ONE_TIME_FILE), Some(vec![1, 1]));
    assert!(!f.exists(ONE_TIME_PENDING));
}

#[test]
fn one_time_defaults_off_persists_unified_records_and_survives_cold_start() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    assert_eq!(
        one_time(VAULT_POLICY_OP_READ, 0),
        (VaultNativeStatus::Ok, 0)
    );
    assert!(!POLICY.enabled());

    assert_eq!(one_time(VAULT_POLICY_OP_SET, 1), (VaultNativeStatus::Ok, 1));
    assert!(POLICY.enabled());
    assert_eq!(f.read(ONE_TIME_FILE), Some(vec![1, 1]));
    assert_eq!(f.read(ONE_TIME_PENDING), None);
    assert_eq!(f.read(AUTO_LOCK_FILE), None);

    assert_eq!(f.cold_one_time(), (VaultNativeStatus::Ok, true, 1));
    assert_eq!(one_time(VAULT_POLICY_OP_SET, 0), (VaultNativeStatus::Ok, 0));
    assert!(!POLICY.enabled());
    assert_eq!(f.read(ONE_TIME_FILE), Some(vec![1, 0]));
    assert_eq!(f.cold_one_time(), (VaultNativeStatus::Ok, false, 0));
}

#[test]
fn busy_refusal_preserves_policy_files_and_tickets() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    assert_eq!(one_time(VAULT_POLICY_OP_SET, 1), (VaultNativeStatus::Ok, 1));
    let before = f.read(ONE_TIME_FILE);
    let ticket =
        crate::vault_work_begin(crate::viewing_api::private_work::VAULT_WORK_SIGNING_ROUND);
    assert_ne!(ticket, 0);
    assert_eq!(
        one_time(VAULT_POLICY_OP_SET, 0),
        (VaultNativeStatus::Pending, 0)
    );
    assert!(POLICY.enabled());
    assert_eq!(f.read(ONE_TIME_FILE), before);
    assert_eq!(f.read(ONE_TIME_PENDING), None);
    assert_eq!(crate::vault_work_retirement(ticket), 0);
    assert_eq!(
        crate::vault_admission(crate::viewing_api::admission::VAULT_ADMIT_START, FOREGROUND),
        crate::viewing_api::admission::VAULT_ADMISSION_BUSY
    );
    assert_eq!(crate::vault_work_end(ticket), VaultNativeStatus::Ok);
    assert_eq!(one_time(VAULT_POLICY_OP_SET, 0), (VaultNativeStatus::Ok, 0));
    assert!(!POLICY.enabled());
}

#[test]
fn start_admission_refuses_before_publishing_off() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    assert_eq!(one_time(VAULT_POLICY_OP_SET, 1), (VaultNativeStatus::Ok, 1));
    let before = f.read(ONE_TIME_FILE);
    for facts in [
        0,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_ROOT,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_OPERATION,
        FOREGROUND | crate::viewing_api::admission::VAULT_FACT_PRESENTATION,
    ] {
        assert_eq!(
            policy_setting(
                VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
                VAULT_POLICY_OP_SET,
                0,
                facts
            ),
            (VaultNativeStatus::Pending, 0),
            "{facts}"
        );
        assert!(POLICY.enabled());
        assert_eq!(f.read(ONE_TIME_FILE), before);
        assert_eq!(f.read(ONE_TIME_PENDING), None);
    }
    assert_eq!(
        policy_setting(
            VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
            VAULT_POLICY_OP_SET,
            0,
            FOREGROUND | crate::viewing_api::admission::VAULT_FACT_CLEANUP_FAULT
        ),
        (VaultNativeStatus::Unavailable, 0)
    );
    assert_eq!(
        policy_setting(
            VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
            VAULT_POLICY_OP_SET,
            0,
            FOREGROUND | (1 << 30)
        ),
        (VaultNativeStatus::InvalidInput, 0)
    );
    assert!(POLICY.enabled());
    assert_eq!(f.read(ONE_TIME_FILE), before);
    assert_eq!(one_time(VAULT_POLICY_OP_SET, 0), (VaultNativeStatus::Ok, 0));
    assert!(!POLICY.enabled());
}

#[test]
fn bootstrap_refused_as_busy_retries_on_next_call() {
    let _guard = crate::global_c_abi_test_guard();
    for stored in [false, true] {
        let f = Fixture::new();
        f.write(ONE_TIME_FILE, &[1, u8::from(stored)]);
        OWNER.lock().unwrap().one_time = OneTimeState::new();
        POLICY.reset_for_test();
        crate::viewing_api::reset_for_test();
        let scan = crate::vault_viewing_install_begin();
        assert_eq!(scan.status, VaultNativeStatus::Ok);
        assert_eq!(
            one_time(VAULT_POLICY_OP_READ, 0),
            (VaultNativeStatus::Pending, 0),
            "stored {stored}"
        );
        assert!(!OWNER.lock().unwrap().one_time.initialized);
        assert!(!POLICY.enabled());
        assert_eq!(
            crate::vault_viewing_install_cancel(scan.install),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            one_time(VAULT_POLICY_OP_READ, 0),
            (VaultNativeStatus::Ok, u32::from(stored)),
            "stored {stored}"
        );
        assert!(OWNER.lock().unwrap().one_time.initialized);
        assert_eq!(POLICY.enabled(), stored);
    }
}

#[test]
fn malformed_and_hostile_records_fail_closed_and_explicit_set_repairs() {
    let _guard = crate::global_c_abi_test_guard();
    for bytes in [
        vec![],
        vec![1],
        vec![2, 1],
        vec![1, 2],
        vec![1, 1, 0],
        b"VZOTAV1\0".to_vec(),
    ] {
        let f = Fixture::new();
        f.write(ONE_TIME_FILE, &bytes);
        assert_eq!(f.cold_one_time().0, VaultNativeStatus::Unavailable);
        assert!(!POLICY.enabled());
        assert_eq!(one_time(VAULT_POLICY_OP_SET, 1), (VaultNativeStatus::Ok, 1));
        assert!(POLICY.enabled());
        assert_eq!(f.read(ONE_TIME_FILE), Some(vec![1, 1]));
        assert_eq!(f.cold_one_time(), (VaultNativeStatus::Ok, true, 1));
    }

    // A symlink value is never followed or overwritten; explicit repair fails
    // closed until the hostile entry is removed.
    let f = Fixture::new();
    let outside = f.root.join("outside");
    fs::write(&outside, [1, 1]).unwrap();
    fs::set_permissions(&outside, fs::Permissions::from_mode(0o600)).unwrap();
    std::os::unix::fs::symlink(&outside, f.directory.join(Fixture::file(ONE_TIME_FILE))).unwrap();
    assert_eq!(
        one_time(VAULT_POLICY_OP_READ, 0).0,
        VaultNativeStatus::Unavailable
    );
    assert_eq!(
        one_time(VAULT_POLICY_OP_SET, 1).0,
        VaultNativeStatus::Unavailable
    );
    assert_eq!(fs::read(&outside).unwrap(), vec![1, 1]);
    assert!(f.exists(ONE_TIME_PENDING));

    // A pending marker always means OFF and unavailable until explicit repair.
    let f = Fixture::new();
    f.write(ONE_TIME_PENDING, &[1]);
    f.write(ONE_TIME_FILE, &[1, 1]);
    assert_eq!(
        f.cold_one_time(),
        (VaultNativeStatus::Unavailable, false, 0)
    );
    assert!(!POLICY.enabled());
    assert_eq!(one_time(VAULT_POLICY_OP_SET, 0), (VaultNativeStatus::Ok, 0));
    assert!(!f.exists(ONE_TIME_PENDING));
    assert_eq!(f.read(ONE_TIME_FILE), Some(vec![1, 0]));
}

#[test]
fn each_publication_fault_point_leaves_cold_policy_off() {
    let _guard = crate::global_c_abi_test_guard();
    let cases = [
        ("before-pending-write", FaultStage::BeforeWrite, 0, false),
        ("before-pending-rename", FaultStage::BeforeRename, 0, false),
        ("after-pending-rename", FaultStage::AfterRename, 0, true),
        (
            "before-pending-sync",
            FaultStage::BeforeDirectorySync,
            0,
            true,
        ),
        ("before-value-write", FaultStage::BeforeWrite, 1, true),
        ("before-value-rename", FaultStage::BeforeRename, 1, true),
        ("after-value-rename", FaultStage::AfterRename, 1, true),
        (
            "before-value-sync",
            FaultStage::BeforeDirectorySync,
            1,
            true,
        ),
    ];
    for (label, stage, skip, pending_remains) in cases {
        let f = Fixture::new();
        let error = move || -> std::io::Result<()> { Err(std::io::Error::other(label)) };
        if skip == 0 {
            arm_fault(stage, error);
        } else {
            arm_fault_after(stage, skip, error);
        }
        assert_eq!(
            one_time(VAULT_POLICY_OP_SET, 1),
            (VaultNativeStatus::Unavailable, 0),
            "{label}"
        );
        assert!(!POLICY.enabled(), "{label}: live policy is OFF");
        assert_eq!(
            f.exists(ONE_TIME_PENDING),
            pending_remains,
            "{label}: pending marker"
        );
        // The current process remains latched unavailable.
        assert_eq!(
            one_time(VAULT_POLICY_OP_READ, 0).0,
            VaultNativeStatus::Unavailable,
            "{label}: current read"
        );
        let (status, enabled, out) = f.cold_one_time();
        assert!(!enabled && out == 0, "{label}: cold policy OFF");
        if pending_remains {
            assert_eq!(status, VaultNativeStatus::Unavailable, "{label}: cold read");
        } else {
            assert_eq!(status, VaultNativeStatus::Ok, "{label}: cold read");
        }
    }
}

#[test]
fn pre_durable_failure_keeps_live_off_and_preserves_previous_durable_value() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    assert_eq!(one_time(VAULT_POLICY_OP_SET, 1), (VaultNativeStatus::Ok, 1));
    arm_fault(FaultStage::BeforeWrite, || {
        Err(std::io::Error::other("pending write interrupted"))
    });
    assert_eq!(
        one_time(VAULT_POLICY_OP_SET, 0),
        (VaultNativeStatus::Unavailable, 0)
    );
    assert!(!POLICY.enabled());
    assert_eq!(f.read(ONE_TIME_FILE), Some(vec![1, 1]));
    assert_eq!(f.read(ONE_TIME_PENDING), None);
    // Previous acknowledged ON remains durable; the current process stays off.
    assert_eq!(f.cold_one_time(), (VaultNativeStatus::Ok, true, 1));
}

#[test]
fn failed_on_publication_keeps_pending_and_never_republishes_on() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let scan: Rc<RefCell<Option<crate::VaultNativeToken>>> = Rc::new(RefCell::new(None));
    let captured = Rc::clone(&scan);
    arm_fault_after(FaultStage::AfterRename, 1, move || {
        let begun = crate::vault_viewing_install_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        *captured.borrow_mut() = Some(begun.install);
        Ok(())
    });
    assert_eq!(
        one_time(VAULT_POLICY_OP_SET, 1),
        (VaultNativeStatus::Unavailable, 0)
    );
    assert!(!POLICY.enabled());
    assert!(f.exists(ONE_TIME_PENDING));
    assert_eq!(f.read(ONE_TIME_FILE), Some(vec![1, 1]));
    let token = scan.borrow_mut().take().unwrap();
    assert_eq!(
        crate::vault_viewing_install_cancel(token),
        VaultNativeStatus::Ok
    );
    // The next bootstrap only retries OFF; it never reads or publishes ON.
    assert_eq!(
        one_time(VAULT_POLICY_OP_READ, 0),
        (VaultNativeStatus::Unavailable, 0)
    );
    assert!(!POLICY.enabled());
    assert_eq!(
        f.cold_one_time(),
        (VaultNativeStatus::Unavailable, false, 0)
    );
}

#[test]
fn commit_faults_before_unlink_stay_off_while_post_unlink_sync_is_uncertain_commit() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    arm_fault(FaultStage::BeforeUnlink, || {
        Err(std::io::Error::other("unlink not allowed"))
    });
    assert_eq!(
        one_time(VAULT_POLICY_OP_SET, 1),
        (VaultNativeStatus::Unavailable, 0)
    );
    assert!(!POLICY.enabled());
    assert!(f.exists(ONE_TIME_PENDING));
    assert_eq!(
        f.cold_one_time(),
        (VaultNativeStatus::Unavailable, false, 0)
    );

    for stage in [
        FaultStage::AfterUnlink,
        FaultStage::BeforeCommitDirectorySync,
    ] {
        let f = Fixture::new();
        arm_fault(stage, || Err(std::io::Error::other("directory durability")));
        assert_eq!(one_time(VAULT_POLICY_OP_SET, 1), (VaultNativeStatus::Ok, 1));
        assert!(POLICY.enabled());
        assert!(!f.exists(ONE_TIME_PENDING));
        assert_eq!(f.read(ONE_TIME_FILE), Some(vec![1, 1]));
        assert_eq!(f.cold_one_time(), (VaultNativeStatus::Ok, true, 1));
        // A reboot that restores the unlinked marker may only reduce capability.
        f.write(ONE_TIME_PENDING, &[1]);
        assert_eq!(
            f.cold_one_time(),
            (VaultNativeStatus::Unavailable, false, 0)
        );
    }
}

#[test]
fn auto_lock_validates_persists_reads_back_and_fails_closed_immediately() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_READ, 0),
        (VaultNativeStatus::Ok, 30)
    );
    assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 30);
    for delay in [0, 30, 60] {
        assert_eq!(
            auto_lock(VAULT_POLICY_OP_SET, delay),
            (VaultNativeStatus::Ok, delay)
        );
        assert_eq!(f.read(AUTO_LOCK_FILE), Some(vec![1, delay as u8]));
        assert_eq!(
            crate::viewing_api::auto_lock_delay_for_test(),
            u64::from(delay)
        );
        assert_eq!(
            auto_lock(VAULT_POLICY_OP_READ, 0),
            (VaultNativeStatus::Ok, delay)
        );
    }
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_SET, 45),
        (VaultNativeStatus::InvalidInput, 0)
    );
    assert_eq!(f.read(AUTO_LOCK_FILE), Some(vec![1, 60]));
    assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 60);

    // A fresh process loads the stored value on bootstrap.
    crate::viewing_api::reset_for_test();
    assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 0);
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_BOOTSTRAP, 0),
        (VaultNativeStatus::Ok, 60)
    );
    assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 60);

    // Background ignores its old argument and uses the Rust-owned delay.
    let facts = crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE
        | crate::viewing_api::admission::VAULT_FACT_FOREGROUND;
    let left = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_BACKGROUND,
        1_000,
        facts,
        9_999,
    );
    assert_eq!(left.wake_ms, 60_000);
}

#[test]
fn repaired_auto_lock_file_is_read_again_without_a_settings_write() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    f.write(AUTO_LOCK_FILE, &[1, 45]);
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_BOOTSTRAP, 0),
        (VaultNativeStatus::Unavailable, 0)
    );
    assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 0);
    assert_eq!(
        policy_setting(
            VAULT_POLICY_SETTING_AUTO_LOCK,
            VAULT_POLICY_OP_READ_CACHED,
            0,
            0
        ),
        (VaultNativeStatus::Unavailable, 0)
    );
    fs::remove_file(f.directory.join(Fixture::file(AUTO_LOCK_FILE))).unwrap();
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_READ, 0),
        (VaultNativeStatus::Ok, 30)
    );
    assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 30);
    assert_eq!(f.read(AUTO_LOCK_FILE), None);
}

#[test]
fn failed_auto_lock_write_does_not_poison_the_next_read() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_READ, 0),
        (VaultNativeStatus::Ok, 30)
    );
    arm_fault(FaultStage::BeforeWrite, || {
        Err(std::io::Error::other("write interrupted"))
    });
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_SET, 60),
        (VaultNativeStatus::Unavailable, 0)
    );
    assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 0);
    assert_eq!(f.read(AUTO_LOCK_FILE), None);
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_READ, 0),
        (VaultNativeStatus::Ok, 30)
    );
    assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 30);
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_SET, 0),
        (VaultNativeStatus::Ok, 0)
    );
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_READ, 0),
        (VaultNativeStatus::Ok, 0)
    );
}

#[test]
fn cached_reads_never_load_files_or_change_state() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    f.write(ONE_TIME_FILE, &[1, 1]);
    assert_eq!(
        policy_setting(
            VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
            VAULT_POLICY_OP_READ_CACHED,
            0,
            0
        ),
        (VaultNativeStatus::Unavailable, 0)
    );
    assert!(!OWNER.lock().unwrap().one_time.initialized);
    assert!(!POLICY.enabled());
    assert_eq!(
        policy_setting(
            VAULT_POLICY_SETTING_AUTO_LOCK,
            VAULT_POLICY_OP_READ_CACHED,
            0,
            0
        ),
        (VaultNativeStatus::Ok, 30)
    );
    assert_eq!(
        one_time(VAULT_POLICY_OP_BOOTSTRAP, 0),
        (VaultNativeStatus::Ok, 1)
    );
    assert_eq!(
        policy_setting(
            VAULT_POLICY_SETTING_ONE_TIME_ADDRESS_VERIFICATION,
            VAULT_POLICY_OP_READ_CACHED,
            0,
            0
        ),
        (VaultNativeStatus::Ok, 1)
    );
}

#[test]
fn unreadable_auto_lock_and_write_failures_lock_immediately() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    for bytes in [
        vec![],
        vec![1],
        vec![2, 30],
        vec![1, 45],
        vec![1, 30, 0],
        b"VZAUTO1\x1e".to_vec(),
    ] {
        f.write(AUTO_LOCK_FILE, &bytes);
        assert_eq!(
            auto_lock(VAULT_POLICY_OP_BOOTSTRAP, 0),
            (VaultNativeStatus::Unavailable, 0)
        );
        assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 0);
    }
    let _ = fs::remove_file(f.directory.join(Fixture::file(AUTO_LOCK_FILE)));
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_SET, 60),
        (VaultNativeStatus::Ok, 60)
    );
    arm_fault(FaultStage::BeforeDirectorySync, || {
        Err(std::io::Error::other("write interrupted"))
    });
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_SET, 0),
        (VaultNativeStatus::Unavailable, 0)
    );
    assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 0);

    // Readback must match the requested value.
    let path = f.directory.join(Fixture::file(AUTO_LOCK_FILE));
    arm_fault(FaultStage::BeforeDirectorySync, move || {
        let _ = fs::remove_file(&path);
        Ok(())
    });
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_SET, 60),
        (VaultNativeStatus::Unavailable, 0)
    );
    assert_eq!(crate::viewing_api::auto_lock_delay_for_test(), 0);

    // The live owner locks immediately with the unreadable delay.
    crate::viewing_api::reset_for_test();
    f.write(AUTO_LOCK_FILE, &[1, 45]);
    assert_eq!(
        auto_lock(VAULT_POLICY_OP_BOOTSTRAP, 0),
        (VaultNativeStatus::Unavailable, 0)
    );
    let facts = crate::viewing_api::admission::VAULT_FACT_DEVICE_SAFE
        | crate::viewing_api::admission::VAULT_FACT_FOREGROUND;
    let left = crate::vault_lifecycle_event(
        crate::viewing_api::lifecycle::LIFECYCLE_BACKGROUND,
        1_000,
        facts,
        0,
    );
    let lock_effects = crate::viewing_api::lifecycle::LIFECYCLE_EFFECT_COVER
        | crate::viewing_api::lifecycle::LIFECYCLE_EFFECT_RETIRE
        | crate::viewing_api::lifecycle::LIFECYCLE_EFFECT_PUBLISH;
    assert_eq!(left.effects & lock_effects, lock_effects);
    assert_ne!(left.wake_ms, 60_000, "an unreadable delay grants no grace");
}

#[test]
fn storage_install_contract_rejects_bad_inputs_duplicates_and_protection_failures() {
    let _guard = crate::global_c_abi_test_guard();
    crate::storage::reset_for_test();
    let invalid = crate::vault_policy_setting_logged(0, 0, 0, 0, 0);
    assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
    assert_eq!(invalid.value, 0);
    let invalid = crate::vault_policy_setting_logged(1, 0, 0, 0, 0);
    assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);

    let mut nonce = [0u8; 16];
    getrandom::fill(&mut nonce).unwrap();
    let root = std::env::temp_dir().join(format!("vault-install-{}", hex::encode(nonce)));
    fs::create_dir_all(&root).unwrap();
    let directory = root.join("policy");
    let path = {
        use std::os::unix::ffi::OsStrExt;
        directory.as_os_str().as_bytes().to_vec()
    };
    // SAFETY: path is live for this call; invalid area is refused.
    assert_eq!(
        unsafe { crate::vault_storage_install(9, path.as_ptr(), path.len(), std::ptr::null()) },
        VaultNativeStatus::InvalidInput
    );
    // A half protection descriptor is invalid input.
    let half = crate::storage::VaultStorageProtection {
        context: std::ptr::null_mut(),
        apply: Some(unavailable_protection),
        verify: None,
    };
    // SAFETY: path and &half are live for this call.
    assert_eq!(
        unsafe {
            crate::vault_storage_install(
                crate::storage::VAULT_STORAGE_AREA_POLICY,
                path.as_ptr(),
                path.len(),
                &half,
            )
        },
        VaultNativeStatus::InvalidInput
    );
    // A failing protection callback refuses directory creation.
    let failing = crate::storage::VaultStorageProtection {
        context: std::ptr::null_mut(),
        apply: Some(unavailable_protection),
        verify: Some(unavailable_protection),
    };
    // SAFETY: path and &failing are live for this call.
    assert_eq!(
        unsafe {
            crate::vault_storage_install(
                crate::storage::VAULT_STORAGE_AREA_POLICY,
                path.as_ptr(),
                path.len(),
                &failing,
            )
        },
        VaultNativeStatus::Unavailable
    );
    // Install succeeds once and refuses a duplicate.
    // SAFETY: path is live for this call.
    assert_eq!(
        unsafe {
            crate::vault_storage_install(
                crate::storage::VAULT_STORAGE_AREA_POLICY,
                path.as_ptr(),
                path.len(),
                std::ptr::null(),
            )
        },
        VaultNativeStatus::Ok
    );
    // SAFETY: path is live for this call.
    assert_eq!(
        unsafe {
            crate::vault_storage_install(
                crate::storage::VAULT_STORAGE_AREA_POLICY,
                path.as_ptr(),
                path.len(),
                std::ptr::null(),
            )
        },
        VaultNativeStatus::Pending
    );
    let _ = fs::remove_dir_all(&root);
}

unsafe extern "C" fn unavailable_protection(
    _context: *mut std::ffi::c_void,
    _path: *const std::ffi::c_char,
    _directory: u32,
) -> u32 {
    1
}
