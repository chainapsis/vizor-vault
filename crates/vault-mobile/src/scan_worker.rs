//! Exact, keyless intake claims. QR decoding/validation never owns the mutex.

use super::*;
use std::sync::{Arc, Weak};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Kind {
    Legacy,
    Spend,
}

pub(super) struct Receiving {
    pub(super) handle: [u8; HANDLE_BYTES],
    pub(super) lifetime: qr_lifetime::QrLifetime,
    pub(super) kind: Kind,
    marker: Weak<()>,
}

pub(super) struct Claim {
    marker: Arc<()>,
    handle: [u8; HANDLE_BYTES],
    generation: Option<u64>,
}

impl Claim {
    pub(super) fn take(
        handle: [u8; HANDLE_BYTES],
        kind: Kind,
        now: Instant,
    ) -> Result<(Self, SessionOwner), VaultNativeStatus> {
        native_api::with_owner(|owner| {
            if owner.is_expired(now) {
                owner.state = SessionState::Idle;
                return Err(VaultNativeStatus::Expired);
            }
            let (lifetime, generation) = match &owner.state {
                SessionState::Scanning(value) if kind == Kind::Legacy && value.handle == handle => {
                    (value.lifetime, Some(value.viewing_generation))
                }
                SessionState::SpendScanning(value)
                    if kind == Kind::Spend && value.handle == handle =>
                {
                    (value.lifetime, None)
                }
                _ => return Err(VaultNativeStatus::InvalidHandle),
            };
            if owner.scan_worker.strong_count() != 0 {
                return Err(VaultNativeStatus::Pending);
            }
            let marker = Arc::new(());
            owner.scan_worker = Arc::downgrade(&marker);
            let state = std::mem::replace(
                &mut owner.state,
                SessionState::Receiving(Receiving {
                    handle,
                    lifetime,
                    kind,
                    marker: Arc::downgrade(&marker),
                }),
            );
            Ok((
                Self {
                    marker,
                    handle,
                    generation,
                },
                SessionOwner {
                    state,
                    ..SessionOwner::default()
                },
            ))
        })?
    }

    fn matches(&self, owner: &SessionOwner) -> bool {
        matches!(&owner.state, SessionState::Receiving(value)
            if value.handle == self.handle && value.marker.ptr_eq(&Arc::downgrade(&self.marker)))
    }

    pub(super) fn publish(
        &self,
        state: SessionState,
        now: Instant,
    ) -> Result<(), VaultNativeStatus> {
        // Keep the candidate outside both guards on every unsuccessful path.
        let mut candidate = Some(state);
        let mut publish = |owner: &mut SessionOwner, current: bool| {
            if !self.matches(owner) {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            if owner.is_expired(now) {
                owner.state = SessionState::Idle;
                return Err(VaultNativeStatus::Expired);
            }
            if !current {
                owner.state = SessionState::Idle;
                return Err(VaultNativeStatus::ViewingStale);
            }
            owner.state = candidate.take().expect("candidate is published only once");
            Ok(())
        };
        match self.generation {
            Some(generation) => viewing_api::with_publication_fence(generation, publish)?,
            None => native_api::with_owner(|owner| publish(owner, true))?,
        }
    }
}

impl Drop for Claim {
    fn drop(&mut self) {
        // No payload or secret is owned here. Retire only our own marker on
        // failure/panic; an invalidation or replacement must never be reset.
        if let Ok(mut owner) = OWNER
            .get_or_init(|| Mutex::new(SessionOwner::default()))
            .lock()
            && self.matches(&owner)
        {
            owner.state = SessionState::Idle;
        }
    }
}

#[cfg(test)]
thread_local! {
    pub(super) static BEFORE_VALIDATION: std::cell::RefCell<Option<Box<dyn FnOnce()>>> =
        const { std::cell::RefCell::new(None) };
}

#[cfg(test)]
pub(super) fn before_validation() {
    BEFORE_VALIDATION.with(|hook| {
        let hook = hook.borrow_mut().take();
        if let Some(hook) = hook {
            hook();
        }
    });
}

pub(super) fn stable_error(status: VaultNativeStatus) -> StableError {
    match status {
        VaultNativeStatus::InvalidHandle | VaultNativeStatus::ViewingStale => {
            StableError::InvalidHandle
        }
        VaultNativeStatus::Expired => StableError::SessionExpired,
        VaultNativeStatus::Pending => StableError::SessionPending,
        _ => StableError::InternalError,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{sync::mpsc, thread};
    use vault_core::native_vault::{VaultDraft, WORD_COUNT};
    use vault_protocol::{UrMessageType, encode_ur_fragments};

    fn install() {
        let mut words = Zeroizing::new([0; WORD_COUNT]);
        words[23] = 102;
        let material = VaultDraft::restore_for_network(words.as_slice(), selected_network())
            .unwrap()
            .complete_restore()
            .unwrap();
        let payload = material.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
    }

    fn frames() -> Vec<String> {
        let request = Message::decode_for_ur_type(
            UrMessageType::SignRequest.as_str(),
            &crate::tests::selected_vault_wires().1,
        )
        .unwrap();
        encode_ur_fragments(&request).unwrap()
    }

    fn frame(kind: Kind, handle: VaultNativeToken, fragment: &str) -> bool {
        match kind {
            Kind::Legacy => {
                let input = serde_json::to_vec(&serde_json::json!({
                    "op":"scanframe", "handle": hex::encode(handle.bytes), "fragment":fragment
                }))
                .unwrap();
                let result: serde_json::Value =
                    serde_json::from_slice(&dispatch_bytes(&input, Instant::now())).unwrap();
                result["ok"] == true
            }
            Kind::Spend => {
                // SAFETY: Test-owned fragment remains readable throughout the call.
                let result =
                    unsafe { vault_spend_scan_frame(handle, fragment.as_ptr(), fragment.len()) };
                matches!(
                    result.status,
                    VaultNativeStatus::Ok | VaultNativeStatus::Pending
                )
            }
        }
    }

    fn begin(kind: Kind) -> VaultNativeToken {
        match kind {
            Kind::Legacy => {
                let begun = vault_custody_begin_review_scan();
                assert_eq!(begun.status, VaultNativeStatus::Ok);
                begun.handle
            }
            Kind::Spend => {
                let begun = vault_spend_scan_begin();
                assert_eq!(begun.status, VaultNativeStatus::Ok);
                begun.handle
            }
        }
    }

    fn invalidated_intake(kind: Kind, invalidate: bool) {
        let _global = global_c_abi_test_guard();
        install();
        let handle = begin(kind);
        let frames = frames();
        for fragment in &frames[..frames.len() - 1] {
            assert!(frame(kind, handle, fragment));
        }
        let fragment = frames.last().unwrap().clone();
        let (entered_tx, entered_rx) = mpsc::channel();
        let (release_tx, release_rx) = mpsc::channel();
        let worker = thread::spawn(move || {
            BEFORE_VALIDATION.with(|hook| {
                *hook.borrow_mut() = Some(Box::new(move || {
                    entered_tx.send(()).unwrap();
                    release_rx.recv_timeout(Duration::from_secs(10)).unwrap();
                }))
            });
            frame(kind, handle, &fragment)
        });
        entered_rx.recv_timeout(Duration::from_secs(5)).unwrap();
        let (cleanup_tx, cleanup_rx) = mpsc::channel();
        let cleanup = thread::spawn(move || {
            let status = if invalidate {
                vault_viewing_invalidate()
            } else {
                vault_native_cancel_handle(handle)
            };
            cleanup_tx.send(status).unwrap();
        });
        // The worker is intentionally still blocked. Cleanup must not wait for
        // UR decoding/PCZT verification or return a false drained success.
        let cleanup_status = cleanup_rx.recv_timeout(Duration::from_secs(2));
        if cleanup_status.is_ok() {
            assert_eq!(vault_spend_scan_begin().status, VaultNativeStatus::Pending);
        }
        release_tx.send(()).unwrap();
        assert!(
            !worker.join().unwrap(),
            "a retired worker published its review/preflight"
        );
        cleanup.join().unwrap();
        assert_eq!(
            cleanup_status.unwrap(),
            if invalidate {
                VaultNativeStatus::Pending
            } else {
                VaultNativeStatus::Ok
            }
        );
        assert!(native_api::with_owner(|owner| owner.is_idle()).unwrap());
        if invalidate {
            assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);
        }
    }

    #[test]
    fn legacy_validation_does_not_block_invalidation_or_publish_stale_generation() {
        invalidated_intake(Kind::Legacy, true);
    }
    #[test]
    fn legacy_validation_does_not_block_exact_cancel_or_admit_a_replacement_early() {
        invalidated_intake(Kind::Legacy, false);
    }
    #[test]
    fn spend_preflight_does_not_block_lifecycle_cleanup_or_publish_after_cancel() {
        invalidated_intake(Kind::Spend, true);
    }
    #[test]
    fn spend_preflight_does_not_block_exact_cancel() {
        invalidated_intake(Kind::Spend, false);
    }

    #[test]
    fn legacy_publication_rechecks_generation_even_when_the_exact_marker_is_still_present() {
        let _global = global_c_abi_test_guard();
        install();
        let handle = begin(Kind::Legacy);
        let frames = frames();
        for fragment in &frames[..frames.len() - 1] {
            assert!(frame(Kind::Legacy, handle, fragment));
        }
        BEFORE_VALIDATION.with(|hook| {
            *hook.borrow_mut() = Some(Box::new(|| {
                let mut viewing = viewing_api::owner().lock().unwrap();
                viewing.generation = viewing.generation.wrapping_add(1);
            }))
        });
        assert!(!frame(Kind::Legacy, handle, frames.last().unwrap()));
        assert!(native_api::with_owner(|owner| owner.is_idle()).unwrap());
    }

    #[test]
    fn unchanged_generation_publishes_ordinary_review_and_keyless_spend_preflight() {
        let _global = global_c_abi_test_guard();
        install();
        for kind in [Kind::Legacy, Kind::Spend] {
            let handle = begin(kind);
            for fragment in frames() {
                assert!(frame(kind, handle, &fragment));
            }
            native_api::with_owner(|owner| match (&owner.state, kind) {
                (SessionState::Reviewing(value), Kind::Legacy) => {
                    assert_eq!(value.handle, handle.bytes)
                }
                (SessionState::SpendAwaitingCameraStop(value), Kind::Spend) => {
                    assert_eq!(value.handle, handle.bytes)
                }
                _ => panic!("expected original review/preflight"),
            })
            .unwrap();
            assert_eq!(vault_native_cancel_handle(handle), VaultNativeStatus::Ok);
        }
    }
}
