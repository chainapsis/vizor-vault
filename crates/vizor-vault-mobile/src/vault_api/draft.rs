use super::*;
use vizor_vault_store::native_vault::{BackupQuizSnapshot, VaultError};

impl DraftOwner {
    pub(super) fn expire(&mut self, now: Instant) -> bool {
        let lifetime = self
            .confirming
            .as_ref()
            .map(|pending| (pending.opened_at, pending.timeout));
        if lifetime
            .is_some_and(|(opened_at, timeout)| now.saturating_duration_since(opened_at) >= timeout)
        {
            self.reset();
            true
        } else {
            false
        }
    }

    pub(super) fn begin(
        &mut self,
        words: Option<&[u16]>,
        now: Instant,
    ) -> Result<VaultNativeToken, VaultNativeStatus> {
        self.expire(now);
        if self.pending.is_some() || self.confirming.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let (draft, provenance) = match words {
            Some(words) => (
                VaultDraft::restore(words).map_err(|_| VaultNativeStatus::InvalidInput)?,
                BackupProvenance::Restored,
            ),
            None => (
                VaultDraft::generate().map_err(|_| VaultNativeStatus::Unavailable)?,
                BackupProvenance::Generated,
            ),
        };
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        self.pending = Some(PendingDraft {
            token: Zeroizing::new(token.bytes),
            draft,
            provenance,
        });
        Ok(token)
    }

    pub(super) fn current(
        &mut self,
        token: &VaultNativeToken,
        now: Instant,
    ) -> Result<&PendingDraft, VaultNativeStatus> {
        if self.expire(now) {
            return Err(VaultNativeStatus::Expired);
        }
        if self
            .confirming
            .as_ref()
            .is_some_and(|pending| *pending.token == token.bytes)
        {
            return Err(VaultNativeStatus::Pending);
        }
        self.pending
            .as_ref()
            .filter(|pending| *pending.token == token.bytes)
            .ok_or(VaultNativeStatus::InvalidLease)
    }

    fn current_mut(
        &mut self,
        token: &VaultNativeToken,
        now: Instant,
    ) -> Result<&mut PendingDraft, VaultNativeStatus> {
        if self.expire(now) {
            return Err(VaultNativeStatus::Expired);
        }
        if self
            .confirming
            .as_ref()
            .is_some_and(|pending| *pending.token == token.bytes)
        {
            return Err(VaultNativeStatus::Pending);
        }
        self.pending
            .as_mut()
            .filter(|pending| *pending.token == token.bytes)
            .ok_or(VaultNativeStatus::InvalidLease)
    }

    pub(super) fn words(
        &mut self,
        token: &VaultNativeToken,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        let draft = &self.current(token, now)?.draft;
        let words = draft
            .word_indices()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let mut bytes = Zeroizing::new(Vec::with_capacity(WORD_COUNT * 2));
        for word in words.iter() {
            bytes.extend_from_slice(&word.to_be_bytes());
        }
        Ok(bytes)
    }

    pub(super) fn quiz_payload(
        &mut self,
        token: &VaultNativeToken,
        now: Instant,
        action: impl FnOnce(&mut VaultDraft) -> Result<BackupQuizSnapshot, VaultError>,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        let pending = self.current_mut(token, now)?;
        let result = match action(&mut pending.draft) {
            Ok(result) => result,
            Err(VaultError::EntropyUnavailable) => {
                self.pending = None;
                return Err(VaultNativeStatus::Unavailable);
            }
            Err(_) => return Err(VaultNativeStatus::BindingMismatch),
        };
        // Fixed native packet. Terminal outcomes carry zero option slots.
        let mut bytes = Zeroizing::new(Vec::with_capacity(22));
        bytes.extend_from_slice(&[1, result.outcome as u8, result.index, result.remaining]);
        bytes.extend_from_slice(&result.generation.to_be_bytes());
        for option in result.options.iter() {
            bytes.extend_from_slice(&option.to_be_bytes());
        }
        Ok(bytes)
    }

    pub(super) fn quiz_return(
        &mut self,
        token: &VaultNativeToken,
        now: Instant,
    ) -> VaultNativeStatus {
        let pending = match self.current_mut(token, now) {
            Ok(pending) => pending,
            Err(status) => return status,
        };
        match pending.draft.return_to_backup_words() {
            Ok(()) => VaultNativeStatus::Ok,
            Err(_) => VaultNativeStatus::BindingMismatch,
        }
    }

    pub(super) fn take_quiz_completion(
        &mut self,
        token: &VaultNativeToken,
        now: Instant,
    ) -> Result<VaultDraft, VaultNativeStatus> {
        let pending = self.current(token, now)?;
        if !pending.draft.backup_quiz_verified() {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let pending = self.pending.take().ok_or(VaultNativeStatus::InvalidLease)?;
        self.confirming = Some(ConfirmingDraft {
            token: pending.token,
            opened_at: now,
            timeout: DRAFT_TIMEOUT,
        });
        Ok(pending.draft)
    }

    pub(super) fn take_restore_completion(
        &mut self,
        token: &VaultNativeToken,
        now: Instant,
    ) -> Result<VaultDraft, VaultNativeStatus> {
        if self.current(token, now)?.provenance != BackupProvenance::Restored {
            return Err(VaultNativeStatus::BindingMismatch);
        }
        let pending = self.pending.take().ok_or(VaultNativeStatus::InvalidLease)?;
        self.confirming = Some(ConfirmingDraft {
            token: pending.token,
            opened_at: now,
            timeout: DRAFT_TIMEOUT,
        });
        Ok(pending.draft)
    }

    pub(super) fn commit_confirmation(
        &mut self,
        token: &VaultNativeToken,
        payload: Result<Zeroizing<Vec<u8>>, VaultNativeStatus>,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        if self.expire(now) {
            return Err(VaultNativeStatus::Expired);
        }
        if self
            .confirming
            .as_ref()
            .is_none_or(|pending| *pending.token != token.bytes)
        {
            return Err(VaultNativeStatus::InvalidLease);
        }
        self.confirming = None;
        payload
    }

    /// Creates the one generated draft owned by an admitted setup parent.
    pub(super) fn setup_create(&mut self, now: Instant) -> Result<(), VaultNativeStatus> {
        self.expire(now);
        if self.pending.is_some() || self.confirming.is_some() {
            return Err(VaultNativeStatus::Pending);
        }
        let draft = VaultDraft::generate().map_err(|_| VaultNativeStatus::Unavailable)?;
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        self.pending = Some(PendingDraft {
            token: Zeroizing::new(token.bytes),
            draft,
            provenance: BackupProvenance::Generated,
        });
        Ok(())
    }

    /// Replaces any previous setup draft with the checksum-validated restore
    /// words. A checksum failure leaves no draft behind.
    pub(super) fn setup_restore(
        &mut self,
        words: &[u16],
        now: Instant,
    ) -> Result<(), VaultNativeStatus> {
        self.expire(now);
        self.reset();
        let draft = match VaultDraft::restore(words) {
            Ok(draft) => draft,
            Err(_) => return Err(VaultNativeStatus::InvalidInput),
        };
        let token = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        self.pending = Some(PendingDraft {
            token: Zeroizing::new(token.bytes),
            draft,
            provenance: BackupProvenance::Restored,
        });
        Ok(())
    }

    /// The forty-eight big-endian word indices of the pending setup draft.
    pub(super) fn setup_words(
        &self,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        if self.expire_for_read(now) {
            return Err(VaultNativeStatus::Expired);
        }
        let pending = self
            .pending
            .as_ref()
            .ok_or(VaultNativeStatus::InvalidLease)?;
        let words = pending
            .draft
            .word_indices()
            .map_err(|_| VaultNativeStatus::Internal)?;
        let mut bytes = Zeroizing::new(Vec::with_capacity(WORD_COUNT * 2));
        for word in words.iter() {
            bytes.extend_from_slice(&word.to_be_bytes());
        }
        Ok(bytes)
    }

    /// One backup-quiz action over the pending setup draft, returning the same
    /// twenty-two byte packet the native display already decodes.
    pub(super) fn setup_quiz(
        &mut self,
        now: Instant,
        action: impl FnOnce(&mut VaultDraft) -> Result<BackupQuizSnapshot, VaultError>,
    ) -> Result<SetupQuiz, VaultNativeStatus> {
        if self.expire_for_read(now) {
            return Err(VaultNativeStatus::Expired);
        }
        let pending = self
            .pending
            .as_mut()
            .ok_or(VaultNativeStatus::InvalidLease)?;
        let result = match action(&mut pending.draft) {
            Ok(result) => result,
            Err(VaultError::EntropyUnavailable) => {
                self.pending = None;
                return Err(VaultNativeStatus::Unavailable);
            }
            Err(_) => return Err(VaultNativeStatus::BindingMismatch),
        };
        let mut packet = Zeroizing::new(Vec::with_capacity(22));
        packet.extend_from_slice(&[1, result.outcome as u8, result.index, result.remaining]);
        packet.extend_from_slice(&result.generation.to_be_bytes());
        for option in result.options.iter() {
            packet.extend_from_slice(&option.to_be_bytes());
        }
        Ok(SetupQuiz {
            outcome: result.outcome as u32,
            index: u32::from(result.index),
            remaining: u32::from(result.remaining),
            generation: result.generation,
            packet,
        })
    }

    pub(super) fn setup_quiz_return(&mut self, now: Instant) -> Result<(), VaultNativeStatus> {
        if self.expire_for_read(now) {
            return Err(VaultNativeStatus::Expired);
        }
        let pending = self
            .pending
            .as_mut()
            .ok_or(VaultNativeStatus::InvalidLease)?;
        pending
            .draft
            .return_to_backup_words()
            .map_err(|_| VaultNativeStatus::BindingMismatch)
    }

    /// A zeroizing copy of the pending setup draft handle for one save step.
    pub(super) fn setup_token(
        &self,
        now: Instant,
    ) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
        if self.expire_for_read(now) {
            return Err(VaultNativeStatus::Expired);
        }
        let pending = self
            .pending
            .as_ref()
            .ok_or(VaultNativeStatus::InvalidLease)?;
        Ok(Zeroizing::new(pending.token.to_vec()))
    }

    fn expire_for_read(&self, now: Instant) -> bool {
        let lifetime = self
            .confirming
            .as_ref()
            .map(|pending| (pending.opened_at, pending.timeout));
        lifetime
            .is_some_and(|(opened_at, timeout)| now.saturating_duration_since(opened_at) >= timeout)
    }

    pub(super) fn reset(&mut self) {
        self.pending = None;
        self.confirming = None;
    }

    pub(super) fn abort(&mut self, token: &VaultNativeToken, now: Instant) -> VaultNativeStatus {
        if self.expire(now) {
            return VaultNativeStatus::Expired;
        }
        let matches = self
            .pending
            .as_ref()
            .is_some_and(|pending| *pending.token == token.bytes)
            || self
                .confirming
                .as_ref()
                .is_some_and(|pending| *pending.token == token.bytes);
        if !matches {
            return VaultNativeStatus::InvalidLease;
        }
        self.reset();
        VaultNativeStatus::Ok
    }
}
