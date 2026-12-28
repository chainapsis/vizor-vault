use super::*;

pub(super) fn stage_base_identity(
    install: VaultNativeToken,
    identity: Arc<VaultProcessViewingIdentity>,
    now: Instant,
) -> VaultNativeStatus {
    let mut owner = match healthy_lock() {
        Ok(value) => value,
        Err(_) => return VaultNativeStatus::Internal,
    };
    if expire_base(&mut owner, now) {
        return VaultNativeStatus::Expired;
    }
    let expected = owner.selection.generation.wrapping_add(1);
    let Some(pending) = owner.selection.pending.as_ref() else {
        return VaultNativeStatus::ViewingStale;
    };
    if *pending.token != install.bytes {
        return VaultNativeStatus::ViewingStale;
    }
    if pending.target_generation != expected {
        owner.selection.pending = None;
        return VaultNativeStatus::ViewingStale;
    }
    if owner.selection.wallet.is_some()
        && !owner
            .selection
            .wallet_identity
            .as_ref()
            .is_some_and(|selected| selected.matches(&identity))
    {
        owner.selection.pending = None;
        return VaultNativeStatus::BindingMismatch;
    }
    owner
        .selection
        .pending
        .as_mut()
        .expect("validated pending install")
        .staged = Some(identity);
    VaultNativeStatus::Ok
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_viewing_install_begin() -> VaultViewingInstallResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(|| {
        let now = Instant::now();
        let mut owner = healthy_lock()?;
        if owner.lifecycle.session_control.admission_blocked() {
            return Err(VaultNativeStatus::Pending);
        }
        expire_base(&mut owner, now);
        if owner.selection.pending.is_some()
            || owner.selection.pending_hidden.is_some()
            || owner.selection.active_hidden.is_some()
            || owner.selection.closing_hidden.is_some()
            || network::mutation_pending(&owner)
        {
            return Err(VaultNativeStatus::Pending);
        }
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        let target_generation = owner.selection.generation.wrapping_add(1);
        owner.selection.pending = Some(PendingInstall {
            token: Zeroizing::new(token.bytes),
            opened_at: now,
            target_generation,
            staged: None,
        });
        Ok(token)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok(install) => VaultViewingInstallResult {
            status: VaultNativeStatus::Ok,
            install,
        },
        Err(status) => VaultViewingInstallResult::failure(status),
    }
}

/// # Safety
/// The protected payload must remain valid, readable, and unchanged for exactly
/// `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_viewing_install_prepare(
    install: VaultNativeToken,
    payload: *const u8,
    len: usize,
) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return VaultNativeStatus::InvalidInput;
        }
        {
            let now = Instant::now();
            let mut owner = match healthy_lock() {
                Ok(value) => value,
                Err(_) => return VaultNativeStatus::Internal,
            };
            if expire_base(&mut owner, now) {
                return VaultNativeStatus::Expired;
            }
            let Some(pending) = owner.selection.pending.as_ref() else {
                return VaultNativeStatus::ViewingStale;
            };
            if *pending.token != install.bytes {
                return VaultNativeStatus::InvalidHandle;
            }
            if pending.staged.is_some() {
                return VaultNativeStatus::Pending;
            }
        }
        // SAFETY: The exact length was checked above, and the caller contract
        // keeps this payload valid and unchanged without concurrent mutation.
        let material =
            match vault_api::selected_material(unsafe { std::slice::from_raw_parts(payload, len) })
            {
                Ok(value) => value,
                Err(status) => return status,
            };
        let identity = match material.into_process_viewing_identity() {
            Ok(value) => Arc::new(value),
            Err(_) => return VaultNativeStatus::Internal,
        };
        stage_base_identity(install, identity, Instant::now())
    }))
    .unwrap_or(VaultNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_viewing_install_commit(install: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        let now = Instant::now();
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut owner = healthy_lock()?;
        if owner.lifecycle.session_control.admission_blocked() {
            return Err(VaultNativeStatus::Pending);
        }
        if expire_base(&mut owner, now) {
            return Err(VaultNativeStatus::Expired);
        }
        let Some(pending) = owner.selection.pending.as_ref() else {
            return Err(VaultNativeStatus::ViewingStale);
        };
        if *pending.token != install.bytes {
            return Err(VaultNativeStatus::InvalidHandle);
        }
        if pending.target_generation != owner.selection.generation.wrapping_add(1) {
            owner.selection.pending = None;
            return Err(VaultNativeStatus::ViewingStale);
        }
        if pending.staged.is_none() {
            return Err(VaultNativeStatus::Pending);
        }
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        if matches!(session.state, SessionState::Round(_))
            || owner.scans.round.accepted.is_some()
            || owner.scans.round.closing.is_some()
        {
            return Err(VaultNativeStatus::Pending);
        }
        let pending = owner
            .selection
            .pending
            .take()
            .ok_or(VaultNativeStatus::ViewingStale)?;
        owner.selection.generation = pending.target_generation;
        owner.selection.base_ready = pending.staged;
        network::cache_installed(&mut owner);
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_viewing_install_cancel(install: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    if cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        let now = Instant::now();
        let mut owner = healthy_lock()?;
        if expire_base(&mut owner, now) {
            return Err(VaultNativeStatus::Expired);
        }
        match owner.selection.pending.as_ref() {
            Some(value) if *value.token == install.bytes => {
                owner.selection.pending = None;
                Ok(VaultNativeStatus::Ok)
            }
            Some(_) => Err(VaultNativeStatus::InvalidHandle),
            None => Err(VaultNativeStatus::ViewingStale),
        }
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_viewing_status() -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| match healthy_lock() {
        Ok(mut owner) => {
            expire_base(&mut owner, Instant::now());
            if selected_identity(&owner).is_some() {
                VaultNativeStatus::Ok
            } else if owner.selection.pending.is_some() {
                VaultNativeStatus::Pending
            } else {
                VaultNativeStatus::ViewingUnavailable
            }
        }
        Err(_) => VaultNativeStatus::Internal,
    })
    .unwrap_or(VaultNativeStatus::Internal)
}
