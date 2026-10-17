//! Process-lived viewing identity, separate from request and signing authority.

use super::*;
use seal_core::native_vault::{PAYLOAD_BYTES, VaultProcessViewingIdentity};
use std::sync::Arc;

const INSTALL_TIMEOUT: Duration = Duration::from_secs(120);
static VIEWING: OnceLock<Mutex<ViewingOwner>> = OnceLock::new();

#[repr(C)]
pub struct SealViewingInstallResult {
    pub status: SealNativeStatus,
    pub install: SealNativeToken,
}

impl SealViewingInstallResult {
    fn failure(status: SealNativeStatus) -> Self {
        Self {
            status,
            install: SealNativeToken {
                bytes: [0; HANDLE_BYTES],
            },
        }
    }
}

struct PendingInstall {
    token: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Instant,
    target_generation: u64,
    staged: Option<Arc<VaultProcessViewingIdentity>>,
}

#[derive(Default)]
struct ViewingOwner {
    generation: u64,
    pending: Option<PendingInstall>,
    ready: Option<Arc<VaultProcessViewingIdentity>>,
}

#[derive(Clone)]
pub(super) struct ViewingSnapshot {
    pub(super) generation: u64,
    pub(super) identity: Arc<VaultProcessViewingIdentity>,
}

fn owner() -> &'static Mutex<ViewingOwner> {
    VIEWING.get_or_init(|| Mutex::new(ViewingOwner::default()))
}

fn expire_pending(owner: &mut ViewingOwner, now: Instant) -> bool {
    if owner
        .pending
        .as_ref()
        .is_some_and(|pending| now.saturating_duration_since(pending.opened_at) >= INSTALL_TIMEOUT)
    {
        owner.pending = None;
        true
    } else {
        false
    }
}

pub(super) fn snapshot() -> Result<ViewingSnapshot, SealNativeStatus> {
    let owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    let identity = owner
        .ready
        .as_ref()
        .cloned()
        .ok_or(SealNativeStatus::ViewingUnavailable)?;
    Ok(ViewingSnapshot {
        generation: owner.generation,
        identity,
    })
}

/// The only nested owner order is ViewingOwner then SessionOwner. The closure
/// is deliberately tiny; validation and signing must happen outside this fence.
pub(super) fn with_publication_fence<T>(
    generation: u64,
    f: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, SealNativeStatus> {
    let session = OWNER.get_or_init(|| Mutex::new(SessionOwner::default()));
    with_publication_fence_for(session, generation, f)
}

pub(super) fn with_publication_fence_for<T>(
    session: &Mutex<SessionOwner>,
    generation: u64,
    f: impl FnOnce(&mut SessionOwner, bool) -> T,
) -> Result<T, SealNativeStatus> {
    let viewing = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
    let current = (viewing.ready.is_some() && viewing.generation == generation)
        || cfg!(test) && generation == 0;
    let mut session = session.lock().map_err(|_| SealNativeStatus::Internal)?;
    Ok(f(&mut session, current))
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_viewing_install_begin() -> SealViewingInstallResult {
    let result = catch_unwind(|| {
        let now = Instant::now();
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        expire_pending(&mut owner, now);
        if owner.pending.is_some() {
            return Err(SealNativeStatus::Pending);
        }
        let token = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
        let target_generation = owner.generation.wrapping_add(1);
        owner.pending = Some(PendingInstall {
            token: Zeroizing::new(token),
            opened_at: now,
            target_generation,
            staged: None,
        });
        Ok(SealNativeToken { bytes: token })
    })
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(install) => SealViewingInstallResult {
            status: SealNativeStatus::Ok,
            install,
        },
        Err(status) => SealViewingInstallResult::failure(status),
    }
}

/// Derives and stages viewing-only identity. It never publishes `Ready`.
/// # Safety
/// `payload` must be readable for exactly `len` bytes and cleared by the native
/// platform owner before it calls `seal_viewing_install_commit`.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_viewing_install_prepare(
    install: SealNativeToken,
    payload: *const u8,
    len: usize,
) -> SealNativeStatus {
    catch_unwind(AssertUnwindSafe(|| {
        if payload.is_null() || len != PAYLOAD_BYTES {
            return SealNativeStatus::InvalidInput;
        }
        {
            let now = Instant::now();
            let mut owner = match owner().lock() {
                Ok(owner) => owner,
                Err(_) => return SealNativeStatus::Internal,
            };
            if expire_pending(&mut owner, now) {
                return SealNativeStatus::Expired;
            }
            let Some(pending) = owner.pending.as_ref() else {
                return SealNativeStatus::ViewingStale;
            };
            if *pending.token != install.bytes {
                return SealNativeStatus::InvalidHandle;
            }
            if pending.staged.is_some() {
                return SealNativeStatus::Pending;
            }
        }
        let material =
            match vault_api::selected_material(unsafe { std::slice::from_raw_parts(payload, len) })
            {
                Ok(material) => material,
                Err(status) => return status,
            };
        let identity = match material.into_process_viewing_identity() {
            Ok(identity) => Arc::new(identity),
            Err(_) => return SealNativeStatus::Internal,
        };
        let now = Instant::now();
        let mut owner = match owner().lock() {
            Ok(owner) => owner,
            Err(_) => return SealNativeStatus::Internal,
        };
        if expire_pending(&mut owner, now) {
            return SealNativeStatus::Expired;
        }
        let expected_generation = owner.generation.wrapping_add(1);
        let Some(pending) = owner.pending.as_mut() else {
            return SealNativeStatus::ViewingStale;
        };
        if *pending.token != install.bytes {
            return SealNativeStatus::ViewingStale;
        }
        if pending.target_generation != expected_generation {
            owner.pending = None;
            return SealNativeStatus::ViewingStale;
        }
        pending.staged = Some(identity);
        SealNativeStatus::Ok
    }))
    .unwrap_or(SealNativeStatus::Internal)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_viewing_install_commit(install: SealNativeToken) -> SealNativeStatus {
    catch_unwind(|| {
        let now = Instant::now();
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        if expire_pending(&mut owner, now) {
            return Err(SealNativeStatus::Expired);
        }
        let Some(pending) = owner.pending.as_ref() else {
            return Err(SealNativeStatus::ViewingStale);
        };
        if *pending.token != install.bytes {
            return Err(SealNativeStatus::InvalidHandle);
        }
        if pending.target_generation != owner.generation.wrapping_add(1) {
            owner.pending = None;
            return Err(SealNativeStatus::ViewingStale);
        }
        if pending.staged.is_none() {
            return Err(SealNativeStatus::Pending);
        }
        let pending = owner.pending.take().ok_or(SealNativeStatus::ViewingStale)?;
        let identity = pending.staged.ok_or(SealNativeStatus::Pending)?;
        owner.generation = pending.target_generation;
        owner.ready = Some(identity);
        Ok(SealNativeStatus::Ok)
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_viewing_install_cancel(install: SealNativeToken) -> SealNativeStatus {
    catch_unwind(|| {
        let now = Instant::now();
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        if expire_pending(&mut owner, now) {
            return Err(SealNativeStatus::Expired);
        }
        match owner.pending.as_ref() {
            Some(pending) if *pending.token == install.bytes => {
                owner.pending = None;
                Ok(SealNativeStatus::Ok)
            }
            Some(_) => Err(SealNativeStatus::InvalidHandle),
            None => Err(SealNativeStatus::ViewingStale),
        }
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_viewing_invalidate() -> SealNativeStatus {
    catch_unwind(|| {
        let mut owner = owner().lock().map_err(|_| SealNativeStatus::Internal)?;
        owner.pending = None;
        owner.ready = None;
        owner.generation = owner.generation.wrapping_add(1);
        Ok(SealNativeStatus::Ok)
    })
    .unwrap_or(Err(SealNativeStatus::Internal))
    .unwrap_or_else(|status| status)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_viewing_status() -> SealNativeStatus {
    catch_unwind(|| match owner().lock() {
        Ok(mut owner) => {
            expire_pending(&mut owner, Instant::now());
            if owner.ready.is_some() {
                SealNativeStatus::Ok
            } else if owner.pending.is_some() {
                SealNativeStatus::Pending
            } else {
                SealNativeStatus::ViewingUnavailable
            }
        }
        Err(_) => SealNativeStatus::Internal,
    })
    .unwrap_or(SealNativeStatus::Internal)
}

#[cfg(test)]
pub(super) fn reset_for_test() {
    if let Ok(mut owner) = owner().lock() {
        *owner = ViewingOwner::default();
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use seal_core::native_vault::{VaultDraft, WORD_COUNT};

    fn payload() -> Zeroizing<Vec<u8>> {
        let mut words = Zeroizing::new([0u16; WORD_COUNT]);
        words[23] = 102;
        let draft = VaultDraft::restore_for_network(words.as_slice(), SIGNER_NETWORK).unwrap();
        let answers = Zeroizing::new(draft.confirmation_positions().map(|i| words[i as usize]));
        Zeroizing::new(
            draft
                .confirm(answers.as_slice())
                .unwrap()
                .protected_payload()
                .unwrap()
                .to_vec(),
        )
    }

    #[test]
    fn prepare_cancel_commit_and_invalidate_never_publish_stale_viewing_data() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = payload();
        let first = seal_viewing_install_begin();
        assert_eq!(first.status, SealNativeStatus::Ok);
        assert_eq!(seal_viewing_status(), SealNativeStatus::Pending);
        assert_eq!(snapshot().err(), Some(SealNativeStatus::ViewingUnavailable));
        assert_eq!(
            unsafe {
                seal_vault_viewing_install_prepare(first.install, payload.as_ptr(), payload.len())
            },
            SealNativeStatus::Ok
        );
        assert_eq!(snapshot().err(), Some(SealNativeStatus::ViewingUnavailable));
        assert_eq!(
            seal_viewing_install_cancel(first.install),
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_viewing_install_commit(first.install),
            SealNativeStatus::ViewingStale
        );

        crate::install_viewing_for_test(payload.as_slice());
        let ready = snapshot().unwrap();
        assert_ne!(ready.generation, 0);
        native_api::with_owner(|owner| owner.state = SessionState::Idle).unwrap();
        assert_eq!(seal_viewing_status(), SealNativeStatus::Ok);
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Ok);
        assert_eq!(seal_viewing_status(), SealNativeStatus::ViewingUnavailable);
        assert!(!with_publication_fence(ready.generation, |_owner, current| current).unwrap());
    }
}
