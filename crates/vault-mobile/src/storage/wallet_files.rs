//! Ciphertext-only wallet files and the root preparation journal under the
//! installed vault directory. Every file operation is anchored to the held
//! directory descriptor and serialized by the storage area lock.

use std::{ffi::CStr, io, path::PathBuf};

use super::files::Directory;

pub(crate) const DOCUMENT_BYTES: usize = vault_store::multi_wallet::DOCUMENT_BYTES;
pub(crate) const COUNTER_BYTES: usize = vault_store::multi_wallet::COUNTER_BYTES;
pub(crate) const JOURNAL_BYTES: usize = 25;
pub(crate) const ROOT_RECORD_BYTES: usize = 103;

const DOCUMENT: &CStr = c"wallets.bin";
const COUNTER: &CStr = c"attempts.bin";
const JOURNAL: &CStr = c"root.prepare";
const ROOT_RECORD: &CStr = c"root.bin";
const JOURNAL_PREFIX: &[u8; 8] = b"VVMINIT1";

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum OrphanState {
    Absent,
    RootOnly,
    DocumentOnly,
    Both,
    PrepareOnly,
}

impl OrphanState {
    pub(crate) const fn code(self) -> u8 {
        match self {
            Self::Absent => 0,
            Self::PrepareOnly => 1,
            Self::RootOnly => 2,
            Self::DocumentOnly => 3,
            Self::Both => 4,
        }
    }
}

fn invalid() -> io::Error {
    io::Error::from(io::ErrorKind::InvalidData)
}

fn storage() -> io::Error {
    io::Error::from(io::ErrorKind::Other)
}

pub(crate) struct WalletFiles {
    directory: Directory,
    uncertain: bool,
}

impl WalletFiles {
    pub(crate) fn new(directory: Directory) -> Self {
        Self {
            directory,
            uncertain: false,
        }
    }

    pub(crate) fn is_uncertain(&self) -> bool {
        self.uncertain
    }

    fn require_available(&self) -> io::Result<()> {
        if self.uncertain {
            return Err(storage());
        }
        Ok(())
    }

    fn read(&self, name: &CStr, len: usize) -> io::Result<Option<Vec<u8>>> {
        self.directory.read_exact(name, len)
    }

    pub(crate) fn document(&self) -> io::Result<Option<Vec<u8>>> {
        self.read(DOCUMENT, DOCUMENT_BYTES)
    }

    pub(crate) fn document_required(&self) -> io::Result<Vec<u8>> {
        self.document()?.ok_or_else(invalid)
    }

    pub(crate) fn counter(&self) -> io::Result<Option<Vec<u8>>> {
        self.read(COUNTER, COUNTER_BYTES)
    }

    /// Reads the counter once, re-reads once on failure so a transient error
    /// does not lose the checkpoint, and only then unlinks the unusable fixed
    /// name without following links. An absent counter is reported as `None`.
    pub(crate) fn counter_or_lost(&mut self) -> io::Result<Option<Vec<u8>>> {
        match self.counter() {
            Ok(value) => Ok(value),
            Err(first) => match self.counter() {
                Ok(value) => Ok(value),
                Err(second) => {
                    if crate::storage::files::Directory::structural_error(&first)
                        && crate::storage::files::Directory::structural_error(&second)
                    {
                        self.discard_counter()?;
                        Ok(None)
                    } else {
                        Err(second)
                    }
                }
            },
        }
    }

    fn read_back(&self, name: &CStr, expected: &[u8]) -> io::Result<()> {
        match self.read(name, expected.len())? {
            Some(bytes) if bytes == expected => Ok(()),
            _ => Err(invalid()),
        }
    }

    /// Writes and reads back one attempt checkpoint. Counter replacement never
    /// latches custody uncertainty.
    pub(crate) fn persist_counter(&mut self, bytes: &[u8]) -> io::Result<()> {
        if bytes.len() != COUNTER_BYTES {
            return Err(invalid());
        }
        self.require_available()?;
        self.directory.write_atomic(COUNTER, bytes)?;
        self.read_back(COUNTER, bytes)
    }

    /// Writes and reads back the custody document. A failure before rename is
    /// retryable; any replacement attempt or readback mismatch latches
    /// uncertainty, as does an uncertain writer.
    pub(crate) fn persist_document(&mut self, bytes: &[u8]) -> io::Result<()> {
        if bytes.len() != DOCUMENT_BYTES {
            return Err(invalid());
        }
        self.require_available()?;
        match self.directory.write_atomic_disposition(DOCUMENT, bytes) {
            Ok(()) => {}
            Err((error, replaced)) => {
                if replaced {
                    self.uncertain = true;
                }
                return Err(error);
            }
        }
        if let Err(error) = self.read_back(DOCUMENT, bytes) {
            self.uncertain = true;
            return Err(error);
        }
        Ok(())
    }

    pub(crate) fn root_record(&self) -> io::Result<Option<Vec<u8>>> {
        self.read(ROOT_RECORD, ROOT_RECORD_BYTES)
    }

    fn validated_journal(&self) -> io::Result<Option<Vec<u8>>> {
        let Some(bytes) = self.read(JOURNAL, JOURNAL_BYTES)? else {
            return Ok(None);
        };
        if &bytes[..8] != JOURNAL_PREFIX
            || bytes[8] > 1
            || !bytes[9..].iter().any(|byte| *byte != 0)
        {
            return Err(invalid());
        }
        Ok(Some(bytes))
    }

    fn journal_bytes(store_id: &[u8; 16], finished: bool) -> Vec<u8> {
        let mut bytes = Vec::with_capacity(JOURNAL_BYTES);
        bytes.extend_from_slice(JOURNAL_PREFIX);
        bytes.push(u8::from(finished));
        bytes.extend_from_slice(store_id);
        bytes
    }

    fn require_store_id(store_id: &[u8; 16]) -> io::Result<()> {
        if store_id.iter().all(|byte| *byte == 0) {
            return Err(storage());
        }
        Ok(())
    }

    /// Starts root creation: records the pending journal before native stores
    /// the root. Existing custody or an uncertain writer refuses the write.
    pub(crate) fn prepare_root(&mut self, store_id: &[u8; 16]) -> io::Result<()> {
        self.require_available()?;
        Self::require_store_id(store_id)?;
        if self.document()?.is_some() {
            return Err(storage());
        }
        self.directory
            .write_atomic(JOURNAL, &Self::journal_bytes(store_id, false))
    }

    /// Marks the journal finished after native durably stored the root.
    pub(crate) fn finish_root(&mut self, store_id: &[u8; 16]) -> io::Result<()> {
        self.require_available()?;
        let previous = self.validated_journal()?.ok_or_else(storage)?;
        if &previous[9..] != store_id {
            return Err(storage());
        }
        self.directory
            .write_atomic(JOURNAL, &Self::journal_bytes(store_id, true))
    }

    /// Finishes a journal left pending by an interrupted root addition.
    pub(crate) fn finish_root_if_present(&mut self, store_id: &[u8; 16]) -> io::Result<()> {
        self.require_available()?;
        Self::require_store_id(store_id)?;
        if self.document()?.is_some() {
            return Err(storage());
        }
        let Some(journal) = self.validated_journal()? else {
            return Ok(());
        };
        if &journal[9..] != store_id {
            return Err(storage());
        }
        if journal[8] == 0 {
            self.directory
                .write_atomic(JOURNAL, &Self::journal_bytes(store_id, true))?;
        }
        Ok(())
    }

    /// Removes a journal for an empty store with no root.
    pub(crate) fn clear_prepare_only(&mut self, root_present: bool) -> io::Result<()> {
        if root_present || self.document()?.is_some() {
            return Err(storage());
        }
        if self.validated_journal()?.is_some() && !self.directory.remove_and_sync(JOURNAL)? {
            self.uncertain = true;
            return Err(storage());
        }
        Ok(())
    }

    /// Creates the first authenticated empty document and clears its journal.
    pub(crate) fn create_document(&mut self, bytes: &[u8], store_id: &[u8; 16]) -> io::Result<()> {
        self.require_available()?;
        if bytes.len() != DOCUMENT_BYTES || &bytes[12..28] != store_id {
            return Err(storage());
        }
        let pending = self.validated_journal()?;
        if let Some(journal) = pending.as_ref()
            && (journal[8] != 1 || &journal[9..] != store_id)
        {
            return Err(storage());
        }
        self.directory.write_atomic(DOCUMENT, bytes)?;
        if pending.is_some() {
            match self.directory.remove_and_sync(JOURNAL) {
                Ok(true) => {}
                Ok(false) | Err(_) => {
                    self.uncertain = true;
                    return Err(storage());
                }
            }
        }
        Ok(())
    }

    /// Reports which custody artifacts survive for the native root fact.
    pub(crate) fn classify(&mut self, root_present: bool) -> io::Result<OrphanState> {
        let document = self.document()?.is_some();
        let journal = self.validated_journal()?.is_some();
        Ok(match (root_present, document, journal) {
            (true, true, _) => OrphanState::Both,
            (true, false, _) => OrphanState::RootOnly,
            (false, true, _) => OrphanState::DocumentOnly,
            (false, false, true) => OrphanState::PrepareOnly,
            (false, false, false) => OrphanState::Absent,
        })
    }

    /// Clears the uncertainty latch only when an authenticated read proves the
    /// empty store carries no document, counter, journal or root record.
    pub(crate) fn reconcile_empty(&mut self) -> io::Result<()> {
        if self.root_record()?.is_some()
            || self.document()?.is_some()
            || self.counter()?.is_some()
            || self.validated_journal()?.is_some()
        {
            return Err(storage());
        }
        self.uncertain = false;
        Ok(())
    }

    #[cfg(test)]
    pub(crate) fn test_write_marker(&mut self, bytes: &[u8]) -> io::Result<()> {
        self.directory.write_atomic(c"wallet-test-marker", bytes)
    }

    #[cfg(test)]
    pub(crate) fn reset_test_files(&mut self) {
        use std::os::unix::ffi::OsStrExt;
        let path = self.directory.path_for_test();
        let base = PathBuf::from(std::ffi::OsStr::from_bytes(path.to_bytes()));
        for name in [DOCUMENT, COUNTER, JOURNAL, ROOT_RECORD] {
            let full = base.join(std::ffi::OsStr::from_bytes(name.to_bytes()));
            let _ = std::fs::remove_file(full);
        }
        self.uncertain = false;
    }

    #[cfg(test)]
    pub(crate) fn set_test_file(&mut self, name: &str, bytes: &[u8]) -> io::Result<()> {
        use std::os::unix::{ffi::OsStrExt, fs::PermissionsExt};
        let target = match name {
            "wallets.bin" => DOCUMENT,
            "attempts.bin" => COUNTER,
            _ => return Err(invalid()),
        };
        let path = self.directory.path_for_test();
        let full = PathBuf::from(std::ffi::OsStr::from_bytes(path.to_bytes()))
            .join(std::ffi::OsStr::from_bytes(target.to_bytes()));
        if bytes.is_empty() {
            match std::fs::remove_file(&full) {
                Ok(()) => Ok(()),
                Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(()),
                Err(error) => Err(error),
            }
        } else {
            std::fs::write(&full, bytes)?;
            std::fs::set_permissions(&full, std::fs::Permissions::from_mode(0o600))
        }
    }

    pub(crate) fn latch_uncertainty(&mut self) {
        self.uncertain = true;
    }

    pub(crate) fn discard_counter(&mut self) -> io::Result<()> {
        self.directory.unlink_fixed_and_sync(COUNTER)
    }

    pub(crate) fn reconcile_authenticated(&mut self) {
        self.uncertain = false;
    }

    pub(crate) fn write_root_record(
        &mut self,
        envelope: &[u8],
        store_id: &[u8; 16],
    ) -> io::Result<()> {
        self.require_available()?;
        if envelope.len() != ROOT_RECORD_BYTES {
            return Err(invalid());
        }
        if self.document()?.is_some() || self.root_record()?.is_some() {
            return Err(storage());
        }
        let journal = self.validated_journal()?.ok_or_else(storage)?;
        if journal[8] != 0 || &journal[9..] != store_id {
            return Err(storage());
        }
        match self.directory.write_atomic_disposition(ROOT_RECORD, envelope) {
            Ok(()) => {}
            Err((error, replaced)) => {
                if replaced {
                    self.uncertain = true;
                }
                return Err(error);
            }
        }
        if self.read_back(ROOT_RECORD, envelope).is_err() {
            self.uncertain = true;
            return Err(storage());
        }
        let finished = Self::journal_bytes(store_id, true);
        if self
            .directory
            .write_atomic_disposition(JOURNAL, &finished)
            .is_err()
            || self.read_back(JOURNAL, &finished).is_err()
        {
            self.uncertain = true;
            return Err(storage());
        }
        Ok(())
    }
}

#[cfg(test)]
mod flow_tests;
#[cfg(test)]
mod tests;
