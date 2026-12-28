//! Stage, prepare, cancel and commit a change to the active network.

use super::*;

/// Stages a derived network of the same verified custody generation.
/// No empty-wallet or target-storage namespace exists.
///
/// # Safety
/// `generation` must remain valid, readable, and unchanged for exactly 32 bytes
/// during this call, with no concurrent mutation.
/// A non-null `authorization` must likewise remain readable for exactly
/// `authorization_len` bytes. Mainnet requires a null pointer and zero length.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_network_switch_begin(
    target: u32,
    generation: *const u8,
    len: usize,
    authorization: *const u8,
    authorization_len: usize,
) -> VaultNetworkSwitchResult {
    let _entry = entry();
    let result = catch_unwind(|| {
        let target = decode_network(target)?;
        if target == selected_network() || generation.is_null() || len != 32 {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The exact length and non-null pointer were checked, and the
        // caller contract keeps this region valid and unchanged without
        // concurrent mutation.
        let generation: [u8; 32] = unsafe { std::slice::from_raw_parts(generation, len) }
            .try_into()
            .expect("validated custody generation length");
        let mut owner = healthy_lock()?;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        quiescent(&owner, &session)?;
        refuse_hidden(&owner)?;
        if mutation_pending(&owner) {
            return Err(VaultNativeStatus::Pending);
        }
        if owner.selection.base_ready.is_none() {
            return Err(VaultNativeStatus::ViewingUnavailable);
        }
        if owner.flows.network.active_custody_generation != Some(generation) {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let authorization = if authorization_len == 0 && authorization.is_null() {
            None
        } else if authorization_len == HANDLE_BYTES && !authorization.is_null() {
            // SAFETY: The caller owns the fixed-size readable authorization region.
            Some(unsafe { std::slice::from_raw_parts(authorization, authorization_len) })
        } else {
            return Err(VaultNativeStatus::InvalidInput);
        };
        if target == NetworkId::Mainnet && authorization.is_some() {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // Testnet staging continues the verified intent, including time spent
        // authenticating. Mainnet has no preceding authorization.
        let opened_at = if target == NetworkId::Testnet {
            owner
                .flows
                .network
                .authorization
                .as_ref()
                .filter(|proof| {
                    proof.verified
                        && proof.custody_generation == generation
                        && authorization_is_current(&owner, proof)
                        && authorization == Some(proof.token.as_slice())
                })
                .and_then(|proof| proof.opened_at)
                .ok_or(VaultNativeStatus::InvalidLease)?
        } else {
            Instant::now()
        };
        let identity = owner.flows.network.caches[index(target)]
            .as_ref()
            .and_then(|cache| {
                (cache.custody_generation == generation).then(|| Arc::clone(&cache.identity))
            });
        let requires_read = identity.is_none();
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        // Consume even for a cached target; replay never reaches staging.
        owner.flows.network.authorization = None;
        owner.flows.network.pending = Some(PendingSwitch {
            token: Zeroizing::new(token.bytes),
            opened_at,
            source_epoch: ACTIVATION_EPOCH.load(Ordering::Acquire),
            source_generation: owner.selection.generation,
            source_wallet_epoch: owner.selection.wallet_epoch,
            target,
            custody_generation: generation,
            identity,
            preparing: false,
            cancelled: false,
        });
        Ok(VaultNetworkSwitchResult {
            status: VaultNativeStatus::Ok,
            token,
            requires_read: u32::from(requires_read),
        })
    })
    .unwrap_or(Err(VaultNativeStatus::Internal));
    result.unwrap_or_else(VaultNetworkSwitchResult::failure)
}

struct PreparationGuard {
    token: VaultNativeToken,
    completed: bool,
}

impl Drop for PreparationGuard {
    fn drop(&mut self) {
        if !self.completed
            && let Ok(mut owner) = healthy_lock()
            && owner
                .flows
                .network
                .pending
                .as_ref()
                .is_some_and(|p| *p.token == self.token.bytes)
        {
            let target = owner
                .flows
                .network
                .pending
                .as_ref()
                .expect("checked exact switch")
                .target;
            owner.flows.network.pending = None;
            owner.flows.network.caches[index(target)] = None;
        }
    }
}

/// # Safety
/// The native protected payload must remain valid, readable, and unchanged for
/// exactly `len` bytes during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_network_switch_prepare(
    token: VaultNativeToken,
    payload: *const u8,
    len: usize,
) -> VaultNativeStatus {
    let _entry = entry();
    catch_unwind(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return Err(VaultNativeStatus::InvalidInput);
        }
        let (target, source_base) = {
            let mut owner = healthy_lock()?;
            let pending = check_pending(&owner, &token)?;
            if pending.preparing || pending.identity.is_some() {
                return Err(VaultNativeStatus::Pending);
            }
            // Defense in depth: unreachable by construction (begin refuses hidden).
            refuse_hidden(&owner)?;
            let target = pending.target;
            let base = owner
                .selection
                .base_ready
                .as_ref()
                .map(Arc::clone)
                .ok_or(VaultNativeStatus::ViewingUnavailable)?;
            owner
                .flows
                .network
                .pending
                .as_mut()
                .expect("checked exact switch")
                .preparing = true;
            (target, base)
        };
        let mut guard = PreparationGuard {
            token,
            completed: false,
        };
        let identity = (|| {
            // SAFETY: The exact length and non-null pointer were checked, and
            // the caller contract keeps this payload valid and unchanged without
            // concurrent mutation.
            let bytes = unsafe { std::slice::from_raw_parts(payload, len) };
            let source = vault_api::selected_material(bytes)?;
            let verified_source = source
                .process_viewing_identity()
                .map_err(|_| VaultNativeStatus::Internal)?;
            if !verified_source.matches(&source_base) {
                return Err(VaultNativeStatus::BindingMismatch);
            }
            drop(source);
            let material = vault_api::material_for_network(bytes, target)?;
            let base = Arc::new(
                material
                    .into_process_viewing_identity()
                    .map_err(|_| VaultNativeStatus::Internal)?,
            );
            Ok(base)
        })();
        let mut owner = healthy_lock()?;
        let pending = owner
            .flows
            .network
            .pending
            .as_mut()
            .ok_or(VaultNativeStatus::InvalidLease)?;
        if *pending.token != guard.token.bytes {
            return Err(VaultNativeStatus::InvalidLease);
        }
        pending.preparing = false;
        guard.completed = true;
        if let Err(status) = check_pending(&owner, &guard.token) {
            if owner
                .flows
                .network
                .pending
                .as_ref()
                .is_some_and(|pending| pending.opened_at.elapsed() >= crate::SESSION_TIMEOUT)
            {
                owner.flows.network.expired =
                    owner.flows.network.pending.take().map(|value| value.token);
            } else {
                owner.flows.network.pending = None;
            }
            return Err(status);
        }
        let identity = identity?;
        let pending = owner
            .flows
            .network
            .pending
            .as_mut()
            .expect("checked switch");
        pending.identity = Some(identity);
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_network_switch_cancel(token: VaultNativeToken) -> VaultNativeStatus {
    let _entry = entry();
    if crate::viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
    catch_unwind(|| {
        let mut owner = healthy_lock()?;
        if owner
            .flows
            .network
            .authorization
            .as_ref()
            .is_some_and(|authorization| *authorization.token == token.bytes)
        {
            owner.flows.network.authorization = None;
            return Ok(VaultNativeStatus::Ok);
        }
        if owner
            .flows
            .network
            .expired
            .as_ref()
            .is_some_and(|old| **old == token.bytes)
        {
            owner.flows.network.expired = None;
            return Ok(VaultNativeStatus::Ok);
        }

        let pending = owner
            .flows
            .network
            .pending
            .as_mut()
            .ok_or(VaultNativeStatus::InvalidLease)?;
        if *pending.token != token.bytes {
            return Err(VaultNativeStatus::InvalidLease);
        }
        if pending.preparing {
            pending.cancelled = true;
            return Err(VaultNativeStatus::Pending);
        }
        owner.flows.network.pending = None;
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

/// Publishes only a ready target. Platform render/camera/credential lifetime
/// barriers must already be satisfied under the same native admission lease.
/// After the lifecycle retirement window the exact pending switch and Lock
/// fence are checked again before the target becomes active.
#[unsafe(no_mangle)]
pub extern "C" fn vault_network_switch_commit(token: VaultNativeToken) -> VaultNativeStatus {
    if ENTRY_DEPTH.with(|depth| depth.get() != 0) {
        return VaultNativeStatus::Pending;
    }
    let _exclusive = NETWORK_GATE
        .write()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    catch_unwind(|| {
        let mut owner = healthy_lock()?;
        let pending = check_pending(&owner, &token)?;
        if pending.preparing || pending.identity.is_none() {
            return Err(VaultNativeStatus::Pending);
        }
        // Defense in depth: unreachable by construction (begin refuses hidden).
        refuse_hidden(&owner)?;
        let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
        let mut session = session.lock().map_err(|_| VaultNativeStatus::Internal)?;
        quiescent(&owner, &session)?;
        let next_epoch = ACTIVATION_EPOCH
            .load(Ordering::Acquire)
            .checked_add(1)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
        let next_generation = owner
            .selection
            .generation
            .checked_add(1)
            .ok_or(VaultNativeStatus::ResourceLimit)?;
        round_api::preflight_lifecycle_retirement(&owner, &session)?;
        let retirement = round_api::begin_lifecycle_retirement(&mut owner, &mut session)?;
        drop(session);
        drop(owner);
        let retirement = retirement.release();
        #[cfg(test)]
        run_commit_window_hook_for_test();
        let mut owner = healthy_lock()?;
        if !retirement.finish_lifecycle(&mut owner) {
            return Err(VaultNativeStatus::Internal);
        }
        // Re-check the exact pending switch and Lock fence after the retirement
        // window so a cancel or Lock that arrived there cannot activate.
        check_pending(&owner, &token)?;
        let pending = owner
            .flows
            .network
            .pending
            .take()
            .ok_or(VaultNativeStatus::InvalidLease)?;
        owner.selection.base_ready = pending.identity;
        owner.selection.wallet_identity = owner.selection.base_ready.as_ref().map(Arc::clone);
        owner.flows.network.active_custody_generation = Some(pending.custody_generation);
        ACTIVE_NETWORK.store(pending.target as u8, Ordering::Release);
        ACTIVATION_EPOCH.store(next_epoch, Ordering::Release);
        owner.selection.generation = next_generation;
        cache_installed(&mut owner);
        Ok(VaultNativeStatus::Ok)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[cfg(test)]
thread_local! {
    static COMMIT_WINDOW_HOOK: std::cell::RefCell<Option<Box<dyn FnOnce()>>> =
        const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
pub(crate) fn arm_commit_window_hook_for_test(hook: impl FnOnce() + 'static) {
    COMMIT_WINDOW_HOOK.with(|slot| *slot.borrow_mut() = Some(Box::new(hook)));
}

#[cfg(test)]
fn run_commit_window_hook_for_test() {
    let hook = COMMIT_WINDOW_HOOK.with(|slot| slot.borrow_mut().take());
    if let Some(hook) = hook {
        hook();
    }
}
