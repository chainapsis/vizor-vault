use super::*;
use vizor_vault_store::multi_wallet::AttemptKind;

pub(super) fn reserve(f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    if !f[1].is_empty() || !f[2].is_empty() {
        return Err(MultiWalletError::InvalidInput);
    }
    // Each one-use grant is bound to its intent.
    let read_intent = if f[7] == [7] {
        let intent: [u8; 33] = f[4]
            .try_into()
            .map_err(|_| MultiWalletError::InvalidInput)?;
        if !matches!(
            intent[0],
            READ_ORDINARY_SIGN
                | READ_SHARED_SPEND_FINISH
                | READ_SIGNING_ROUND_FINISH
                | READ_PQ_ACCOUNT_QR
        ) || intent[1..] == EMPTY_TOKEN
        {
            return Err(MultiWalletError::InvalidInput);
        }
        Some(intent)
    } else {
        None
    };
    let kind = match f[7] {
        [ENTRY_UNLOCK] => AttemptKind::Unlock,
        [ENTRY_ADD] | [ENTRY_ADD, 1] | [ENTRY_NEW_PASSCODE] => AttemptKind::Duplicate,
        [ENTRY_OLD_PASSCODE] => AttemptKind::Change,
        [ENTRY_DELETE] => AttemptKind::Delete,
        [7] | [8] | [9] => AttemptKind::Reauthorize,
        _ => return Err(MultiWalletError::InvalidInput),
    };
    let root = RootRecord::from_protected_record(f[0])?;
    let now = clock(f[5])?;
    let session_fence = if f[6].len() == 8 {
        Some(f[6].try_into().expect("fixed selected session epoch"))
    } else {
        None
    };
    // The reservation, counter write and readback are one GATE-held step.
    // Storage leaf locks are taken only below GATE and never held across it;
    // only file-protection callbacks run inside, with no re-entry or thread hop.
    let mut gate = gate()?;
    if gate.busy
        || gate.entry.is_some()
        || gate.addition.is_some()
        || gate.read.is_some()
        || workers_pending()
    {
        return Err(MultiWalletError::AttemptInProgress);
    }
    let document_bytes = match crate::storage::with_wallet(|files| {
        let uncertain = files.is_uncertain();
        match files.document() {
            Ok(Some(bytes)) => Ok(Ok(bytes)),
            Ok(None) => Ok(Err(false)),
            Err(error)
                if !uncertain && crate::storage::files::Directory::structural_error(&error) =>
            {
                Ok(Err(true))
            }
            Err(error) => Err(error),
        }
    }) {
        Ok(Ok(bytes)) => bytes,
        Ok(Err(true)) => return Ok(response(CORRUPT, 0, &EMPTY_TOKEN, &[], &[], &[])),
        _ => return Err(MultiWalletError::InvalidDocument),
    };
    let document = match VaultDocument::open(&root, &document_bytes[..]) {
        Ok(document) => document,
        Err(
            MultiWalletError::InvalidDocument
            | MultiWalletError::UnsupportedFormat
            | MultiWalletError::AuthenticationFailed
            | MultiWalletError::InvalidRoot,
        ) => return Ok(response(CORRUPT, 0, &EMPTY_TOKEN, &[], &[], &[])),
        Err(error) => return Err(error),
    };
    // Only after authenticating the document, an unusable counter is treated
    // as lost. Re-read once inside the storage lock before unlinking it.
    let stored_counter = crate::storage::with_wallet(|files| files.counter_or_lost())
        .map_err(|_| MultiWalletError::InvalidDocument)?;
    let mut budget = AttemptBudget::restore(
        &root,
        stored_counter.as_ref().map(|value| &value[..]),
        document.occupied() != 0,
        now,
    )?;
    if stored_counter.is_none() && document.occupied() != 0 {
        // Persist loss recovery before showing the delay. Recreating this checkpoint on
        // every retry would restart the maximum wait forever, even without a reboot.
        let sealed = budget.seal(&root)?;
        crate::storage::with_wallet(|files| files.persist_counter(&sealed))
            .map_err(|_| MultiWalletError::InvalidDocument)?;
        return Ok(response(
            DELAYED,
            vizor_vault_store::multi_wallet::FAILURE_DECAY_MS,
            &EMPTY_TOKEN,
            &sealed,
            &[],
            &[],
        ));
    }
    let reservation = match budget.begin(kind, now, &root) {
        Ok(reservation) => reservation,
        Err(MultiWalletError::Delayed(remaining)) => {
            // restore/begin may have rebased this wait after reboot or clock rollback.
            // Persist the new checkpoint before reporting the delay.
            let sealed = budget.seal(&root)?;
            crate::storage::with_wallet(|files| files.persist_counter(&sealed))
                .map_err(|_| MultiWalletError::InvalidDocument)?;
            return Ok(response(
                DELAYED,
                remaining,
                &EMPTY_TOKEN,
                &sealed,
                &[],
                &[],
            ));
        }
        Err(error) => return Err(error),
    };
    let operation = match f[7] {
        [ENTRY_UNLOCK] => {
            Operation::Open(selection::begin_setup().map_err(|_| MultiWalletError::StaleSelection)?)
        }
        [ENTRY_ADD] | [ENTRY_ADD, 1] => {
            let ticket = if document.occupied() == 0 {
                selection::begin_setup()
            } else {
                selection::take_addition_setup()
            }
            .map_err(|_| MultiWalletError::StaleSelection)?;
            let lifetime = if f[7] == [ENTRY_ADD, 1] {
                AdditionLifetime::RecoveryOwner
            } else {
                AdditionLifetime::Immediate
            };
            Operation::Add(ticket, lifetime)
        }
        [ENTRY_OLD_PASSCODE] => {
            let action = selection::begin_action().map_err(|_| MultiWalletError::StaleSelection)?;
            if !selection::document_is_current(&action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            Operation::BeginChange(action)
        }
        [ENTRY_NEW_PASSCODE] => {
            let (handle, auth) = gate
                .change
                .as_ref()
                .ok_or(MultiWalletError::StaleSelection)?;
            if f[6] != handle.bytes || !selection::document_is_current(&auth.action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            let (_, auth) = gate.change.take().ok_or(MultiWalletError::StaleSelection)?;
            Operation::Change(auth)
        }
        [ENTRY_DELETE] => {
            let action = selection::begin_action().map_err(|_| MultiWalletError::StaleSelection)?;
            if !selection::document_is_current(&action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            Operation::Remove(action)
        }
        [7] => {
            let action = selection::begin_read_authorization(f[6])?;
            if !selection::document_is_current(&action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            Operation::Reauthorize(ReadAuthorization {
                action,
                intent: read_intent.ok_or(MultiWalletError::InvalidInput)?,
                deadline: Instant::now() + SESSION_TIMEOUT,
            })
        }
        [8] => {
            let action = selection::begin_read_authorization(f[6])?;
            if !selection::document_is_current(&action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            let export = crate::export_api::capture_account_authorization(f[4])
                .map_err(|_| MultiWalletError::StaleSelection)?;
            if !selection::action_is_current(&action) {
                return Err(MultiWalletError::StaleSelection);
            }
            Operation::VerifyAccountReveal(action, export)
        }
        [9] => {
            let action = selection::begin_read_authorization(f[6])?;
            if !selection::document_is_current(&action, &document) {
                return Err(MultiWalletError::StaleSelection);
            }
            let authorization = crate::network_api::capture_switch_authorization(f[4])
                .map_err(|_| MultiWalletError::StaleSelection)?;
            if !selection::action_is_current(&action) {
                return Err(MultiWalletError::StaleSelection);
            }
            Operation::VerifyNetworkSwitch(action, authorization)
        }
        _ => return Err(MultiWalletError::InvalidDocument),
    };
    let checkpoint = reservation.checkpoint().to_vec();
    crate::storage::with_wallet(|files| files.persist_counter(&checkpoint))
        .map_err(|_| MultiWalletError::InvalidDocument)?;
    let handle = token()?;
    let result = response(OK, 0, &handle.bytes, &checkpoint, &[], &[]);
    gate.entry_deadline = Some(match &operation {
        Operation::Change(auth) => auth.deadline,
        Operation::Reauthorize(auth) => auth.deadline,
        Operation::VerifyAccountReveal(_, export) => export.deadline(),
        Operation::VerifyNetworkSwitch(_, authorization) => authorization.deadline(),
        _ => Instant::now() + SESSION_TIMEOUT,
    });
    gate.entry = Some((
        handle,
        Entry::Reserved(Reserved {
            snapshot: document_bytes,
            budget,
            reservation,
            operation,
            session_fence,
        }),
    ));
    Ok(result)
}

pub(super) fn probe(f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    if !f[1].is_empty() || !f[2].is_empty() {
        return Err(MultiWalletError::InvalidInput);
    }
    let (_worker, epoch, handle, entry) = claim(f[6])?;
    let Entry::Reserved(mut reserved) = entry else {
        if retire_claim(epoch, handle, entry)? {
            return pending_reply(f[6]);
        }
        return Err(MultiWalletError::InvalidAttempt);
    };
    let result = (|| {
        let (stored_document, stored_counter) =
            crate::storage::with_wallet(|files| Ok((files.document_required()?, files.counter()?)))
                .map_err(|_| MultiWalletError::InvalidDocument)?;
        if reserved.snapshot[..] != stored_document[..] {
            return Err(MultiWalletError::StaleSelection);
        }
        let stored_counter = stored_counter.ok_or(MultiWalletError::InvalidAttempt)?;
        let root = RootRecord::from_protected_record(f[0])?;
        let (mut document, committed) = VaultDocument::open_committed(&root, &stored_document[..])?;
        let mut attempt = reserved
            .budget
            .acknowledge_reserved(reserved.reservation, &stored_counter[..])?;
        let pin = Passcode::from_bytes(f[3])?;
        let publication = match reserved.operation {
            Operation::Open(ticket) => match document.unlock(&pin, &mut attempt) {
                Ok(opened) => Publication::Open(
                    ticket,
                    opened,
                    Proof {
                        draft: None,
                        pending: None,
                        committed: Some(committed),
                    },
                ),
                Err(error) => Publication::Failure(error, None),
            },
            Operation::Add(ticket, lifetime) => match document.prepare_add(&pin, &mut attempt) {
                Ok(prepared) if selection::setup_is_current(&ticket) => {
                    Publication::AdditionAuthorization(ticket, prepared, lifetime)
                }
                Ok(_) => Publication::Failure(MultiWalletError::StaleSelection, None),
                Err(MultiWalletError::DuplicatePasscode) if document.occupied() != 0 => {
                    Publication::AdditionRetry(MultiWalletError::DuplicatePasscode, ticket)
                }
                Err(error) => Publication::Failure(error, None),
            },
            Operation::BeginChange(action) => {
                match document.begin_passcode_change(action.selection(), &pin, &mut attempt) {
                    Ok(change) => Publication::ChangeAuthorization(Authorization {
                        action,
                        change,
                        deadline: Instant::now() + SESSION_TIMEOUT,
                    }),
                    Err(error) => Publication::Failure(error, None),
                }
            }
            Operation::Change(mut auth) => match selection::finish_passcode_change(
                &auth.action,
                &mut document,
                &mut auth.change,
                &pin,
                &mut attempt,
            ) {
                Ok(replacement) => Publication::Changed(
                    auth.action,
                    replacement,
                    Proof {
                        draft: None,
                        pending: Some(document.prepare_write(&root)?),
                        committed: None,
                    },
                ),
                Err(error) => Publication::Failure(error, Some(auth)),
            },
            Operation::Remove(action) => {
                match selection::prepare_remove(action, &mut document, &root, &pin, &mut attempt) {
                    Ok(removal) => Publication::Removal(removal),
                    Err(error) => Publication::Failure(error, None),
                }
            }
            Operation::Reauthorize(auth) => {
                match document.verify_selected_passcode(auth.action.selection(), &pin, &mut attempt)
                {
                    Ok(()) if selection::document_is_current(&auth.action, &document) => {
                        Publication::ReadAuthorization(auth)
                    }
                    Ok(()) => Publication::Failure(MultiWalletError::StaleSelection, None),
                    Err(error) => Publication::Failure(error, None),
                }
            }
            Operation::VerifyAccountReveal(action, export) => {
                match document.verify_selected_passcode(action.selection(), &pin, &mut attempt) {
                    Ok(()) if selection::document_is_current(&action, &document) => {
                        Publication::AccountRevealVerified(action, export)
                    }
                    Ok(()) => Publication::Failure(MultiWalletError::StaleSelection, None),
                    Err(error) => Publication::Failure(error, None),
                }
            }
            Operation::VerifyNetworkSwitch(action, authorization) => {
                match document.verify_selected_passcode(action.selection(), &pin, &mut attempt) {
                    Ok(()) if selection::document_is_current(&action, &document) => {
                        Publication::NetworkSwitchVerified(action, authorization)
                    }
                    Ok(()) => Publication::Failure(MultiWalletError::StaleSelection, None),
                    Err(error) => Publication::Failure(error, None),
                }
            }
        };
        let cleared_failures = match reserved.budget.complete(attempt, clock(f[5])?) {
            Ok(cleared) => reported_failures(cleared),
            Err(MultiWalletError::InvalidAttempt) => {
                reserved.budget.abandon()?;
                0
            }
            Err(error) => return Err(error),
        };
        let counter = Zeroizing::new(reserved.budget.seal(&root)?);
        let original_document = reserved.snapshot.clone();
        let staged = match &publication {
            Publication::Open(
                _,
                _,
                Proof {
                    pending: Some(write),
                    ..
                },
            )
            | Publication::Changed(
                _,
                _,
                Proof {
                    pending: Some(write),
                    ..
                },
            ) => Zeroizing::new(write.bytes().to_vec()),
            Publication::Removal(removal) => Zeroizing::new(removal.bytes().to_vec()),
            _ => reserved.snapshot,
        };
        let remaining_delay_ms = reserved.budget.remaining_delay_ms();
        let session_fence = reserved.session_fence;
        let commits_counter_early = publication.credential_identity().is_some();
        let original_counter = if commits_counter_early {
            Some(counter.clone())
        } else {
            Some(stored_counter.clone())
        };
        let prepared = Prepared {
            remaining_delay_ms,
            cleared_failures,
            original_document,
            original_counter,
            counter_written: commits_counter_early,
            document: staged,
            counter,
            publication,
            receipt: None,
            session_fence,
            retired_log_wallet: None,
        };
        if commits_counter_early {
            crate::storage::with_wallet(|files| files.persist_counter(&prepared.counter[..]))
                .map_err(|_| MultiWalletError::InvalidDocument)?;
        }
        publish_prepared(epoch, handle, prepared)
    })();
    if result.is_err() {
        clear_claim(epoch);
    }
    result
}
