use super::*;

fn settlement_response(code: u32, result: SettlementResult) -> Vec<u8> {
    response(code, 0, &EMPTY_TOKEN, &[], &[], &[result.byte()])
}

fn published_settlement(
    epoch: u64,
    handle: GateToken,
    prepared: Prepared,
    code: u32,
    result: SettlementResult,
) -> Result<Vec<u8>, MultiWalletError> {
    match publish(epoch, handle, Entry::Prepared(prepared)) {
        Ok(()) => Ok(settlement_response(code, result)),
        Err(error) => Ok(settlement_response(outcome(&error).0, result)),
    }
}

pub(super) fn acknowledge(f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    if f.iter()
        .enumerate()
        .any(|(i, field)| i != 6 && !field.is_empty())
    {
        return Err(MultiWalletError::InvalidInput);
    }
    let (_worker, epoch, handle, entry) = claim(f[6])?;
    let Entry::Prepared(mut prepared) = entry else {
        if retire_claim(epoch, handle, entry)? {
            return pending_reply(f[6]);
        }
        return Err(MultiWalletError::InvalidAttempt);
    };
    let handle_bytes = handle.bytes;
    let retirement_result = settlement_state(&prepared);
    let cleared_failures = prepared.cleared_failures;
    let must_lock_on_failure = matches!(
        &prepared.publication,
        Publication::Changed(..) | Publication::Removal(_) | Publication::RemovalDraining(_)
    );
    let acknowledged = match prepared.receipt.as_ref() {
        Some(receipt)
            if receipt.counter[..] == prepared.counter[..]
                && receipt.document[..] == prepared.document[..] =>
        {
            receipt.document.clone()
        }
        _ => {
            if must_lock_on_failure {
                release_retired_log_if_unchanged_prepared(&mut prepared, retirement_result);
                drop(prepared);
                let _ = selection::lock();
                remember_retired(&handle_bytes, retirement_result);
            } else {
                retire_claim(epoch, handle, Entry::Prepared(prepared))?;
            }
            return Err(MultiWalletError::InvalidDocument);
        }
    };
    let acknowledged = acknowledged.as_slice();
    let result = (|| {
        if let Publication::Opening(ticket, _, _) = &prepared.publication {
            let status = selection::poll_switch(ticket);
            if status == VaultNativeStatus::Pending {
                publish(epoch, handle, Entry::Prepared(prepared))?;
                return pending_reply(f[6]);
            }
            if status != VaultNativeStatus::Ok {
                retire_claim(epoch, handle, Entry::Prepared(prepared))?;
                return Err(MultiWalletError::StaleSelection);
            }
        }
        let status = match prepared.publication {
            Publication::Open(ticket, opened, proof) => {
                let committed = proof.acknowledge(acknowledged)?;
                let ticket = selection::commit_setup_switch(ticket)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                let status = selection::poll_switch(&ticket);
                if status == VaultNativeStatus::Pending {
                    prepared.publication = Publication::Opening(ticket, opened, committed);
                    publish(epoch, handle, Entry::Prepared(prepared))?;
                    return pending_reply(f[6]);
                }
                if status != VaultNativeStatus::Ok {
                    let _ = selection::cancel_switch(&ticket);
                    return Err(MultiWalletError::StaleSelection);
                }
                let status = selection::commit_switch(ticket, opened, &committed);
                if status != VaultNativeStatus::Ok {
                    let _ = selection::lock();
                }
                status
            }
            Publication::Opening(ticket, opened, committed) => {
                let status = selection::commit_switch(ticket, opened, &committed);
                if status != VaultNativeStatus::Ok {
                    let _ = selection::lock();
                }
                status
            }
            Publication::Changed(action, selected, proof) => selection::commit_passcode_change(
                action,
                selected,
                &proof.acknowledge(acknowledged)?,
            ),
            Publication::AdditionAuthorization(ticket, addition, lifetime) => {
                if !selection::setup_is_current(&ticket) {
                    return Err(MultiWalletError::StaleSelection);
                }
                let original_counter = if prepared.receipt.is_some() {
                    Some(prepared.counter.clone())
                } else {
                    prepared.original_counter
                };
                let counter_written = prepared.counter_written || prepared.receipt.is_some();
                let token = token()?;
                let mut gate = gate()?;
                if gate.epoch != epoch || !gate.busy {
                    return Err(MultiWalletError::StaleSelection);
                }
                let reply = response(
                    OK,
                    0,
                    &token.bytes,
                    &[],
                    &[],
                    &cleared_extra(cleared_failures),
                );
                gate.addition = Some((
                    token,
                    AdditionAuthorization {
                        ticket,
                        prepared: addition,
                        document: prepared.document,
                        counter: prepared.counter,
                        original_counter,
                        counter_written,
                        deadline: match lifetime {
                            AdditionLifetime::Immediate => Some(Instant::now() + SESSION_TIMEOUT),
                            AdditionLifetime::RecoveryOwner => None,
                        },
                    },
                ));
                gate.busy = false;
                gate.entry_deadline = None;
                drop(gate);
                remember_retired(&handle_bytes, retirement_result);
                crate::storage::security_log::note_cleared_failures(cleared_failures);
                return Ok(reply);
            }
            Publication::AdditionRetry(error, ticket) => {
                selection::return_addition_setup(ticket)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                clear_claim(epoch);
                remember_retired(&handle_bytes, retirement_result);
                let (code, wait) = outcome(&error);
                return Ok(response(
                    code,
                    wait.max(prepared.remaining_delay_ms),
                    &EMPTY_TOKEN,
                    &[],
                    &[],
                    &[],
                ));
            }
            Publication::ChangeAuthorization(auth) => {
                if auth.deadline <= Instant::now() || !selection::action_is_current(&auth.action) {
                    return Err(MultiWalletError::StaleSelection);
                }
                let token = token()?;
                let mut gate = gate()?;
                if gate.epoch != epoch || !gate.busy {
                    return Err(MultiWalletError::StaleSelection);
                }
                let reply = response(
                    OK,
                    0,
                    &token.bytes,
                    &[],
                    &[],
                    &cleared_extra(cleared_failures),
                );
                gate.change = Some((token, auth));
                gate.busy = false;
                gate.entry_deadline = None;
                drop(gate);
                remember_retired(&handle_bytes, retirement_result);
                crate::storage::security_log::note_cleared_failures(cleared_failures);
                return Ok(reply);
            }
            Publication::ReadAuthorization(auth) => {
                if auth.deadline <= Instant::now() || !selection::action_is_current(&auth.action) {
                    return Err(MultiWalletError::StaleSelection);
                }
                let mut token = Zeroizing::new(EMPTY_TOKEN);
                fill_token(&mut token)?;
                let mut gate = gate()?;
                if gate.epoch != epoch || !gate.busy || auth.deadline <= Instant::now() {
                    return Err(MultiWalletError::StaleSelection);
                }
                let reply = response(OK, 0, &token, &[], &[], &cleared_extra(cleared_failures));
                gate.read = Some((token, auth));
                gate.busy = false;
                gate.entry_deadline = None;
                drop(gate);
                remember_retired(&handle_bytes, retirement_result);
                crate::storage::security_log::note_cleared_failures(cleared_failures);
                return Ok(reply);
            }
            Publication::AccountRevealVerified(action, export) => {
                if !selection::action_is_current(&action) {
                    return Err(MultiWalletError::StaleSelection);
                }
                // Serialize publication with exact wallet-attempt invalidation,
                // as with a read grant, without creating any read authority.
                let gate = gate()?;
                if gate.epoch != epoch || !gate.busy {
                    return Err(MultiWalletError::StaleSelection);
                }
                crate::export_api::authorize_account(export)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                drop(gate);
                VaultNativeStatus::Ok
            }
            Publication::NetworkSwitchVerified(action, authorization) => {
                if !selection::action_is_current(&action) {
                    return Err(MultiWalletError::StaleSelection);
                }
                let gate = gate()?;
                if gate.epoch != epoch || !gate.busy {
                    return Err(MultiWalletError::StaleSelection);
                }
                crate::network_api::authorize_switch(authorization)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                drop(gate);
                VaultNativeStatus::Ok
            }
            Publication::Failure(error, retry) => {
                if error == MultiWalletError::Full {
                    crate::vault_api::reset_draft();
                }
                let (code, wait) = outcome(&error);
                let delay = wait.max(prepared.remaining_delay_ms);
                let reply = if let Some(auth) = retry
                    && selection::action_is_current(&auth.action)
                {
                    let token = token()?;
                    let mut gate = gate()?;
                    if gate.epoch != epoch || !gate.busy {
                        return Err(MultiWalletError::StaleSelection);
                    }
                    let reply = response(code, delay, &token.bytes, &[], &[], &[]);
                    gate.change = Some((token, auth));
                    reply
                } else {
                    response(code, delay, &EMPTY_TOKEN, &[], &[], &[])
                };
                clear_claim(epoch);
                remember_retired(&handle_bytes, retirement_result);
                return Ok(reply);
            }
            Publication::Removal(removal) => {
                let mut removal = removal.acknowledge(acknowledged)?;
                let status = selection::commit_remove(&mut removal);
                if status == VaultNativeStatus::Pending {
                    prepared.publication = Publication::RemovalDraining(removal);
                    publish(epoch, handle, Entry::Prepared(prepared))?;
                    return pending_reply(f[6]);
                }
                status
            }
            Publication::RemovalDraining(mut removal) => {
                let status = selection::commit_remove(&mut removal);
                if status == VaultNativeStatus::Pending {
                    prepared.publication = Publication::RemovalDraining(removal);
                    publish(epoch, handle, Entry::Prepared(prepared))?;
                    return pending_reply(f[6]);
                }
                status
            }
        };
        if status != VaultNativeStatus::Ok {
            return Err(MultiWalletError::StaleSelection);
        }
        clear_claim(epoch);
        remember_retired(&handle_bytes, retirement_result);
        crate::storage::security_log::note_cleared_failures(cleared_failures);
        Ok(response(
            OK,
            0,
            &EMPTY_TOKEN,
            &[],
            &[],
            &cleared_extra(cleared_failures),
        ))
    })();
    if result.is_err() {
        if must_lock_on_failure {
            let _ = selection::lock();
        }
        clear_claim(epoch);
        remember_retired(&handle_bytes, retirement_result);
    }
    result
}

pub(super) fn commit(f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    if f.iter()
        .enumerate()
        .any(|(i, field)| i != 6 && !field.is_empty())
    {
        return Err(MultiWalletError::InvalidInput);
    }
    let (_worker, epoch, handle, entry) = claim(f[6])?;
    let Entry::Prepared(mut prepared) = entry else {
        if retire_claim(epoch, handle, entry)? {
            return pending_reply(f[6]);
        }
        return Err(MultiWalletError::InvalidAttempt);
    };
    let handle_bytes = handle.bytes;
    if prepared.receipt.is_some() {
        let result = if prepared.document != prepared.original_document {
            SettlementResult::CommittedChanged
        } else {
            SettlementResult::Unchanged
        };
        return published_settlement(epoch, handle, prepared, OK, result);
    }
    let counter = prepared.counter.clone();
    let document = prepared.document.clone();
    let changes_document = document != prepared.original_document;
    // Decision: commit may hold GATE across its counter compare and both durable
    // writes. This hold follows GATE -> storage leaf order with only the
    // file-protection callbacks inside: no re-entry, no thread hop. A removal
    // document write also runs the security-log delete fence under GATE, which
    // waits for any running log write, scans the log directory, unlinks final
    // and temporary files and syncs it; that slow work happens only on removal.
    // The counter and document boundary must stay one hold so no reservation,
    // validate, root journal, counter discard or Lock execution can slip in; a
    // Lock request can arrive after the recheck (it takes only Viewing), but
    // Lock cannot execute until commit releases GATE.
    let held = gate()?;
    if held.epoch != epoch || !held.busy {
        drop(held);
        drop(prepared);
        clear_claim(epoch);
        let _ = selection::lock();
        remember_retired(&handle_bytes, SettlementResult::Uncertain);
        return Ok(settlement_response(STALE, SettlementResult::Uncertain));
    }
    enum CounterStep {
        Written,
        Mismatch,
        ReadFailed,
        WriteFailed,
    }
    let step = crate::storage::with_wallet::<CounterStep>(|files| {
        let document_current = files
            .document()?
            .is_some_and(|document| &document[..] == prepared.original_document.as_slice());
        let disk_counter = files.counter()?;
        let counter_current = counter_matches_staged(
            disk_counter.as_ref().map(|value| &value[..]),
            prepared.original_counter.as_ref().map(|value| &value[..]),
            prepared.counter_written,
            &prepared.counter,
        );
        if !document_current || !counter_current {
            return Ok(CounterStep::Mismatch);
        }
        prepared.counter_written = true;
        match files.persist_counter(&counter[..]) {
            Ok(()) => Ok(CounterStep::Written),
            Err(_) => Ok(CounterStep::WriteFailed),
        }
    });
    let step = match step {
        Ok(step) => step,
        Err(_) => CounterStep::ReadFailed,
    };
    match step {
        CounterStep::Mismatch => {
            drop(held);
            drop(prepared);
            clear_claim(epoch);
            let _ = selection::lock();
            remember_retired(&handle_bytes, SettlementResult::Uncertain);
            return Ok(settlement_response(STALE, SettlementResult::Uncertain));
        }
        CounterStep::ReadFailed => {
            drop(held);
            return published_settlement(
                epoch,
                handle,
                prepared,
                STORAGE,
                SettlementResult::Uncertain,
            );
        }
        CounterStep::WriteFailed => {
            drop(held);
            // Counter replacement is not a document mutation. Return the same
            // staged owner so native may retry or produce the unchanged proof.
            return published_settlement(
                epoch,
                handle,
                prepared,
                STORAGE,
                SettlementResult::Unchanged,
            );
        }
        CounterStep::Written => {}
    }
    // The gate guard remains held across the counter/document boundary, so no
    // reservation, validate, root journal, counter discard or Lock can write or
    // invalidate the fence between the two durable files.
    let session_current = match prepared.session_fence {
        Some(expected) => selection::session().ok() == Some(expected),
        None => true,
    };
    let staged_current = match &prepared.publication {
        Publication::Open(ticket, _, _) => selection::setup_is_current(ticket),
        Publication::Changed(action, _, _) => selection::action_is_current(action),
        Publication::Removal(removal) => removal.is_current(),
        _ => true,
    };
    if !session_current || !staged_current || held.epoch != epoch || !held.busy {
        release_retired_log_if_unchanged_prepared(&mut prepared, SettlementResult::Unchanged);
        drop(held);
        drop(prepared);
        clear_claim(epoch);
        let _ = selection::lock();
        remember_retired(&handle_bytes, SettlementResult::Unchanged);
        return Ok(settlement_response(STALE, SettlementResult::Unchanged));
    }
    if changes_document {
        if let Publication::Removal(removal) = &prepared.publication
            && crate::storage::security_log::is_installed()
        {
            let wallet_id = removal.wallet_id();
            prepared.retired_log_wallet = Some(Zeroizing::new(wallet_id));
            if crate::storage::security_log::retire(&wallet_id).is_err() {
                drop(held);
                return published_settlement(
                    epoch,
                    handle,
                    prepared,
                    STORAGE,
                    SettlementResult::Unchanged,
                );
            }
        }
        let outcome = crate::storage::with_wallet(|files| {
            let written = files.persist_document(&document[..]).is_ok();
            Ok((written, files.is_uncertain()))
        });
        match outcome {
            Ok((true, _)) => {
                // Removal is durable; never release the delete fence.
                prepared.retired_log_wallet = None;
            }
            Ok((false, false)) => {
                drop(held);
                return published_settlement(
                    epoch,
                    handle,
                    prepared,
                    STORAGE,
                    SettlementResult::Unchanged,
                );
            }
            _ => {
                // Uncertain write; never release the delete fence.
                prepared.retired_log_wallet = None;
                drop(held);
                drop(prepared);
                clear_claim(epoch);
                let _ = selection::lock();
                remember_retired(&handle_bytes, SettlementResult::Uncertain);
                return Ok(settlement_response(STORAGE, SettlementResult::Uncertain));
            }
        }
    }
    drop(held);
    prepared.receipt = Some(Receipt { counter, document });
    let result = if changes_document {
        SettlementResult::CommittedChanged
    } else {
        SettlementResult::Unchanged
    };
    published_settlement(epoch, handle, prepared, OK, result)
}

pub(super) fn cancel(f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    if f.iter()
        .enumerate()
        .any(|(i, field)| i != 6 && !field.is_empty())
    {
        return Err(MultiWalletError::InvalidInput);
    }
    let handle = f[6];
    if handle.len() != 32 || handle == EMPTY_TOKEN {
        return Err(MultiWalletError::InvalidAttempt);
    }
    // A read that already returned its record may still allow one reveal. Its
    // release withdraws that first, even while other work keeps the gate busy.
    crate::pq_transparent_api::withdraw_reveal_grant_for(handle);
    let entry = {
        let worker;
        let mut gate = gate()?;
        if gate.busy || workers_pending() {
            return Err(MultiWalletError::AttemptInProgress);
        }
        let mut matched = false;
        if gate
            .change
            .as_ref()
            .is_some_and(|(token, _)| handle == token.bytes)
        {
            gate.change = None;
            matched = true;
        }
        if gate
            .read
            .as_ref()
            .is_some_and(|(token, _)| handle == token.as_slice())
        {
            gate.read = None;
            matched = true;
        }
        if gate
            .addition
            .as_ref()
            .is_some_and(|(token, _)| handle == token.bytes)
        {
            gate.addition = None;
            matched = true;
        }
        if gate
            .entry
            .as_ref()
            .is_some_and(|(token, _)| handle == token.bytes)
        {
            worker = Worker::begin();
            let (token, entry) = gate.entry.take().ok_or(MultiWalletError::InvalidAttempt)?;
            gate.busy = true;
            Some((worker, gate.epoch, token, entry))
        } else if matched {
            let mut bytes = [0u8; 32];
            bytes.copy_from_slice(handle);
            gate.last_retired = Some(RetiredEntry {
                handle: bytes,
                result: SettlementResult::Unchanged,
                retired_log_wallet: None,
            });
            return Ok(settlement_response(OK, SettlementResult::Unchanged));
        } else {
            // An unknown handle has its own answer and never proves unchanged.
            if let Some(retired) = gate.last_retired.as_mut()
                && retired.handle.as_slice() == handle
            {
                let result = retired.result;
                let release = if result == SettlementResult::Unchanged {
                    retired.retired_log_wallet.take()
                } else {
                    None
                };
                drop(gate);
                if let Some(wallet_id) = release
                    && crate::storage::with_wallet(|files| Ok(!files.is_uncertain()))
                        .unwrap_or(false)
                {
                    crate::storage::security_log::release_retirement(&wallet_id);
                }
                return Ok(settlement_response(OK, result));
            }
            return Ok(settlement_response(OK, SettlementResult::Unknown));
        }
    };
    if let Some((_worker, epoch, claimed, entry)) = entry {
        let (pending, result) = retire_cancel_claim(epoch, claimed, entry)?;
        if pending {
            return pending_reply(handle);
        }
        remember_retired(handle, result);
        return Ok(settlement_response(OK, result));
    }
    Ok(settlement_response(OK, SettlementResult::Unknown))
}
