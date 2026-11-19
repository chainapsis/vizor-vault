//! Pure, persist-before-probe policy. Clocks and durable writes belong to the native adapter.

use super::{MultiWalletError, RootRecord, crypt, random};
use std::sync::{
    Arc,
    atomic::{AtomicU8, Ordering},
};
use zeroize::Zeroizing;

/// Provisional policy; no claim of physical-device calibration is made.
pub const FAILURE_DECAY_MS: u64 = 3_600_000;
pub const DELAYS_MS: [u64; 9] = [0, 0, 0, 0, 0, 60_000, 300_000, 900_000, 3_600_000];
const CHECKPOINT_BYTES: usize = 100;
const MAGIC: &[u8; 8] = b"VVMTRY01";
const RESERVED: u8 = 0;
const CLAIMED: u8 = 1;
const REVOKED: u8 = 2;
const FINISHING: u8 = 3;

#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Clock {
    /// Native-provided boot identity, stable across process/engine restarts.
    pub boot: [u8; 16],
    pub milliseconds: u64,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum AttemptKind {
    Unlock,
    Reauthorize,
    Duplicate,
    Change,
    Delete,
}

/// Contains no PIN/key. A permit is single-use and bound to a store and budget revision.
pub struct Attempt {
    store: [u8; 16],
    revision: u64,
    kind: AttemptKind,
    claimed: bool,
    charged: bool,
    active: Arc<AtomicU8>,
}

/// Not a probe permit. The adapter writes checkpoint(), syncs and reads it back before ACK.
pub struct AttemptReservation {
    attempt: Attempt,
    checkpoint: Vec<u8>,
}

impl AttemptReservation {
    pub fn checkpoint(&self) -> &[u8] {
        &self.checkpoint
    }
}

impl Attempt {
    pub(super) fn claim(
        &mut self,
        store: [u8; 16],
        kind: AttemptKind,
    ) -> Result<(), MultiWalletError> {
        if self.claimed
            || self.store != store
            || self.kind != kind
            || self
                .active
                .compare_exchange(RESERVED, CLAIMED, Ordering::AcqRel, Ordering::Acquire)
                .is_err()
        {
            return Err(MultiWalletError::InvalidAttempt);
        }
        self.claimed = true;
        Ok(())
    }

    pub(super) fn valid_credential(&mut self) {
        self.charged = false;
    }
    /// Linearizes result/mutation publication against budget revocation. After this wins,
    /// native cancellation must drain the operation and settle its already durable charge.
    pub(super) fn finish(&self) -> Result<(), MultiWalletError> {
        if !self.claimed
            || self
                .active
                .compare_exchange(CLAIMED, FINISHING, Ordering::AcqRel, Ordering::Acquire)
                .is_err()
        {
            return Err(MultiWalletError::InvalidAttempt);
        }
        Ok(())
    }
}

pub struct AttemptBudget {
    store: [u8; 16],
    clock: Clock,
    failures: u32,
    decay_at: u64,
    blocked_until: u64,
    revision: u64,
    pending: bool,
    active: Option<Arc<AtomicU8>>,
}

impl AttemptBudget {
    pub fn fresh(store: [u8; 16], clock: Clock) -> Self {
        Self {
            store,
            clock,
            failures: 0,
            decay_at: clock.milliseconds,
            blocked_until: clock.milliseconds,
            revision: 0,
            pending: false,
            active: None,
        }
    }

    pub fn failures(&self) -> u32 {
        self.failures
    }

    /// Remaining conservative wait at the last authenticated clock checkpoint.
    /// Read-only: publishing a wrong-PIN result does not reserve another probe.
    pub fn remaining_delay_ms(&self) -> u64 {
        self.blocked_until.saturating_sub(self.clock.milliseconds)
    }

    fn advance(&mut self, now: Clock) -> Result<(), MultiWalletError> {
        if now.boot != self.clock.boot || now.milliseconds < self.clock.milliseconds {
            let remaining = self.blocked_until.saturating_sub(self.clock.milliseconds);
            self.blocked_until = now
                .milliseconds
                .checked_add(remaining)
                .ok_or(MultiWalletError::Overflow)?;
            self.decay_at = now.milliseconds;
        } else {
            let elapsed = now.milliseconds.saturating_sub(self.decay_at) / FAILURE_DECAY_MS;
            self.failures = self
                .failures
                .saturating_sub(u32::try_from(elapsed).unwrap_or(u32::MAX));
            self.decay_at = self
                .decay_at
                .checked_add(elapsed * FAILURE_DECAY_MS)
                .ok_or(MultiWalletError::Overflow)?;
        }
        self.clock = now;
        Ok(())
    }

    /// Call only after a complete PIN submission, then durably persist before probing.
    /// Closing the keypad before submission costs no guess. A crash after reservation costs one.
    pub fn begin(
        &mut self,
        kind: AttemptKind,
        now: Clock,
        root: &RootRecord,
    ) -> Result<AttemptReservation, MultiWalletError> {
        if root.store_id() != self.store {
            return Err(MultiWalletError::InvalidRoot);
        }
        if self.pending {
            return Err(MultiWalletError::InvalidAttempt);
        }
        self.advance(now)?;
        if self.blocked_until > now.milliseconds {
            return Err(MultiWalletError::Delayed(
                self.blocked_until - now.milliseconds,
            ));
        }
        let revision = self
            .revision
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let failures = self
            .failures
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        let delay = DELAYS_MS[(failures as usize)
            .saturating_sub(1)
            .min(DELAYS_MS.len() - 1)];
        let blocked = now
            .milliseconds
            .checked_add(delay)
            .ok_or(MultiWalletError::Overflow)?;
        self.revision = revision;
        self.failures = failures;
        self.blocked_until = blocked;
        self.pending = true;
        let active = Arc::new(AtomicU8::new(RESERVED));
        self.active = Some(Arc::clone(&active));
        let attempt = Attempt {
            store: self.store,
            revision,
            kind,
            claimed: false,
            charged: true,
            active,
        };
        // If serialization fails, the in-memory reservation remains blocked until recovery.
        let checkpoint = self.seal(root)?;
        Ok(AttemptReservation {
            attempt,
            checkpoint,
        })
    }

    /// Must receive bytes read AFTER the native fsync/replace/directory-fsync commit.
    /// Rust verifies exact identity; the native filesystem owner proves actual durability.
    pub fn acknowledge_reserved(
        &self,
        reservation: AttemptReservation,
        persisted: &[u8],
    ) -> Result<Attempt, MultiWalletError> {
        if !self.pending
            || reservation.attempt.store != self.store
            || reservation.attempt.revision != self.revision
            || !self.active.as_ref().is_some_and(|active| {
                Arc::ptr_eq(active, &reservation.attempt.active)
                    && active.load(Ordering::Acquire) == RESERVED
            })
            || reservation.checkpoint != persisted
        {
            return Err(MultiWalletError::InvalidAttempt);
        }
        Ok(reservation.attempt)
    }

    /// Native cancellation before a probe can settle conservatively without wedging the process.
    /// It never refunds the reservation or historical failures; persist the resulting checkpoint.
    pub fn abandon(&mut self) -> Result<(), MultiWalletError> {
        if !self.pending {
            return Err(MultiWalletError::InvalidAttempt);
        }
        if let Some(active) = &self.active
            && active
                .compare_exchange(RESERVED, REVOKED, Ordering::AcqRel, Ordering::Acquire)
                .is_err()
        {
            return Err(MultiWalletError::AttemptInProgress);
        }
        self.revision = self
            .revision
            .checked_add(1)
            .ok_or(MultiWalletError::Overflow)?;
        if let Some(active) = self.active.take() {
            active.store(REVOKED, Ordering::Release);
        }
        self.pending = false;
        Ok(())
    }

    /// Persist again before reporting completion. Success refunds only this reservation, never history.
    pub fn complete(&mut self, attempt: Attempt, now: Clock) -> Result<(), MultiWalletError> {
        if !self.pending
            || !attempt.claimed
            || attempt.store != self.store
            || attempt.revision != self.revision
            || !self.active.as_ref().is_some_and(|active| {
                Arc::ptr_eq(active, &attempt.active)
                    && matches!(active.load(Ordering::Acquire), CLAIMED | FINISHING)
            })
        {
            return Err(MultiWalletError::InvalidAttempt);
        }
        // No decay while a permit is outstanding, so a successful refund cannot erase another failure.
        if now.boot != self.clock.boot || now.milliseconds < self.clock.milliseconds {
            // A missed reboot or conservative clock discontinuity cannot permanently brick
            // an authenticated store. Restart the remaining wait without granting decay.
            self.advance(now)?;
        }
        if !attempt.charged {
            self.failures = self
                .failures
                .checked_sub(1)
                .ok_or(MultiWalletError::InvalidAttempt)?;
            self.blocked_until = now.milliseconds;
        }
        self.pending = false;
        if let Some(active) = &self.active {
            active.store(REVOKED, Ordering::Release);
        }
        self.active = None;
        self.advance(now)
    }

    /// A separately authenticated counter checkpoint; no passcodes or wallet ids are persisted here.
    pub fn seal(&self, root: &RootRecord) -> Result<Vec<u8>, MultiWalletError> {
        if self.store != root.store_id() {
            return Err(MultiWalletError::InvalidRoot);
        }
        let nonce = random::<12>()?;
        let mut plain = Zeroizing::new(vec![0; CHECKPOINT_BYTES]);
        plain[..8].copy_from_slice(MAGIC);
        plain[8..24].copy_from_slice(&self.store);
        plain[24..40].copy_from_slice(&self.clock.boot);
        plain[40..48].copy_from_slice(&self.clock.milliseconds.to_be_bytes());
        plain[48..52].copy_from_slice(&self.failures.to_be_bytes());
        plain[52..60].copy_from_slice(&self.decay_at.to_be_bytes());
        plain[60..68].copy_from_slice(&self.blocked_until.to_be_bytes());
        plain[68..76].copy_from_slice(&self.revision.to_be_bytes());
        plain[76] = u8::from(self.pending);
        let encrypted = crypt(
            root.key()?,
            &nonce,
            b"vault.multi-wallet.attempts.v1",
            &plain,
            true,
        )?;
        let mut result = nonce.to_vec();
        result.extend_from_slice(&encrypted);
        Ok(result)
    }

    pub fn restore(
        root: &RootRecord,
        bytes: Option<&[u8]>,
        occupied: bool,
        now: Clock,
    ) -> Result<Self, MultiWalletError> {
        // This policy is reached only after the native caller authenticates the
        // custody document. An unusable auxiliary record has no greater authority
        // than a deleted record: recover conservatively, never reset occupied wallets.
        root.key()?;
        let Some(bytes) = bytes else {
            return Self::lost_record(root, occupied, now);
        };
        match Self::restore_record(root, bytes, now) {
            Ok(budget) => Ok(budget),
            Err(
                MultiWalletError::InvalidDocument
                | MultiWalletError::AuthenticationFailed
                | MultiWalletError::UnsupportedFormat
                | MultiWalletError::InvalidClock
                | MultiWalletError::Overflow,
            ) => Self::lost_record(root, occupied, now),
            Err(error) => Err(error),
        }
    }

    fn lost_record(
        root: &RootRecord,
        occupied: bool,
        now: Clock,
    ) -> Result<Self, MultiWalletError> {
        let mut budget = Self::fresh(root.store_id(), now);
        if occupied {
            budget.failures = DELAYS_MS.len() as u32;
            budget.blocked_until = now
                .milliseconds
                .checked_add(FAILURE_DECAY_MS)
                .ok_or(MultiWalletError::Overflow)?;
        }
        Ok(budget)
    }

    fn restore_record(
        root: &RootRecord,
        bytes: &[u8],
        now: Clock,
    ) -> Result<Self, MultiWalletError> {
        if bytes.len() != 12 + CHECKPOINT_BYTES + 16 {
            return Err(MultiWalletError::InvalidDocument);
        }
        let nonce = bytes[..12]
            .try_into()
            .map_err(|_| MultiWalletError::InvalidDocument)?;
        let plain = crypt(
            root.key()?,
            &nonce,
            b"vault.multi-wallet.attempts.v1",
            &bytes[12..],
            false,
        )?;
        if &plain[..8] != MAGIC
            || plain[8..24] != root.store_id()
            || plain[76] > 1
            || plain[77..].iter().any(|b| *b != 0)
        {
            return Err(MultiWalletError::InvalidDocument);
        }
        let u64_at = |offset: usize| {
            u64::from_be_bytes(
                plain[offset..offset + 8]
                    .try_into()
                    .expect("fixed checkpoint range"),
            )
        };
        let mut budget = Self {
            store: root.store_id(),
            clock: Clock {
                boot: plain[24..40].try_into().expect("fixed boot range"),
                milliseconds: u64_at(40),
            },
            failures: u32::from_be_bytes(plain[48..52].try_into().expect("fixed count range")),
            decay_at: u64_at(52),
            blocked_until: u64_at(60),
            revision: u64_at(68),
            pending: false,
            active: None,
        };
        if budget.decay_at > budget.clock.milliseconds {
            return Err(MultiWalletError::InvalidDocument);
        }
        // An interrupted reservation remains charged, but cannot be replayed after restart.
        budget.advance(now)?;
        Ok(budget)
    }
}

impl Drop for AttemptBudget {
    fn drop(&mut self) {
        if let Some(active) = &self.active {
            // One atomic winner: a finished probe may settle; an unfinished probe is revoked.
            // A plain store here would revoke after finish() had already granted publication.
            let _ = active.fetch_update(Ordering::AcqRel, Ordering::Acquire, |state| {
                matches!(state, RESERVED | CLAIMED).then_some(REVOKED)
            });
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{sync::Barrier, thread};

    #[test]
    fn authenticated_but_invalid_counter_fields_recover_conservatively() {
        let root = RootRecord::generate().unwrap();
        let now = Clock {
            boot: [1; 16],
            milliseconds: 10,
        };
        let mut bad_relation = AttemptBudget::fresh(root.store_id(), now);
        bad_relation.decay_at = now.milliseconds + 1;
        let semantic = bad_relation.seal(&root).unwrap();
        let mut wrong_magic = Zeroizing::new(vec![0; CHECKPOINT_BYTES]);
        wrong_magic[..8].copy_from_slice(b"WRONG001");
        let nonce = [2; 12];
        let mut wrong = nonce.to_vec();
        wrong.extend_from_slice(
            &crypt(
                root.key().unwrap(),
                &nonce,
                b"vault.multi-wallet.attempts.v1",
                &wrong_magic,
                true,
            )
            .unwrap(),
        );
        for blob in [semantic, wrong] {
            let mut restored = AttemptBudget::restore(&root, Some(&blob), true, now).unwrap();
            assert_eq!(restored.failures(), DELAYS_MS.len() as u32);
            assert!(matches!(
                restored.begin(AttemptKind::Unlock, now, &root),
                Err(MultiWalletError::Delayed(FAILURE_DECAY_MS))
            ));
        }
        let mut erased = RootRecord::generate().unwrap();
        zeroize::Zeroize::zeroize(&mut erased);
        assert!(AttemptBudget::restore(&erased, Some(&[]), true, now).is_err());
    }

    fn claimed(root: &RootRecord) -> (AttemptBudget, Attempt) {
        let clock = Clock {
            boot: [1; 16],
            milliseconds: 0,
        };
        let mut budget = AttemptBudget::fresh(root.store_id(), clock);
        let reserved = budget.begin(AttemptKind::Unlock, clock, root).unwrap();
        let stored = reserved.checkpoint().to_vec();
        let mut permit = budget.acknowledge_reserved(reserved, &stored).unwrap();
        permit.claim(root.store_id(), AttemptKind::Unlock).unwrap();
        (budget, permit)
    }

    #[test]
    fn finish_and_revoke_have_one_atomic_winner() {
        let root = RootRecord::generate().unwrap();
        for _ in 0..128 {
            let (budget, permit) = claimed(&root);
            let barrier = Barrier::new(2);
            thread::scope(|scope| {
                let cancel = scope.spawn(|| {
                    barrier.wait();
                    drop(budget);
                });
                barrier.wait();
                let publication = permit.finish();
                cancel.join().unwrap();
                match publication {
                    Ok(()) => assert_eq!(permit.active.load(Ordering::Acquire), FINISHING),
                    Err(MultiWalletError::InvalidAttempt) => {
                        assert_eq!(permit.active.load(Ordering::Acquire), REVOKED);
                    }
                    Err(_) => panic!("unexpected permit outcome"),
                }
            });
        }
        // Deterministically cover both orders as well as the simultaneous race.
        let (budget, permit) = claimed(&root);
        drop(budget);
        assert!(matches!(
            permit.finish(),
            Err(MultiWalletError::InvalidAttempt)
        ));
        let (budget, permit) = claimed(&root);
        permit.finish().unwrap();
        drop(budget);
        assert_eq!(permit.active.load(Ordering::Acquire), FINISHING);
        assert!(matches!(
            permit.finish(),
            Err(MultiWalletError::InvalidAttempt)
        ));
    }
}

#[cfg(test)]
mod robustness {
    use super::*;
    use proptest::prelude::*;

    // Independent relative-time model: remaining wait and fractional-hour credit,
    // rather than the implementation's absolute blocked_until/decay_at values.
    struct Model {
        failures: u32,
        wait: u64,
        credit: u64,
        clock: Clock,
        pending: bool,
    }
    impl Model {
        fn advance(&mut self, now: Clock) {
            if now.boot != self.clock.boot || now.milliseconds < self.clock.milliseconds {
                self.credit = 0;
            } else {
                let elapsed = now.milliseconds - self.clock.milliseconds;
                self.wait = self.wait.saturating_sub(elapsed);
                self.credit += elapsed;
                self.failures = self
                    .failures
                    .saturating_sub((self.credit / FAILURE_DECAY_MS) as u32);
                self.credit %= FAILURE_DECAY_MS;
            }
            self.clock = now;
        }
    }

    proptest! {
        #![proptest_config(ProptestConfig { cases: 512, ..ProptestConfig::default() })]
        #[test]
        fn generated_reserve_ack_settle_restart_and_rebase_sequences_obey_the_shared_budget(
            operations in proptest::collection::vec((0u8..7, 0u64..7_200_001, any::<bool>()), 1..96),
        ) {
            let root = RootRecord::generate().unwrap();
            let mut now = Clock { boot: [1;16], milliseconds: 0 };
            let mut model = Model { failures: 0, wait: 0, credit: 0, clock: now, pending: false };
            let mut budget = AttemptBudget::fresh(root.store_id(), now);
            let mut reservation: Option<AttemptReservation> = None;
            let mut permit: Option<Attempt> = None;
            for (operation, elapsed, successful) in operations {
                match operation {
                    0 => {
                        if model.pending {
                            prop_assert!(matches!(budget.begin(AttemptKind::Unlock, now, &root), Err(MultiWalletError::InvalidAttempt)));
                        } else {
                            model.advance(now);
                            match budget.begin(AttemptKind::Unlock, now, &root) {
                                Ok(value) => {
                                    prop_assert_eq!(model.wait, 0);
                                    model.failures += 1;
                                    model.wait = match model.failures { 0..=5 => 0, 6 => 60_000, 7 => 300_000, 8 => 900_000, _ => 3_600_000 };
                                    model.pending = true;
                                    reservation = Some(value);
                                }
                                Err(MultiWalletError::Delayed(wait)) => prop_assert_eq!(wait, model.wait),
                                Err(other) => prop_assert!(false, "unexpected reserve refusal: {other:?}"),
                            }
                        }
                    }
                    1 => if let Some(value) = reservation.take() {
                        let mut persisted = value.checkpoint().to_vec();
                        if successful {
                            permit = Some(budget.acknowledge_reserved(value, &persisted).unwrap());
                        } else {
                            persisted[0] ^= 1;
                            prop_assert!(budget.acknowledge_reserved(value, &persisted).is_err());
                        }
                    },
                    2 => if let Some(mut value) = permit.take() {
                        value.claim(root.store_id(), AttemptKind::Unlock).unwrap();
                        if successful { value.valid_credential(); }
                        value.finish().unwrap();
                        if now.boot != model.clock.boot || now.milliseconds < model.clock.milliseconds { model.advance(now); }
                        if successful { model.failures -= 1; model.wait = 0; }
                        model.pending = false;
                        model.advance(now);
                        budget.complete(value, now).unwrap();
                    },
                    3 => {
                        if model.pending {
                            budget.abandon().unwrap();
                            model.pending = false;
                            reservation = None;
                            permit = None;
                        } else { prop_assert!(budget.abandon().is_err()); }
                    }
                    4 => {
                        let checkpoint = budget.seal(&root).unwrap();
                        drop(budget);
                        reservation = None;
                        permit = None;
                        budget = AttemptBudget::restore(&root, Some(&checkpoint), true, now).unwrap();
                        model.pending = false;
                        model.advance(now);
                    }
                    5 => { now.milliseconds += elapsed; }
                    _ => {
                        if successful { now.boot[0] = now.boot[0].wrapping_add(1); }
                        now.milliseconds = elapsed;
                    }
                }
                prop_assert_eq!(budget.failures(), model.failures);
                prop_assert_eq!(budget.remaining_delay_ms(), model.wait);
            }
        }
    }
}

#[cfg(test)]
mod clock_boundary_robustness {
    use super::*;
    use proptest::prelude::*;

    proptest! {
        #![proptest_config(ProptestConfig { cases: 512, ..ProptestConfig::default() })]
        #[test]
        fn delay_arithmetic_at_u64_clock_boundaries_never_wraps_or_refunds_charges(
            milliseconds in prop_oneof![any::<u64>(), (u64::MAX-3_600_000)..=u64::MAX],
        ) {
            let root = RootRecord::generate().unwrap();
            let now = Clock { boot: [1;16], milliseconds };
            let mut budget = AttemptBudget::fresh(root.store_id(), now);
            for failures in 1..=5 {
                let reservation = budget.begin(AttemptKind::Unlock, now, &root).unwrap();
                let checkpoint = reservation.checkpoint().to_vec();
                let mut permit = budget.acknowledge_reserved(reservation, &checkpoint).unwrap();
                permit.claim(root.store_id(), AttemptKind::Unlock).unwrap();
                permit.finish().unwrap();
                budget.complete(permit, now).unwrap();
                prop_assert_eq!(budget.failures(), failures);
            }
            match budget.begin(AttemptKind::Unlock, now, &root) {
                Ok(_) => {
                    prop_assert!(milliseconds.checked_add(60_000).is_some());
                    prop_assert_eq!(budget.failures(), 6);
                    prop_assert_eq!(budget.remaining_delay_ms(), 60_000);
                    budget.abandon().unwrap();
                }
                Err(MultiWalletError::Overflow) => {
                    prop_assert!(milliseconds.checked_add(60_000).is_none());
                    prop_assert_eq!(budget.failures(), 5);
                }
                Err(other) => prop_assert!(false, "unexpected result {other:?}"),
            }
            let old_failures = budget.failures();
            let checkpoint = budget.seal(&root).unwrap();
            let next_boot = Clock { boot: [2;16], milliseconds: u64::MAX };
            match AttemptBudget::restore(&root, Some(&checkpoint), true, next_boot) {
                Ok(restored) => prop_assert!(restored.failures() >= old_failures),
                Err(error) => prop_assert_eq!(error, MultiWalletError::Overflow),
            }
        }
    }
}
