use super::*;

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_context_begin() -> VaultPassphraseContextBeginResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(|| {
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = healthy_lock()?;
        if owner.base_ready.is_none() {
            return Err(VaultNativeStatus::ViewingUnavailable);
        }
        if owner.pending.is_some()
            || owner.pending_hidden.is_some()
            || owner.active_hidden.is_some()
            || owner.closing_hidden.is_some()
            || super::network::mutation_pending(&owner)
        {
            return Err(VaultNativeStatus::Pending);
        }
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        if !session.is_idle() || owner.round.accepted.is_some() || owner.round.closing.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let target_generation = owner.generation.wrapping_add(1);
        owner.locked_hidden_close = None;
        owner.pending_hidden = Some(PendingHiddenContext {
            opened_at: Instant::now(),
            token: Zeroizing::new(token),
            target_generation,
            authorization: None,
            staged: None,
            other_staged: None,
        });
        Ok(VaultNativeToken { bytes: token })
    })
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(context) => VaultPassphraseContextBeginResult {
            status: VaultNativeStatus::Ok,
            context,
        },
        Err(status) => VaultPassphraseContextBeginResult::failure(status),
    }
}

fn parse_passphrase(bytes: Zeroizing<Vec<u8>>) -> Result<NativePassphrase, VaultNativeStatus> {
    NativePassphrase::from_utf8(bytes).map_err(|error| match error {
        VaultError::PassphraseLimit => VaultNativeStatus::ResourceLimit,
        VaultError::InvalidPassphraseEncoding => VaultNativeStatus::InvalidInput,
        _ => VaultNativeStatus::Internal,
    })
}

/// # Safety
/// Each nonempty input must remain valid, readable, and unchanged for its exact
/// length during this call, with no concurrent mutation. A zero-length input
/// may use a null pointer. The platform clears its mutable source buffers on
/// return.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_passphrase_context_submit(
    context: VaultNativeToken,
    first: *const u8,
    first_len: usize,
    confirmation: *const u8,
    confirmation_len: usize,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if first_len > MAX_RAW_PASSPHRASE_BYTES || confirmation_len > MAX_RAW_PASSPHRASE_BYTES {
            return VaultNativeStatus::ResourceLimit;
        }
        if (first_len != 0 && first.is_null()) || (confirmation_len != 0 && confirmation.is_null())
        {
            return VaultNativeStatus::InvalidInput;
        }
        {
            let owner = match healthy_lock() {
                Ok(value) => value,
                Err(_) => return VaultNativeStatus::Internal,
            };
            let Some(pending) = owner.pending_hidden.as_ref() else {
                return VaultNativeStatus::ViewingStale;
            };
            if *pending.token != context.bytes {
                return VaultNativeStatus::InvalidHandle;
            }
            if pending.authorization.is_some() || pending.staged.is_some() {
                return VaultNativeStatus::Pending;
            }
        }
        let first = if first_len == 0 {
            Zeroizing::new(Vec::new())
        } else {
            // SAFETY: The nonzero length and non-null pointer were checked, and
            // the caller contract keeps this region valid and unchanged without
            // concurrent mutation.
            Zeroizing::new(unsafe { std::slice::from_raw_parts(first, first_len) }.to_vec())
        };
        let confirmation = if confirmation_len == 0 {
            Zeroizing::new(Vec::new())
        } else {
            // SAFETY: The nonzero length and non-null pointer were checked, and
            // the caller contract keeps this region valid and unchanged without
            // concurrent mutation.
            Zeroizing::new(
                unsafe { std::slice::from_raw_parts(confirmation, confirmation_len) }.to_vec(),
            )
        };
        let first = match parse_passphrase(first) {
            Ok(value) => value,
            Err(status) => return status,
        };
        let confirmation = match parse_passphrase(confirmation) {
            Ok(value) => value,
            Err(status) => return status,
        };
        if !first.equivalent(&confirmation) {
            return VaultNativeStatus::PassphraseMismatch;
        }
        drop(confirmation);
        let authorization = Arc::new(HiddenAuthorization { passphrase: first });
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(_) => return VaultNativeStatus::Internal,
        };
        let Some(pending) = owner.pending_hidden.as_mut() else {
            return VaultNativeStatus::ViewingStale;
        };
        if *pending.token != context.bytes {
            return VaultNativeStatus::ViewingStale;
        }
        if pending.authorization.is_some() || pending.staged.is_some() {
            return VaultNativeStatus::Pending;
        }
        pending.authorization = Some(authorization);
        VaultNativeStatus::Ok
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

/// Consumes custody material before staging only its derived viewing identity.
/// # Safety
/// The protected payload must remain valid, readable, and unchanged for exactly
/// `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_passphrase_context_prepare(
    context: VaultNativeToken,
    payload: *const u8,
    len: usize,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return VaultNativeStatus::InvalidInput;
        }
        let (authorization, retained_base, target_generation, other_base) = {
            let owner = match healthy_lock() {
                Ok(value) => value,
                Err(_) => return VaultNativeStatus::Internal,
            };
            let Some(pending) = owner.pending_hidden.as_ref() else {
                return VaultNativeStatus::ViewingStale;
            };
            if *pending.token != context.bytes {
                return VaultNativeStatus::InvalidHandle;
            }
            if pending.staged.is_some() {
                return VaultNativeStatus::Pending;
            }
            let Some(authorization) = pending.authorization.as_ref() else {
                return VaultNativeStatus::Pending;
            };
            let Some(base) = owner.base_ready.as_ref() else {
                return VaultNativeStatus::ViewingUnavailable;
            };
            (
                Arc::clone(authorization),
                Arc::clone(base),
                pending.target_generation,
                network::other_cached_base(&owner),
            )
        };
        let identities = {
            // SAFETY: The exact length was checked above, and the caller
            // contract keeps this payload valid and unchanged without concurrent
            // mutation throughout both borrows in this call.
            let material = match vault_api::selected_material(unsafe {
                std::slice::from_raw_parts(payload, len)
            }) {
                Ok(value) => value,
                Err(status) => return status,
            };
            let fresh_base = match material.process_viewing_identity() {
                Ok(value) => value,
                Err(_) => return VaultNativeStatus::Internal,
            };
            if !fresh_base.matches(&retained_base) {
                return VaultNativeStatus::BindingMismatch;
            }
            let identity = match material
                .into_process_viewing_identity_with_passphrase(&authorization.passphrase)
            {
                Ok(value) => Arc::new(value),
                Err(_) => return VaultNativeStatus::Internal,
            };
            let other = if let Some((network, retained)) = other_base {
                // SAFETY: The same caller-owned payload remains valid and
                // unchanged without concurrent mutation for this second borrow.
                let material = match vault_api::material_for_network(
                    unsafe { std::slice::from_raw_parts(payload, len) },
                    network,
                ) {
                    Ok(value) => value,
                    Err(status) => return status,
                };
                let base = match material.process_viewing_identity() {
                    Ok(value) => value,
                    Err(_) => return VaultNativeStatus::Internal,
                };
                if !base.matches(&retained) {
                    return VaultNativeStatus::BindingMismatch;
                }
                match material
                    .into_process_viewing_identity_with_passphrase(&authorization.passphrase)
                {
                    Ok(value) => Some(Arc::new(value)),
                    Err(_) => return VaultNativeStatus::Internal,
                }
            } else {
                None
            };
            (identity, other)
        };
        let mut owner = match healthy_lock() {
            Ok(value) => value,
            Err(_) => return VaultNativeStatus::Internal,
        };
        let expected = owner.generation.wrapping_add(1);
        let Some(pending) = owner.pending_hidden.as_ref() else {
            return VaultNativeStatus::ViewingStale;
        };
        if *pending.token != context.bytes
            || pending.target_generation != expected
            || pending.target_generation != target_generation
            || pending
                .authorization
                .as_ref()
                .is_none_or(|current| !Arc::ptr_eq(current, &authorization))
        {
            return VaultNativeStatus::ViewingStale;
        }
        if owner
            .base_ready
            .as_ref()
            .is_none_or(|current| !Arc::ptr_eq(current, &retained_base))
        {
            return VaultNativeStatus::ViewingStale;
        }
        if pending.staged.is_some() {
            return VaultNativeStatus::Pending;
        }
        let pending = owner.pending_hidden.as_mut().expect("validated above");
        pending.staged = Some(identities.0);
        pending.other_staged = identities.1;
        VaultNativeStatus::Ok
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_context_commit(context: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = healthy_lock()?;
        let Some(pending) = owner.pending_hidden.as_ref() else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if *pending.token != context.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if pending.target_generation != owner.generation.wrapping_add(1) {
            owner.pending_hidden = None;
            return Err(VaultNativeStatus::ViewingStale);
        }
        if pending.authorization.is_none() || pending.staged.is_none() {
            return Err(VaultNativeStatus::Pending);
        }
        // Each prepare claim spans its protected material and derived seed.
        // Ready cannot be published until every prepare caller has retired.
        if pending
            .authorization
            .as_ref()
            .is_some_and(|authorization| Arc::strong_count(authorization) != 1)
        {
            return Err(VaultNativeStatus::Pending);
        }
        if owner.export_worker_claims != 0 {
            return Err(VaultNativeStatus::Pending);
        }
        if owner.base_ready.is_none() {
            owner.pending_hidden = None;
            return Err(VaultNativeStatus::ViewingUnavailable);
        }
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        if !session.is_idle() || owner.round.accepted.is_some() || owner.round.closing.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let pending = owner
            .pending_hidden
            .take()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        owner.generation = pending.target_generation;
        owner.active_hidden = Some(ActiveHiddenContext {
            token: pending.token,
            identity: pending.staged.ok_or(VaultNativeStatus::Pending)?,
            other_identity: pending.other_staged,
            authorization: pending.authorization.ok_or(VaultNativeStatus::Pending)?,
        });
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_context_cancel(context: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        let mut owner = healthy_lock()?;
        if let Some(closing) = owner.closing_hidden.as_ref() {
            if closing.kind != ClosingKind::ContextCancel || *closing.token != context.bytes {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            if closing.has_claims() {
                return Err(VaultNativeStatus::Pending);
            }
            owner.closing_hidden = None;
            return Ok(VaultNativeStatus::Ok);
        }
        match owner.pending_hidden.as_ref() {
            Some(value) if *value.token == context.bytes => {
                let pending = owner
                    .pending_hidden
                    .take()
                    .ok_or(VaultNativeStatus::ViewingStale)?;
                if pending
                    .authorization
                    .as_ref()
                    .is_some_and(|value| Arc::strong_count(value) != 1)
                {
                    owner.closing_hidden = Some(ClosingHiddenContext {
                        token: pending.token,
                        authorization: pending.authorization,
                        identity: pending.staged,
                        kind: ClosingKind::ContextCancel,
                        round_closing: None,
                    });
                    Err(VaultNativeStatus::Pending)
                } else {
                    Ok(VaultNativeStatus::Ok)
                }
            }
            Some(_) => Err(VaultNativeStatus::InvalidHandle),
            None => Err(VaultNativeStatus::ViewingStale),
        }
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

pub fn vault_passphrase_context_close_begin() -> VaultPassphraseContextCloseResult {
    close_begin_for_request(None)
}

pub(super) fn close_begin_for_request(expected: Option<u64>) -> VaultPassphraseContextCloseResult {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultPassphraseContextCloseResult::failure(VaultNativeStatus::Internal);
    }
    let result = catch_unwind(|| {
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = healthy_lock()?;
        if let Some(id) = expected {
            if !owner.session_control.owns_close(id) {
                return Err(VaultNativeStatus::ViewingStale);
            }
            if owner.session_control.lock_pending() || owner.wallet_transition {
                return Err(VaultNativeStatus::Pending);
            }
        }

        let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        round_api::preflight_lifecycle_retirement(&owner, &session)?;
        if owner.closing_hidden.is_some() {
            let closing = owner.closing_hidden.as_mut().expect("checked above");
            if closing.kind == ClosingKind::WalletLockClose {
                return Ok(VaultNativeToken {
                    bytes: *closing.token,
                });
            }
            if closing.kind != ClosingKind::ContextCancel {
                return Err(VaultNativeStatus::Pending);
            }
            let token = *closing.token;
            closing.kind = ClosingKind::ContextClose;
            let retirement = round_api::begin_lifecycle_retirement(&mut owner, &mut session)?;
            let expected = retirement.identity();
            if let Some(closing) = owner.closing_hidden.as_mut() {
                closing.round_closing = expected;
            }
            if !retirement.has_detached_payload() {
                session.state = SessionState::Idle;
            }
            drop(session);
            drop(owner);
            #[cfg(test)]
            round_api::pause_before_lifecycle_retirement_drop_for_test();
            let _ = retirement.release();
            return Ok(VaultNativeToken { bytes: token });
        }
        let (token, authorization, identity, selected_changed) =
            if let Some(active) = owner.active_hidden.take() {
                (
                    active.token,
                    Some(active.authorization),
                    Some(active.identity),
                    true,
                )
            } else if let Some(pending) = owner.pending_hidden.take() {
                (pending.token, pending.authorization, pending.staged, false)
            } else {
                if let Some((generation, token)) = owner.locked_hidden_close.as_ref()
                    && *generation == owner.generation
                {
                    return Ok(VaultNativeToken { bytes: **token });
                }
                return Err(VaultNativeStatus::ViewingStale);
            };
        if selected_changed {
            owner.generation = owner.generation.wrapping_add(1);
        }
        let retirement = round_api::begin_lifecycle_retirement(&mut owner, &mut session)?;
        if !retirement.has_detached_payload() {
            session.state = SessionState::Idle;
        }
        owner.closing_hidden = Some(ClosingHiddenContext {
            token,
            authorization,
            identity,
            kind: ClosingKind::ContextClose,
            round_closing: retirement.identity(),
        });
        let result = VaultNativeToken {
            bytes: *owner
                .closing_hidden
                .as_ref()
                .expect("installed above")
                .token,
        };
        drop(session);
        drop(owner);
        #[cfg(test)]
        round_api::pause_before_lifecycle_retirement_drop_for_test();
        let _ = retirement.release();
        Ok(result)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(close) => VaultPassphraseContextCloseResult {
            status: VaultNativeStatus::Ok,
            close,
        },
        Err(status) => VaultPassphraseContextCloseResult::failure(status),
    }
}

pub fn vault_passphrase_context_close_commit(close: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        let mut owner = healthy_lock()?;
        let Some(closing) = owner.closing_hidden.as_ref() else {
            if owner
                .locked_hidden_close
                .as_ref()
                .is_some_and(|(generation, token)| {
                    *generation == owner.generation && **token == close.bytes
                })
            {
                return Ok(VaultNativeStatus::Ok);
            }
            return Err(VaultNativeStatus::ViewingStale);
        };
        if *closing.token != close.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if closing.kind == ClosingKind::WalletLockClose {
            return Err(VaultNativeStatus::Pending);
        }
        if closing.kind != ClosingKind::ContextClose {
            return Err(VaultNativeStatus::ViewingStale);
        }
        let expected = closing.round_closing;
        if closing.has_claims()
            || owner.round.worker_count() != 0
            || !round_api::finish_lifecycle_retirement(&mut owner, expected)
        {
            return Err(VaultNativeStatus::Pending);
        }
        owner.closing_hidden = None;
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_passphrase_context_status() -> VaultPassphraseContextStateResult {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| match healthy_lock() {
        Ok(owner) => {
            if owner.active_hidden.is_some() {
                VaultPassphraseContextStateResult {
                    status: VaultNativeStatus::Ok,
                    kind: 2,
                    generation: owner.generation,
                }
            } else if owner.pending_hidden.is_some() || owner.closing_hidden.is_some() {
                VaultPassphraseContextStateResult {
                    status: VaultNativeStatus::Pending,
                    kind: u32::from(owner.base_ready.is_some()),
                    generation: 0,
                }
            } else if owner.base_ready.is_some() {
                VaultPassphraseContextStateResult {
                    status: VaultNativeStatus::Ok,
                    kind: 1,
                    generation: owner.generation,
                }
            } else {
                VaultPassphraseContextStateResult::failure(VaultNativeStatus::ViewingUnavailable)
            }
        }
        Err(_) => VaultPassphraseContextStateResult::failure(VaultNativeStatus::Internal),
    })
    .unwrap_or_else(|_| VaultPassphraseContextStateResult::failure(VaultNativeStatus::Internal))
}
