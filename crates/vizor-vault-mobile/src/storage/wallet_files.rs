//! Ciphertext-only wallet files and the root preparation journal under the
//! installed vault directory. Every file operation is anchored to the held
//! directory descriptor and serialized by the storage area lock.

use std::{ffi::CStr, io};

use super::files::Directory;
use zeroize::Zeroizing;

pub(crate) const DOCUMENT_BYTES: usize = vizor_vault_store::multi_wallet::DOCUMENT_BYTES;
pub(crate) const COUNTER_BYTES: usize = vizor_vault_store::multi_wallet::COUNTER_BYTES;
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
    CustodyMissing,
    InterruptedSetup,
    Corrupt,
    Unavailable,
    Uncertain,
}

impl OrphanState {
    pub(crate) const fn code(self) -> u8 {
        match self {
            Self::Absent => 0,
            Self::PrepareOnly => 1,
            Self::RootOnly => 2,
            Self::DocumentOnly => 3,
            Self::Both => 4,
            Self::CustodyMissing => 5,
            Self::InterruptedSetup => 6,
            Self::Corrupt => 7,
            Self::Unavailable => 8,
            Self::Uncertain => 9,
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum RootFact {
    Absent,
    Keychain,
    WrappedKey,
}

impl RootFact {
    #[cfg(test)]
    pub(crate) const fn code(self) -> u8 {
        match self {
            Self::Absent => 0,
            Self::Keychain => 1,
            Self::WrappedKey => 2,
        }
    }

    pub(crate) const fn from_code(code: u8) -> Option<Self> {
        match code {
            0 => Some(Self::Absent),
            1 => Some(Self::Keychain),
            2 => Some(Self::WrappedKey),
            _ => None,
        }
    }
}

pub(crate) const OBSERVE_ROOT_RECORD: u8 = 1;
pub(crate) const OBSERVE_DOCUMENT: u8 = 2;
pub(crate) const OBSERVE_COUNTER: u8 = 4;
pub(crate) const OBSERVE_JOURNAL_PENDING: u8 = 8;
pub(crate) const OBSERVE_JOURNAL_FINISHED: u8 = 16;
pub(crate) const OBSERVE_UNCERTAIN: u8 = 32;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct OrphanObservation {
    pub(crate) state: OrphanState,
    pub(crate) flags: u8,
}

fn invalid() -> io::Error {
    io::Error::from(io::ErrorKind::InvalidData)
}

pub(crate) fn storage_error() -> io::Error {
    io::Error::from(io::ErrorKind::Other)
}

pub(crate) struct WalletFiles {
    directory: Directory,
    uncertain: bool,
}

impl WalletFiles {
    pub(crate) fn new(directory: Directory) -> io::Result<Self> {
        directory.remove_abandoned_temporaries(&[
            b"wallets.bin",
            b"attempts.bin",
            b"root.prepare",
            b"root.bin",
        ])?;
        Ok(Self {
            directory,
            uncertain: false,
        })
    }

    pub(crate) fn is_uncertain(&self) -> bool {
        self.uncertain
    }

    fn require_available(&self) -> io::Result<()> {
        if self.uncertain {
            return Err(storage_error());
        }
        Ok(())
    }

    fn read(&self, name: &CStr, len: usize) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
        Ok(self.directory.read_exact(name, len)?.map(Zeroizing::new))
    }

    pub(crate) fn document(&self) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
        self.read(DOCUMENT, DOCUMENT_BYTES)
    }

    pub(crate) fn document_required(&self) -> io::Result<Zeroizing<Vec<u8>>> {
        self.document()?.ok_or_else(invalid)
    }

    pub(crate) fn counter(&self) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
        self.read(COUNTER, COUNTER_BYTES)
    }

    /// Reads the counter once, re-reads once on failure so a transient error
    /// does not lose the checkpoint, and only then unlinks the unusable fixed
    /// name without following links. An absent counter is reported as `None`.
    pub(crate) fn counter_or_lost(&mut self) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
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
            Some(bytes) if &bytes[..] == expected => Ok(()),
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

    pub(crate) fn root_record(&self) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
        self.read(ROOT_RECORD, ROOT_RECORD_BYTES)
    }

    fn validate_root_record(bytes: &[u8]) -> io::Result<()> {
        if bytes.len() != ROOT_RECORD_BYTES
            || &bytes[..8] != b"VVROOT01"
            || bytes[8] != 0
            || bytes[9] != 1
            || !matches!(bytes[10], 1 | 2)
        {
            return Err(invalid());
        }
        Ok(())
    }

    /// Reads and validates the wrapped root record without following links.
    pub(crate) fn read_root_record(&self) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
        let Some(bytes) = self.root_record()? else {
            return Ok(None);
        };
        Self::validate_root_record(&bytes[..])?;
        Ok(Some(bytes))
    }

    fn file_failure(error: io::Error) -> OrphanState {
        if crate::storage::files::Directory::structural_error(&error) {
            OrphanState::Corrupt
        } else {
            OrphanState::Unavailable
        }
    }

    fn validated_journal(&self) -> io::Result<Option<Zeroizing<Vec<u8>>>> {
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
            return Err(storage_error());
        }
        Ok(())
    }

    /// Starts root creation: records the pending journal before native stores
    /// the root. Existing custody or an uncertain writer refuses the write.
    pub(crate) fn prepare_root(&mut self, store_id: &[u8; 16]) -> io::Result<()> {
        self.require_available()?;
        Self::require_store_id(store_id)?;
        if self.document()?.is_some() {
            return Err(storage_error());
        }
        let bytes = Self::journal_bytes(store_id, false);
        match self.directory.write_atomic_disposition(JOURNAL, &bytes) {
            Ok(()) => {}
            Err((error, replaced)) => {
                if replaced {
                    self.uncertain = true;
                }
                return Err(error);
            }
        }
        if self.read_back(JOURNAL, &bytes).is_err() {
            self.uncertain = true;
            return Err(storage_error());
        }
        Ok(())
    }

    /// Marks the journal finished after native durably stored the root.
    pub(crate) fn finish_root(&mut self, store_id: &[u8; 16]) -> io::Result<()> {
        self.require_available()?;
        let previous = self.validated_journal()?.ok_or_else(storage_error)?;
        if &previous[9..] != store_id {
            return Err(storage_error());
        }
        let bytes = Self::journal_bytes(store_id, true);
        match self.directory.write_atomic_disposition(JOURNAL, &bytes) {
            Ok(()) => {}
            Err((error, replaced)) => {
                if replaced {
                    self.uncertain = true;
                }
                return Err(error);
            }
        }
        if self.read_back(JOURNAL, &bytes).is_err() {
            self.uncertain = true;
            return Err(storage_error());
        }
        Ok(())
    }

    /// Finishes a journal left pending by an interrupted root addition.
    pub(crate) fn finish_root_if_present(&mut self, store_id: &[u8; 16]) -> io::Result<()> {
        self.require_available()?;
        Self::require_store_id(store_id)?;
        if self.document()?.is_some() {
            return Err(storage_error());
        }
        let Some(journal) = self.validated_journal()? else {
            return Ok(());
        };
        if &journal[9..] != store_id {
            return Err(storage_error());
        }
        if journal[8] == 0 {
            let bytes = Self::journal_bytes(store_id, true);
            match self.directory.write_atomic_disposition(JOURNAL, &bytes) {
                Ok(()) => {}
                Err((error, replaced)) => {
                    if replaced {
                        self.uncertain = true;
                    }
                    return Err(error);
                }
            }
            if self.read_back(JOURNAL, &bytes).is_err() {
                self.uncertain = true;
                return Err(storage_error());
            }
        }
        Ok(())
    }

    /// Removes a journal for an empty store with no root.
    pub(crate) fn clear_prepare_only(&mut self, root_present: bool) -> io::Result<()> {
        if root_present || self.document()?.is_some() {
            return Err(storage_error());
        }
        if self.validated_journal()?.is_some() && !self.directory.remove_and_sync(JOURNAL)? {
            self.uncertain = true;
            return Err(storage_error());
        }
        Ok(())
    }

    /// Creates the first authenticated empty document and clears its journal.
    pub(crate) fn create_document(&mut self, bytes: &[u8], store_id: &[u8; 16]) -> io::Result<()> {
        self.require_available()?;
        if bytes.len() != DOCUMENT_BYTES || &bytes[12..28] != store_id {
            return Err(storage_error());
        }
        let pending = self.validated_journal()?;
        if let Some(journal) = pending.as_ref()
            && (journal[8] != 1 || &journal[9..] != store_id)
        {
            return Err(storage_error());
        }
        match self.directory.write_atomic_disposition(DOCUMENT, bytes) {
            Ok(()) => {}
            Err((error, replaced)) => {
                if replaced {
                    self.uncertain = true;
                }
                return Err(error);
            }
        }
        if self.read_back(DOCUMENT, bytes).is_err() {
            self.uncertain = true;
            return Err(storage_error());
        }
        if pending.is_some() {
            match self.directory.remove_and_sync(JOURNAL) {
                Ok(true) => {}
                Ok(false) | Err(_) => {
                    self.uncertain = true;
                    return Err(storage_error());
                }
            }
        }
        Ok(())
    }

    /// Observes every custody artifact for the native root fact without
    /// mutating storage. Malformed files stay distinct from unavailable reads,
    /// and the counter is reported as present without turning a usable store
    /// corrupt. An interrupted wrapped setup with no counter can be cleaned up.
    ///
    /// A rooted store without a document is resumable setup only while no
    /// attempt counter exists. For the external Keychain root this holds with
    /// or without a journal: after app deletion/reinstall the files disappear
    /// while the Keychain item survives, and reusing that root is setup, not
    /// lost custody. A counter means setup already finished, so a missing
    /// document is custody missing. Wrapped-key roots additionally require a
    /// pending or finished journal. `Absent` with a finished journal, no
    /// document, no root record and no counter is the step between journal
    /// finish and the first document, which command 0 may clear as PrepareOnly.
    pub(crate) fn observe(&mut self, root_fact: RootFact) -> OrphanObservation {
        let root_record = match self.read_root_record() {
            Ok(value) => value,
            Err(error) => {
                return OrphanObservation {
                    state: Self::file_failure(error),
                    flags: 0,
                };
            }
        };
        let document = match self.document() {
            Ok(value) => value,
            Err(error) => {
                return OrphanObservation {
                    state: Self::file_failure(error),
                    flags: 0,
                };
            }
        };
        let journal = match self.validated_journal() {
            Ok(value) => value,
            Err(error) => {
                return OrphanObservation {
                    state: Self::file_failure(error),
                    flags: 0,
                };
            }
        };
        // Observation never makes an unusable attempt checkpoint corrupt. Its
        // presence still blocks cleanup of an otherwise empty setup.
        let counter_present = !matches!(self.counter(), Ok(None));
        let mut flags = 0;
        if root_record.is_some() {
            flags |= OBSERVE_ROOT_RECORD;
        }
        if document.is_some() {
            flags |= OBSERVE_DOCUMENT;
        }
        if counter_present {
            flags |= OBSERVE_COUNTER;
        }
        if let Some(journal) = &journal {
            if journal[8] == 0 {
                flags |= OBSERVE_JOURNAL_PENDING;
            } else {
                flags |= OBSERVE_JOURNAL_FINISHED;
            }
        }
        if self.uncertain {
            flags |= OBSERVE_UNCERTAIN;
        }
        let journal_pending = journal.as_ref().is_some_and(|journal| journal[8] == 0);
        let journal_finished = journal.as_ref().is_some_and(|journal| journal[8] == 1);
        let journal_present = journal_pending || journal_finished;
        let has_document = document.is_some();
        let has_record = root_record.is_some();
        let mut state = match root_fact {
            RootFact::Absent => {
                if has_document {
                    OrphanState::DocumentOnly
                } else if has_record {
                    OrphanState::CustodyMissing
                } else {
                    match (journal_pending, journal_finished, counter_present) {
                        (_, true, false) | (true, _, false) => OrphanState::PrepareOnly,
                        (false, false, false) => OrphanState::Absent,
                        _ => OrphanState::Unavailable,
                    }
                }
            }
            RootFact::Keychain => {
                if has_document {
                    if journal_pending {
                        OrphanState::Corrupt
                    } else {
                        OrphanState::Both
                    }
                } else if !counter_present {
                    OrphanState::RootOnly
                } else {
                    OrphanState::CustodyMissing
                }
            }
            RootFact::WrappedKey => {
                if has_record {
                    if has_document {
                        if journal_pending {
                            OrphanState::Corrupt
                        } else {
                            OrphanState::Both
                        }
                    } else if journal_present && !counter_present {
                        OrphanState::RootOnly
                    } else {
                        OrphanState::CustodyMissing
                    }
                } else if has_document {
                    OrphanState::CustodyMissing
                } else if journal_finished {
                    OrphanState::Corrupt
                } else if journal_pending && !counter_present {
                    OrphanState::InterruptedSetup
                } else {
                    OrphanState::Unavailable
                }
            }
        };
        if has_document && journal_pending {
            state = OrphanState::Corrupt;
        }
        if self.uncertain && !matches!(state, OrphanState::Corrupt | OrphanState::Unavailable) {
            state = OrphanState::Uncertain;
        }
        OrphanObservation { state, flags }
    }

    /// Clears the uncertainty latch only when an authenticated read proves the
    /// empty store carries no document, counter, journal or root record.
    pub(crate) fn reconcile_empty(&mut self) -> io::Result<()> {
        if self.root_record()?.is_some()
            || self.document()?.is_some()
            || self.counter()?.is_some()
            || self.validated_journal()?.is_some()
        {
            return Err(storage_error());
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
        let base = std::path::PathBuf::from(std::ffi::OsStr::from_bytes(path.to_bytes()));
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
        let full = std::path::PathBuf::from(std::ffi::OsStr::from_bytes(path.to_bytes()))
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

    #[cfg(test)]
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
        Self::require_store_id(store_id)?;
        Self::validate_root_record(envelope)?;
        self.require_available()?;
        if self.document()?.is_some() || self.root_record()?.is_some() {
            return Err(storage_error());
        }
        let journal = self.validated_journal()?.ok_or_else(storage_error)?;
        if journal[8] != 0 || &journal[9..] != store_id {
            return Err(storage_error());
        }
        match self
            .directory
            .write_atomic_disposition(ROOT_RECORD, envelope)
        {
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
            return Err(storage_error());
        }
        self.finish_root(store_id)
    }

    /// Recovery for a rooted store with no document after a post-rename setup
    /// fault. Rereads the journal, counter and any wrapped root record; accepts
    /// only a valid journal for this exact store id, no counter and a valid
    /// wrapped root record if present, then clears uncertainty without deleting
    /// any root. Any mismatch keeps the latch and reports storage.
    pub(crate) fn recover_pending_setup(&mut self, store_id: &[u8; 16]) -> io::Result<()> {
        Self::require_store_id(store_id)?;
        if self.document()?.is_some() || self.counter()?.is_some() {
            return Err(storage_error());
        }
        if let Some(record) = self.root_record()? {
            Self::validate_root_record(&record[..])?;
        }
        let journal = self.validated_journal()?.ok_or_else(storage_error)?;
        if &journal[9..] != store_id {
            return Err(storage_error());
        }
        self.uncertain = false;
        Ok(())
    }

    /// Recovery for an uncertain store with a wrapped root and no document:
    /// rereads root.bin and the journal, accepts only the exact same envelope,
    /// finishes a pending journal, and clears uncertainty without deleting the
    /// root. Any mismatch reports storage and keeps the root and latch untouched.
    pub(crate) fn recover_root_record(
        &mut self,
        envelope: &[u8],
        store_id: &[u8; 16],
    ) -> io::Result<()> {
        Self::require_store_id(store_id)?;
        Self::validate_root_record(envelope)?;
        if self.document()?.is_some() {
            return Err(storage_error());
        }
        let Some(existing) = self.root_record()? else {
            return Err(storage_error());
        };
        if &existing[..] != envelope {
            return Err(storage_error());
        }
        let journal = self.validated_journal()?.ok_or_else(storage_error)?;
        if &journal[9..] != store_id {
            return Err(storage_error());
        }
        if journal[8] == 0 {
            // Finish the journal through the normal readback path; the latch is
            // temporarily bypassed only for this exact reread recovery and stays
            // set if finishing fails.
            self.uncertain = false;
            if let Err(error) = self.finish_root(store_id) {
                self.uncertain = true;
                return Err(error);
            }
        }
        self.uncertain = false;
        Ok(())
    }
}

#[cfg(test)]
mod flow_tests;
#[cfg(test)]
mod tests;
