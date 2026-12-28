use super::*;
use crate::storage::{VAULT_STORAGE_AREA_VAULT, files::FaultStage};
use std::{fs, os::unix::fs::PermissionsExt, path::PathBuf};

struct Fixture {
    root: PathBuf,
    directory: PathBuf,
}

impl Fixture {
    fn new() -> Self {
        let mut nonce = [0u8; 16];
        getrandom::fill(&mut nonce).unwrap();
        let root = std::env::temp_dir().join(format!("vault-wallet-{}", hex::encode(nonce)));
        fs::create_dir_all(&root).unwrap();
        let directory = root.join("vault-root-v1");
        crate::storage::reset_for_test();
        use std::os::unix::ffi::OsStrExt;
        let path = directory.as_os_str().as_bytes().to_vec();
        // SAFETY: path is live for this call and Android-style null protection is
        // valid on the host test target.
        let status = unsafe {
            crate::vault_storage_install(
                VAULT_STORAGE_AREA_VAULT,
                path.as_ptr(),
                path.len(),
                std::ptr::null(),
            )
        };
        assert_eq!(status, crate::native_api::VaultNativeStatus::Ok);
        Self { root, directory }
    }

    fn store(&self, name: &str, bytes: &[u8]) {
        let path = self.directory.join(name);
        fs::write(&path, bytes).unwrap();
        fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).unwrap();
    }

    fn path(&self, name: &str) -> PathBuf {
        self.directory.join(name)
    }

    fn read(&self, name: &str) -> Option<Vec<u8>> {
        fs::read(self.directory.join(name)).ok()
    }

    fn document(store_id: &[u8; 16]) -> Vec<u8> {
        let mut bytes = vec![7u8; DOCUMENT_BYTES];
        bytes[12..28].copy_from_slice(store_id);
        bytes
    }
}

impl Drop for Fixture {
    fn drop(&mut self) {
        crate::storage::reset_for_test();
        let _ = fs::remove_dir_all(&self.root);
    }
}

fn id(byte: u8) -> [u8; 16] {
    [byte; 16]
}

#[test]
fn storage_full_preserves_attempts_and_does_not_clear_uncertain_publication() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let original = Fixture::document(&id(1));
    let updated = Fixture::document(&id(2));
    let attempts = vec![3; COUNTER_BYTES];
    f.store("wallets.bin", &original);
    f.store("attempts.bin", &attempts);
    crate::storage::with_wallet(|files| {
        let full = || Err(io::Error::from_raw_os_error(libc::ENOSPC));
        crate::storage::files::arm_fault(FaultStage::BeforeRename, full);
        assert!(files.persist_counter(&[4; COUNTER_BYTES]).is_err());
        assert_eq!(crate::vault_take_storage_full_notice(), 1);
        assert_eq!(f.read("attempts.bin").unwrap(), attempts);
        assert_eq!(f.read("wallets.bin").unwrap(), original);
        assert!(!files.is_uncertain());

        crate::storage::files::arm_fault(FaultStage::BeforeDirectorySync, full);
        assert!(files.persist_document(&updated).is_err());
        assert_eq!(crate::vault_take_storage_full_notice(), 1);
        assert!(files.is_uncertain());
        assert!(files.persist_document(&original).is_err());
        assert_eq!(f.read("wallets.bin").unwrap(), updated);
        assert_eq!(f.read("attempts.bin").unwrap(), attempts);
        assert_eq!(crate::vault_take_storage_full_notice(), 0);
        Ok(())
    })
    .unwrap();
}

#[test]
fn prepare_finish_and_create_document_keep_the_exact_journal() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let store_id = id(9);
    crate::storage::with_wallet(|files| files.prepare_root(&store_id)).unwrap();
    assert_eq!(
        f.read("root.prepare"),
        Some(b"VVMINIT1\x00".iter().copied().chain(store_id).collect())
    );
    crate::storage::with_wallet(|files| {
        assert_eq!(
            files.observe(RootFact::Absent).state,
            OrphanState::PrepareOnly
        );
        assert_eq!(
            files.observe(RootFact::Keychain).state,
            OrphanState::RootOnly
        );
        files.finish_root(&store_id)
    })
    .unwrap();
    let document = Fixture::document(&store_id);
    crate::storage::with_wallet(|files| files.create_document(&document, &store_id)).unwrap();
    assert_eq!(f.read("root.prepare"), None);
    assert_eq!(f.read("wallets.bin"), Some(document));
    crate::storage::with_wallet(|files| {
        assert_eq!(
            files.observe(RootFact::Absent).state,
            OrphanState::DocumentOnly
        );
        assert_eq!(files.observe(RootFact::Keychain).state, OrphanState::Both);
        Ok(())
    })
    .unwrap();
}

#[test]
fn finish_root_if_present_and_clear_prepare_only_require_exact_store_id() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let store_id = id(3);
    crate::storage::with_wallet(|files| files.finish_root_if_present(&store_id)).unwrap();
    crate::storage::with_wallet(|files| files.prepare_root(&store_id)).unwrap();
    crate::storage::with_wallet(|files| {
        assert!(files.finish_root_if_present(&id(4)).is_err());
        assert!(files.clear_prepare_only(true).is_err());
        Ok(())
    })
    .unwrap();
    crate::storage::with_wallet(|files| files.finish_root_if_present(&store_id)).unwrap();
    assert_eq!(f.read("root.prepare").unwrap()[8], 1);
    crate::storage::with_wallet(|files| files.clear_prepare_only(false)).unwrap();
    assert_eq!(f.read("root.prepare"), None);
    crate::storage::with_wallet(|files| files.prepare_root(&id(5))).unwrap();
    crate::storage::with_wallet(|files| files.finish_root_if_present(&id(5))).unwrap();
    crate::storage::with_wallet(|files| files.create_document(&Fixture::document(&id(5)), &id(5)))
        .unwrap();
}

#[test]
fn invalid_journal_shape_and_document_store_id_are_refused() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let mut bad = vec![0u8; JOURNAL_BYTES];
    bad[..8].copy_from_slice(b"BADMAGIC");
    f.store("root.prepare", &bad);
    crate::storage::with_wallet(|files| {
        assert_eq!(files.observe(RootFact::Absent).state, OrphanState::Corrupt);
        Ok(())
    })
    .unwrap();
    f.store("root.prepare", &[0u8; JOURNAL_BYTES]);
    crate::storage::with_wallet(|files| {
        assert!(files.finish_root(&id(1)).is_err());
        Ok(())
    })
    .unwrap();
    fs::remove_file(f.directory.join("root.prepare")).unwrap();
    crate::storage::with_wallet(|files| {
        assert!(
            files
                .create_document(&Fixture::document(&id(2)), &id(3))
                .is_err()
        );
        assert!(files.create_document(&[0u8; 10], &id(2)).is_err());
        Ok(())
    })
    .unwrap();
}

#[test]
fn uncertain_writer_refuses_mutation_until_an_empty_store_is_reconciled() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    crate::storage::with_wallet(|files| {
        files.latch_uncertainty();
        assert!(files.prepare_root(&id(1)).is_err());
        files.reconcile_empty()?;
        assert!(!files.is_uncertain());
        files.latch_uncertainty();
        Ok(())
    })
    .unwrap();
    f.store("root.bin", &[1u8; ROOT_RECORD_BYTES]);
    crate::storage::with_wallet(|files| {
        assert!(files.reconcile_empty().is_err());
        assert!(files.is_uncertain());
        Ok(())
    })
    .unwrap();
}

#[test]
fn observe_contract_table_covers_key_root_document_counter_and_journal() {
    let _guard = crate::global_c_abi_test_guard();
    for fact in [RootFact::Absent, RootFact::Keychain, RootFact::WrappedKey] {
        for root_record in [false, true] {
            for document_present in [false, true] {
                for counter_present in [false, true] {
                    for journal_state in ["none", "pending", "finished"] {
                        let f = Fixture::new();
                        if root_record {
                            f.store("root.bin", &valid_root_record());
                        }
                        if document_present {
                            f.store("wallets.bin", &Fixture::document(&id(8)));
                        }
                        if counter_present {
                            f.store("attempts.bin", &[3u8; COUNTER_BYTES]);
                        }
                        let journal = match journal_state {
                            "none" => None,
                            "pending" => Some(WalletFiles::journal_bytes(&id(8), false)),
                            "finished" => Some(WalletFiles::journal_bytes(&id(8), true)),
                            _ => unreachable!(),
                        };
                        if let Some(bytes) = journal {
                            f.store("root.prepare", &bytes);
                        }
                        let observed =
                            crate::storage::with_wallet(|files| Ok(files.observe(fact))).unwrap();
                        let pending = journal_state == "pending";
                        let finished = journal_state == "finished";
                        let mut expected = match (
                            fact,
                            root_record,
                            document_present,
                            counter_present,
                            journal_state,
                        ) {
                            // No root fact: lost key/record custody stays missing; a
                            // finished journal without document/counter/record is the
                            // resumable step before the first document.
                            (RootFact::Absent, _, true, _, _) => OrphanState::DocumentOnly,
                            (RootFact::Absent, true, false, _, _) => OrphanState::CustodyMissing,
                            (RootFact::Absent, false, false, false, "pending" | "finished") => {
                                OrphanState::PrepareOnly
                            }
                            (RootFact::Absent, false, false, false, "none") => OrphanState::Absent,
                            (RootFact::Absent, false, false, true, _) => OrphanState::Unavailable,
                            // External Keychain root: a document-less, counter-free
                            // store is resumable setup, with or without a journal. A
                            // surviving counter makes a missing document lost custody.
                            (RootFact::Keychain, _, true, _, "pending") => OrphanState::Corrupt,
                            (RootFact::Keychain, _, true, _, _) => OrphanState::Both,
                            (RootFact::Keychain, _, false, false, _) => OrphanState::RootOnly,
                            (RootFact::Keychain, _, false, true, _) => OrphanState::CustodyMissing,
                            // Wrapped root: root.bin must exist. A missing document next
                            // to root.bin with a counter or absent journal is lost custody.
                            (RootFact::WrappedKey, true, true, _, "pending") => {
                                OrphanState::Corrupt
                            }
                            (RootFact::WrappedKey, true, true, _, _) => OrphanState::Both,
                            (RootFact::WrappedKey, true, false, false, "pending" | "finished") => {
                                OrphanState::RootOnly
                            }
                            (RootFact::WrappedKey, true, false, _, _) => {
                                OrphanState::CustodyMissing
                            }
                            (RootFact::WrappedKey, false, true, _, "pending") => {
                                OrphanState::Corrupt
                            }
                            (RootFact::WrappedKey, false, true, _, _) => {
                                OrphanState::CustodyMissing
                            }
                            (RootFact::WrappedKey, false, false, false, "pending") => {
                                OrphanState::InterruptedSetup
                            }
                            (RootFact::WrappedKey, false, false, _, "finished") => {
                                OrphanState::Corrupt
                            }
                            (RootFact::WrappedKey, false, false, _, _) => OrphanState::Unavailable,
                            _ => unreachable!(),
                        };
                        if document_present && pending {
                            expected = OrphanState::Corrupt;
                        }
                        assert_eq!(
                            observed.state, expected,
                            "fact={fact:?} record={root_record} doc={document_present} counter={counter_present} journal={journal_state}"
                        );
                        let expected_flags = (if root_record { OBSERVE_ROOT_RECORD } else { 0 })
                            | (if document_present {
                                OBSERVE_DOCUMENT
                            } else {
                                0
                            })
                            | (if counter_present { OBSERVE_COUNTER } else { 0 })
                            | (if pending { OBSERVE_JOURNAL_PENDING } else { 0 })
                            | (if finished {
                                OBSERVE_JOURNAL_FINISHED
                            } else {
                                0
                            });
                        assert_eq!(
                            observed.flags, expected_flags,
                            "flags fact={fact:?} record={root_record} doc={document_present} counter={counter_present} journal={journal_state}"
                        );
                    }
                }
            }
        }
    }
}

fn valid_root_record() -> Vec<u8> {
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
fn observe_distinguishes_wrapped_setup_states_and_root_record_reads() {
    let _guard = crate::global_c_abi_test_guard();
    // Wrapped key + document without root.bin is custody missing.
    let f = Fixture::new();
    f.store("wallets.bin", &Fixture::document(&id(4)));
    crate::storage::with_wallet(|files| {
        let observed = files.observe(RootFact::WrappedKey);
        assert_eq!(observed.state, OrphanState::CustodyMissing);
        assert_eq!(observed.flags, OBSERVE_DOCUMENT);
        Ok(())
    })
    .unwrap();
    // Key alone without a pending journal is not cleanable; key + pending
    // journal is the only interrupted-setup cleanup case.
    let _f = Fixture::new();
    crate::storage::with_wallet(|files| {
        let observed = files.observe(RootFact::WrappedKey);
        assert_eq!(observed.state, OrphanState::Unavailable);
        assert_eq!(observed.flags, 0);
        Ok(())
    })
    .unwrap();
    let _f = Fixture::new();
    crate::storage::with_wallet(|files| files.prepare_root(&id(4))).unwrap();
    crate::storage::with_wallet(|files| {
        let observed = files.observe(RootFact::WrappedKey);
        assert_eq!(observed.state, OrphanState::InterruptedSetup);
        assert_eq!(observed.flags, OBSERVE_JOURNAL_PENDING);
        Ok(())
    })
    .unwrap();
    // A finished journal without root.bin is corrupt; a stray counter blocks cleanup.
    let _f = Fixture::new();
    crate::storage::with_wallet(|files| files.prepare_root(&id(4))).unwrap();
    crate::storage::with_wallet(|files| files.finish_root(&id(4))).unwrap();
    crate::storage::with_wallet(|files| {
        let observed = files.observe(RootFact::WrappedKey);
        assert_eq!(observed.state, OrphanState::Corrupt);
        assert_eq!(observed.flags, OBSERVE_JOURNAL_FINISHED);
        Ok(())
    })
    .unwrap();
    let f = Fixture::new();
    crate::storage::with_wallet(|files| files.prepare_root(&id(4))).unwrap();
    f.store("attempts.bin", &[3u8; COUNTER_BYTES]);
    crate::storage::with_wallet(|files| {
        let observed = files.observe(RootFact::WrappedKey);
        assert_eq!(observed.state, OrphanState::Unavailable);
        assert_eq!(observed.flags, OBSERVE_COUNTER | OBSERVE_JOURNAL_PENDING);
        Ok(())
    })
    .unwrap();
    // Wrapped root record + document is complete; pending journal with document
    // is inconsistent; the uncertainty latch has its own state.
    let f = Fixture::new();
    let record = valid_root_record();
    f.store("root.bin", &record);
    f.store("wallets.bin", &Fixture::document(&id(4)));
    crate::storage::with_wallet(|files| {
        let observed = files.observe(RootFact::WrappedKey);
        assert_eq!(observed.state, OrphanState::Both);
        assert_eq!(observed.flags, OBSERVE_ROOT_RECORD | OBSERVE_DOCUMENT);
        assert_eq!(
            files
                .read_root_record()
                .unwrap()
                .map(|value| value.to_vec()),
            Some(record.clone())
        );
        files.latch_uncertainty();
        let uncertain = files.observe(RootFact::WrappedKey);
        assert_eq!(uncertain.state, OrphanState::Uncertain);
        assert_eq!(
            uncertain.flags,
            OBSERVE_ROOT_RECORD | OBSERVE_DOCUMENT | OBSERVE_UNCERTAIN
        );
        Ok(())
    })
    .unwrap();
    // Malformed root record/journal are corrupt, while a vanished directory is
    // unavailable rather than corrupt.
    let f = Fixture::new();
    f.store("root.bin", &[1u8; ROOT_RECORD_BYTES]);
    crate::storage::with_wallet(|files| {
        assert_eq!(
            files.observe(RootFact::WrappedKey).state,
            OrphanState::Corrupt
        );
        Ok(())
    })
    .unwrap();
    let f = Fixture::new();
    crate::storage::with_wallet(|files| files.prepare_root(&id(4))).unwrap();
    f.store("root.prepare", &[0u8; JOURNAL_BYTES]);
    crate::storage::with_wallet(|files| {
        assert_eq!(files.observe(RootFact::Absent).state, OrphanState::Corrupt);
        Ok(())
    })
    .unwrap();
    let f = Fixture::new();
    fs::rename(&f.directory, f.root.join("gone")).unwrap();
    crate::storage::with_wallet(|files| {
        assert_eq!(
            files.observe(RootFact::Absent).state,
            OrphanState::Unavailable
        );
        Ok(())
    })
    .unwrap();
}

#[test]
fn root_record_write_requires_empty_store_and_matching_pending_journal() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let old = valid_root_record();
    let mut new = valid_root_record();
    new[50] ^= 1;
    let store_id = id(7);
    // A live document refuses any wrapped root replacement.
    f.store("root.bin", &old);
    f.store("wallets.bin", &Fixture::document(&store_id));
    crate::storage::with_wallet(|files| {
        assert!(files.write_root_record(&new, &store_id).is_err());
        Ok(())
    })
    .unwrap();
    assert_eq!(f.read("root.bin"), Some(old.clone()));
    // Existing root.bin without a pending journal is also refused unchanged.
    let f = Fixture::new();
    f.store("root.bin", &old);
    crate::storage::with_wallet(|files| {
        assert!(files.write_root_record(&new, &store_id).is_err());
        Ok(())
    })
    .unwrap();
    assert_eq!(f.read("root.bin"), Some(old.clone()));
    // A pending journal for another store id cannot replace the root.
    crate::storage::with_wallet(|files| files.prepare_root(&id(8))).unwrap();
    crate::storage::with_wallet(|files| {
        assert!(files.write_root_record(&new, &store_id).is_err());
        Ok(())
    })
    .unwrap();
    assert_eq!(f.read("root.bin"), Some(old));
    // Matching pending journal writes, reads back and finishes the journal.
    let f = Fixture::new();
    crate::storage::with_wallet(|files| files.prepare_root(&store_id)).unwrap();
    crate::storage::with_wallet(|files| files.write_root_record(&new, &store_id)).unwrap();
    assert_eq!(f.read("root.bin"), Some(new));
    assert_eq!(f.read("root.prepare").unwrap()[8], 1);
    assert!(!crate::storage::with_wallet(|files| Ok(files.is_uncertain())).unwrap());
}

#[test]
fn journal_write_fault_before_rename_leaves_no_journal() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    crate::storage::files::arm_fault(FaultStage::BeforeRename, || {
        Err(io::Error::other("injected"))
    });
    crate::storage::with_wallet(|files| {
        assert!(files.prepare_root(&id(1)).is_err());
        assert_eq!(files.observe(RootFact::Absent).state, OrphanState::Absent);
        Ok(())
    })
    .unwrap();
    assert_eq!(f.read("root.prepare"), None);
}

#[test]
fn root_record_write_rejects_wrong_store_id_without_root_and_finished_journal() {
    let _guard = crate::global_c_abi_test_guard();
    let f = Fixture::new();
    let record = valid_root_record();
    crate::storage::with_wallet(|files| files.prepare_root(&id(7))).unwrap();
    crate::storage::with_wallet(|files| {
        assert!(files.write_root_record(&record, &id(8)).is_err());
        Ok(())
    })
    .unwrap();
    assert_eq!(f.read("root.bin"), None);
    assert_eq!(
        &f.read("root.prepare").unwrap()[..9],
        b"VVMINIT1\x00".as_slice()
    );
    // An already finished journal is not a pending root-record authorization.
    crate::storage::with_wallet(|files| files.finish_root(&id(7))).unwrap();
    crate::storage::with_wallet(|files| {
        assert!(files.write_root_record(&record, &id(7)).is_err());
        Ok(())
    })
    .unwrap();
    assert_eq!(f.read("root.bin"), None);
    assert_eq!(
        &f.read("root.prepare").unwrap()[..9],
        b"VVMINIT1\x01".as_slice()
    );
}

#[test]
fn journal_and_document_write_faults_read_back_and_latch_after_rename() {
    use crate::storage::files::arm_fault_after;
    let _guard = crate::global_c_abi_test_guard();
    // Before the journal rename no uncertainty is latched and no journal exists.
    let f = Fixture::new();
    crate::storage::with_wallet(|files| files.prepare_root(&id(3))).unwrap();
    let _ = f;
    let f = Fixture::new();
    crate::storage::files::arm_fault(FaultStage::BeforeRename, || {
        Err(io::Error::other("journal before rename"))
    });
    crate::storage::with_wallet(|files| {
        assert!(files.prepare_root(&id(3)).is_err());
        assert!(!files.is_uncertain());
        Ok(())
    })
    .unwrap();
    assert_eq!(f.read("root.prepare"), None);
    // After the journal rename a failed sync latches uncertainty and the file exists.
    let f = Fixture::new();
    arm_fault_after(FaultStage::AfterRename, 0, || {
        Err(io::Error::other("journal after rename"))
    });
    crate::storage::with_wallet(|files| {
        assert!(files.prepare_root(&id(3)).is_err());
        assert!(files.is_uncertain());
        Ok(())
    })
    .unwrap();
    assert!(f.read("root.prepare").is_some());
    // A journal readback mismatch also latches uncertainty.
    let f = Fixture::new();
    let path = f.path("root.prepare");
    arm_fault_after(FaultStage::AfterRename, 0, move || {
        fs::write(&path, vec![9u8; JOURNAL_BYTES])
    });
    crate::storage::with_wallet(|files| {
        assert!(files.prepare_root(&id(3)).is_err());
        assert!(files.is_uncertain());
        Ok(())
    })
    .unwrap();
    // Document write fault after rename and bad readback latch uncertainty.
    let _f = Fixture::new();
    crate::storage::with_wallet(|files| files.prepare_root(&id(5))).unwrap();
    crate::storage::with_wallet(|files| files.finish_root(&id(5))).unwrap();
    arm_fault_after(FaultStage::AfterRename, 0, || {
        Err(io::Error::other("document after rename"))
    });
    crate::storage::with_wallet(|files| {
        assert!(
            files
                .create_document(&Fixture::document(&id(5)), &id(5))
                .is_err()
        );
        assert!(files.is_uncertain());
        Ok(())
    })
    .unwrap();
    let f = Fixture::new();
    crate::storage::with_wallet(|files| files.prepare_root(&id(5))).unwrap();
    crate::storage::with_wallet(|files| files.finish_root(&id(5))).unwrap();
    let path = f.path("wallets.bin");
    arm_fault_after(FaultStage::AfterRename, 0, move || {
        fs::write(&path, vec![0u8; DOCUMENT_BYTES])
    });
    crate::storage::with_wallet(|files| {
        assert!(
            files
                .create_document(&Fixture::document(&id(5)), &id(5))
                .is_err()
        );
        assert!(files.is_uncertain());
        Ok(())
    })
    .unwrap();
}

#[test]
fn finish_root_variants_read_back_and_latch_after_rename() {
    use crate::storage::files::arm_fault_after;
    let _guard = crate::global_c_abi_test_guard();
    for via_finish_root in [false, true] {
        let f = Fixture::new();
        crate::storage::with_wallet(|files| files.prepare_root(&id(6))).unwrap();
        arm_fault_after(FaultStage::AfterRename, 0, || {
            Err(io::Error::other("finish root write failure"))
        });
        crate::storage::with_wallet(|files| {
            let result = if via_finish_root {
                files.finish_root(&id(6))
            } else {
                files.finish_root_if_present(&id(6))
            };
            assert!(result.is_err());
            assert!(files.is_uncertain());
            Ok(())
        })
        .unwrap();
        let _ = f;
    }
    // Readback mismatch on the finished journal also latches uncertainty.
    let f = Fixture::new();
    crate::storage::with_wallet(|files| files.prepare_root(&id(6))).unwrap();
    let path = f.path("root.prepare");
    arm_fault_after(FaultStage::AfterRename, 0, move || {
        fs::write(&path, vec![0u8; JOURNAL_BYTES])
    });
    crate::storage::with_wallet(|files| {
        assert!(files.finish_root(&id(6)).is_err());
        assert!(files.is_uncertain());
        Ok(())
    })
    .unwrap();
}
