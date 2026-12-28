//! Detach the current viewing state and settle retirement after releasing the owner locks.

use super::*;

#[unsafe(no_mangle)]
pub extern "C" fn vault_viewing_invalidate() -> VaultNativeStatus {
    crate::ffi_guard(
        || {
            crate::wallet_api::invalidate_pending();
            invalidate_viewing(None, false)
        },
        || crate::VaultNativeStatus::Internal,
    )
}

pub(super) fn begin_invalidation(
    owner: &mut ViewingOwner,
    session: &mut SessionOwner,
    switch_epoch: Option<u64>,
    wallet_lock: bool,
    bump_wallet_epoch: bool,
) -> Result<round_api::RoundRetirementTransaction, VaultNativeStatus> {
    if !wallet_lock {
        owner.selection.locked_hidden_close = None;
    }
    if switch_epoch.is_none() || wallet_lock {
        owner.flows.operation.revoke(if wallet_lock {
            operation::VAULT_CREDENTIAL_REASON_LOCK
        } else {
            operation::VAULT_CREDENTIAL_REASON_SELECTION_REPLACED
        });
        owner.settings.biometric_settings.revoke(if wallet_lock {
            crate::wallet_api::biometric_settings::VAULT_SETTINGS_REASON_LOCK
        } else {
            crate::wallet_api::biometric_settings::VAULT_SETTINGS_REASON_SELECTION_REPLACED
        });
        owner.settings.presentation_write.revoke(if wallet_lock {
            crate::wallet_api::presentation::VAULT_PRESENTATION_WRITE_REASON_LOCK
        } else {
            crate::wallet_api::presentation::VAULT_PRESENTATION_WRITE_REASON_SELECTION_REPLACED
        });
        let protected_reason = if wallet_lock {
            protected::VAULT_PROTECTED_REASON_LOCK
        } else {
            protected::VAULT_PROTECTED_REASON_DETACHED
        };
        network::protected_switch::revoke_locked(owner, protected_reason);
        reveal_flow::revoke_locked(owner, protected_reason);
        protected::ProtectedSlot::revoke_locked(owner, protected_reason);
    }
    if let Some(epoch) = switch_epoch {
        if owner.lifecycle.session_control.lock_pending()
            || !owner.selection.wallet_transition
            || owner.selection.wallet_epoch != epoch
        {
            return Err(VaultNativeStatus::ViewingStale);
        }
    } else {
        owner.selection.wallet_addition = None;
        owner.selection.wallet = None;
        owner.selection.wallet_identity = None;
        if bump_wallet_epoch {
            let previous = owner.selection.wallet_epoch;
            owner.selection.wallet_epoch =
                previous.checked_add(1).ok_or(VaultNativeStatus::Internal)?;
            owner
                .lifecycle
                .session_control
                .advance_retirement_epoch(previous, owner.selection.wallet_epoch);
        }
        owner.selection.wallet_transition = false;
    }
    round_api::preflight_lifecycle_retirement(owner, session)?;
    network::invalidate_active(owner);
    let changed = owner.selection.pending.is_some()
        || owner.selection.base_ready.is_some()
        || owner.selection.pending_hidden.is_some()
        || owner.selection.active_hidden.is_some();
    owner.selection.pending = None;
    owner.selection.base_ready = None;
    owner.selection.wallet_identity = None;
    if let Some(pending) = owner.selection.pending_hidden.take()
        && pending
            .authorization
            .as_ref()
            .is_some_and(|value| Arc::strong_count(value) != 1)
    {
        owner.selection.closing_hidden = Some(ClosingHiddenContext {
            token: Zeroizing::new([0; HANDLE_BYTES]),
            authorization: pending.authorization,
            identity: pending.staged,
            kind: ClosingKind::FullInvalidation,
            round_closing: None,
        });
    }
    if let Some(active) = owner.selection.active_hidden.take() {
        if !wallet_lock {
            crate::storage::security_log::retire_hidden(owner.selection.generation);
        }
        owner.selection.closing_hidden = Some(ClosingHiddenContext {
            token: if wallet_lock {
                active.token
            } else {
                Zeroizing::new([0; HANDLE_BYTES])
            },
            authorization: Some(active.authorization),
            identity: Some(active.identity),
            kind: if wallet_lock {
                ClosingKind::WalletLockClose
            } else {
                ClosingKind::FullInvalidation
            },
            round_closing: None,
        });
    }
    if wallet_lock {
        crate::storage::security_log::retire_all_hidden();
    }
    if let Some(closing) = owner.selection.closing_hidden.as_mut() {
        if wallet_lock
            && matches!(
                closing.kind,
                ClosingKind::ContextClose | ClosingKind::WalletLockClose
            )
        {
            closing.kind = ClosingKind::WalletLockClose;
        } else {
            closing.token.zeroize();
            closing.kind = ClosingKind::FullInvalidation;
        }
    }
    if changed {
        owner.selection.generation = owner.selection.generation.wrapping_add(1);
    }
    let retirement = round_api::begin_lifecycle_retirement(owner, session)?;
    if let Some(closing) = owner.selection.closing_hidden.as_mut() {
        closing.round_closing = retirement.identity();
    }
    if !retirement.has_detached_payload() {
        session.state = SessionState::Idle;
    }
    Ok(retirement)
}

pub(super) fn finish_invalidation(
    owner: &mut ViewingOwner,
    retirement: round_api::RoundRetirementReceipt,
    switch_epoch: Option<u64>,
) -> Result<VaultNativeStatus, VaultNativeStatus> {
    finish_invalidation_inner(owner, retirement, switch_epoch, true)
}

pub(super) fn finish_invalidation_inner(
    owner: &mut ViewingOwner,
    retirement: round_api::RoundRetirementReceipt,
    switch_epoch: Option<u64>,
    settle_receipts: bool,
) -> Result<VaultNativeStatus, VaultNativeStatus> {
    if owner.selection.pending.is_some()
        || owner.selection.base_ready.is_some()
        || owner.selection.pending_hidden.is_some()
        || owner.selection.active_hidden.is_some()
        || switch_epoch.is_some_and(|epoch| {
            !owner.selection.wallet_transition || owner.selection.wallet_epoch != epoch
        })
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    // Normal receipt publication retains its polling boundary. Failed-Lock
    // debt has already released its detached payload synchronously and cannot
    // rely on another native poll; exact counts/markers still gate erasure.
    let pending = (settle_receipts && retirement.had_detached_payload())
        || if switch_epoch.is_some() {
            // This exact switch may contain its own new-wallet ACK material;
            // only other workers belong to the outgoing drain.
            crate::wallet_api::other_workers_pending_for_switch()
        } else {
            crate::wallet_api::workers_pending()
        }
        || owner.selection.wallet_worker.strong_count() != 0
        || owner.selection.export_worker_claims != 0
        || owner.scans.round.worker_count() != 0
        || !retirement.finish_lifecycle(owner);
    if pending {
        return Ok(VaultNativeStatus::Pending);
    }
    if owner
        .selection
        .closing_hidden
        .as_ref()
        .is_some_and(ClosingHiddenContext::has_claims)
    {
        return Ok(VaultNativeStatus::Pending);
    }
    if !settle_receipts {
        return Ok(VaultNativeStatus::Ok);
    }
    if let Some(closing) = owner.selection.closing_hidden.take()
        && closing.kind == ClosingKind::WalletLockClose
    {
        // Only a completed command-6 Lock confirms this exact close. The
        // generation makes its acknowledgement unusable by a successor.
        owner.selection.locked_hidden_close = Some((owner.selection.generation, closing.token));
    }
    owner
        .lifecycle
        .session_control
        .superseding_drain_finished(owner.selection.generation);
    Ok(VaultNativeStatus::Ok)
}

pub(super) fn invalidate_viewing(
    switch_epoch: Option<u64>,
    wallet_lock: bool,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    let status = catch_unwind(|| {
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let retirement = {
            let mut owner = healthy_lock()?;
            let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
            begin_invalidation(&mut owner, &mut session, switch_epoch, wallet_lock, true)?
        };
        #[cfg(test)]
        round_api::pause_before_lifecycle_retirement_drop_for_test();
        let retirement = retirement.release();
        #[cfg(test)]
        round_api::pause_before_lifecycle_final_fence_for_test();
        let mut owner = healthy_lock()?;
        finish_invalidation(&mut owner, retirement, switch_epoch)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status);
    super::operation::release_pending_grants();
    status
}
