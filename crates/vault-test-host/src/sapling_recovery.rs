//! Host-only model of a comparison with an independently current Vault.
//! A full, trusted copy lives outside the rollback domain of Wallet backups.
//! Losing that copy requires fresh trust. Restoring entropy alone cannot
//! authenticate the latest issuance history. No product encoding or signer.

use crate::sapling_pairing::{Admission, Mode, Pin, Projection};
use sapling::PaymentAddress;
use vault_protocol::{AccountCommitment, NetworkId};
use vault_store::native_vault::VaultDraft;
use zip32::{DiversifierIndex, Scope};

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum Failure {
    #[error("independent account comparison required")]
    Comparison,
    #[error("invalid local account")]
    Source,
    #[error("inconsistent pairing or receiver list")]
    Pairing,
    #[error("unconfirmed or stale snapshot")]
    Stale,
    #[error("invalid issuance")]
    Issuance,
}

type Result<T> = std::result::Result<T, Failure>;

/// The two operations intentionally have disjoint scope and purpose.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Purpose {
    Receive,
    Change,
}

#[derive(Clone, PartialEq, Eq)]
pub struct Issued {
    pub generation: u64,
    pub purpose: Purpose,
    pub scope: Scope,
    pub index: DiversifierIndex,
    pub recipient: PaymentAddress,
}

/// Untrusted replica. It contains neither a pin constructor nor a full
/// viewing key. The candidate ID commits to the profile and address policy.
#[derive(Clone, PartialEq, Eq)]
pub struct Snapshot {
    epoch: [u8; 32],
    pub network: NetworkId,
    pub id: AccountCommitment,
    pub fingerprint: [u8; 32],
    pub minimum: Mode,
    pub quantum_since: Option<u64>,
    pub generation: u64,
    pub issued: Vec<Issued>,
}

impl Snapshot {
    /// Local synthetic SQLite comparison image only. Fixed-width entries,
    /// explicit presence byte and exact length. Never decode an untrusted
    /// image into authority or use this as an account QR or SDK format.
    pub fn fixture_record(&self) -> Vec<u8> {
        let mut out = b"host-recovery-v1".to_vec();
        out.extend(self.epoch);
        out.push(self.network as u8);
        out.extend(self.id.as_bytes());
        out.extend(self.fingerprint);
        out.push(u8::from(self.minimum == Mode::Quantum));
        out.push(u8::from(self.quantum_since.is_some()));
        out.extend(self.quantum_since.unwrap_or(0).to_le_bytes());
        out.extend(self.generation.to_le_bytes());
        for entry in &self.issued {
            out.extend(entry.generation.to_le_bytes());
            out.push(u8::from(entry.purpose == Purpose::Change));
            out.push(u8::from(entry.scope == Scope::Internal));
            out.extend(entry.index.as_bytes());
            out.extend(entry.recipient.to_bytes());
        }
        out
    }
}

/// Only the synthetic Vault side reconstructs the original account.
/// No API accepts a scan, fingerprint, UFVK or serialized pin as authority.
fn fixture(network: NetworkId) -> Result<vault_store::native_vault::VaultMaterial> {
    let mut words = [0; 24];
    words[23] = 102;
    VaultDraft::restore_for_network(&words, network)
        .and_then(|draft| draft.complete_restore())
        .map_err(|_| Failure::Source)
}

fn derive(network: NetworkId, generation: u64, request: Issue) -> Result<Issued> {
    let source = fixture(network)?
        .account_export()
        .map_err(|_| Failure::Source)?;
    let account = vault_core::AccountContext::from_ufvk(
        network,
        source.local_ufvk().map_err(|_| Failure::Source)?,
        source.account_commitment,
    )
    .map_err(|_| Failure::Source)?;
    let sapling = account.local_sapling_dfvk().ok_or(Failure::Source)?;
    let (purpose, scope, index, recipient) = match request {
        Issue::Receive(start) => {
            let (index, address) = sapling.find_address(start).ok_or(Failure::Issuance)?;
            (Purpose::Receive, Scope::External, index, address)
        }
        Issue::DefaultChange => {
            let (index, address) = sapling.change_address();
            (Purpose::Change, Scope::Internal, index, address)
        }
    };
    Ok(Issued {
        generation,
        purpose,
        scope,
        index,
        recipient,
    })
}

pub enum Issue {
    Receive(DiversifierIndex),
    DefaultChange,
}

/// Fixture-only comparison transcript. The epoch is supplied separately
/// from the scanned body. A new comparison never inherits an earlier receipt.
pub struct Selection {
    pin: Pin,
    initial: Snapshot,
}

impl Selection {
    /// Model an independently authorized first pairing only. Recovery has
    /// no path from a body or a user-provided boolean to this constructor.
    pub fn fresh_fixture(network: NetworkId, minimum: Mode) -> Result<(Self, Snapshot)> {
        Self::for_epoch(network, minimum, rand::random())
    }

    fn for_epoch(network: NetworkId, minimum: Mode, epoch: [u8; 32]) -> Result<(Self, Snapshot)> {
        let source = fixture(network)?
            .account_export()
            .map_err(|_| Failure::Source)?;
        let local = Projection::from_local(&source).map_err(|_| Failure::Source)?;
        let initial = Snapshot {
            epoch,
            network,
            id: local.profile().commitment().map_err(|_| Failure::Source)?,
            fingerprint: *source.seed_fingerprint.as_bytes(),
            minimum,
            quantum_since: (minimum == Mode::Quantum).then_some(0),
            generation: 0,
            issued: Vec::new(),
        };
        Ok((
            Self {
                pin: local.pin().map_err(|_| Failure::Source)?,
                initial: initial.clone(),
            },
            initial,
        ))
    }

    /// Consume the independent selection, including the expected operation.
    /// Missing or replayed comparison data cannot enroll from a plain body.
    pub fn enroll(self, comparison: Option<&Snapshot>, frame: &[u8]) -> Result<History> {
        if comparison != Some(&self.initial) {
            return Err(Failure::Comparison);
        }
        let mut history = History {
            pin: self.pin,
            latest: self.initial,
            pending: None,
        };
        let mode = history.latest.minimum;
        Authority::open(Some(&mut history))?.check_frame(frame, mode)?;
        Ok(history)
    }
}

/// Independently retained, single-owner fixture history. It has no decoder,
/// reset or Clone. Both halves of an interrupted transition survive the
/// lifetime of an Authority. This is an assumption about the trust service.
pub struct History {
    pin: Pin,
    latest: Snapshot,
    pending: Option<Snapshot>,
}

pub struct Authority<'a> {
    history: &'a mut History,
}

impl<'a> Authority<'a> {
    pub fn open(history: Option<&'a mut History>) -> Result<Self> {
        Ok(Self {
            history: history.ok_or(Failure::Stale)?,
        })
    }

    fn check_frame(&self, frame: &[u8], mode: Mode) -> Result<()> {
        let admitted =
            Admission::verify(frame, &self.history.pin, mode).map_err(|_| Failure::Pairing)?;
        if let Some(keys) = admitted.pq_keys() {
            let vault = fixture(self.history.latest.network)?;
            let identity = vault
                .process_viewing_identity()
                .map_err(|_| Failure::Source)?;
            let original = vault
                .pq_account_keys(None, &identity)
                .map_err(|_| Failure::Source)?;
            if keys.public_keys() != original.public_keys() {
                return Err(Failure::Pairing);
            }
        }
        Ok(())
    }

    pub fn confirmed(&self) -> Result<&Snapshot> {
        if self.history.pending.is_some() {
            return Err(Failure::Stale);
        }
        Ok(&self.history.latest)
    }

    /// Compare the entire replica and revalidate its independently stored
    /// pairing body. An explicit empty snapshot is distinct from no record.
    pub fn resume(&self, saved: Option<&Snapshot>, frame: &[u8]) -> Result<()> {
        let latest = self.confirmed()?;
        if saved != Some(latest) {
            return Err(Failure::Stale);
        }
        self.check_frame(frame, latest.minimum)
    }

    /// A single outstanding transition covers the PQ floor and full list.
    /// The previous replica must still be current. Never accept caller-built
    /// recipients or replace the trusted state from an untrusted snapshot.
    pub fn prepare(
        &mut self,
        previous: &Snapshot,
        frame: &[u8],
        mode: Mode,
        issue: Option<Issue>,
    ) -> Result<Snapshot> {
        let current = self.confirmed()?;
        if previous != current || (current.minimum == Mode::Quantum && mode == Mode::Plain) {
            return Err(Failure::Stale);
        }
        self.check_frame(frame, mode)?;
        if mode == current.minimum && issue.is_none() {
            return Err(Failure::Issuance);
        }
        let mut next = current.clone();
        next.generation = next.generation.checked_add(1).ok_or(Failure::Issuance)?;
        if let Some(request) = issue {
            let entry = derive(current.network, next.generation, request)?;
            if next.issued.iter().any(|old| {
                old.recipient == entry.recipient
                    || (old.scope == entry.scope && old.index == entry.index)
            }) {
                return Err(Failure::Issuance);
            }
            next.issued.push(entry);
        }
        if next.minimum == Mode::Plain && mode == Mode::Quantum {
            next.quantum_since = Some(next.generation);
        }
        next.minimum = mode;
        self.history.pending = Some(next.clone());
        Ok(next)
    }

    /// Match an entire reopened row against the independently retained copy.
    pub fn recover(&self, record: &[u8], frame: &[u8]) -> Result<&Snapshot> {
        let latest = self.confirmed()?;
        if latest.fixture_record() != record {
            return Err(Failure::Stale);
        }
        self.check_frame(frame, latest.minimum)?;
        Ok(latest)
    }

    /// Model readback after a durable write. A failed confirmation leaves
    /// both versions unusable until the exact pending state is reconciled.
    pub fn confirm(&mut self, record: &[u8], frame: &[u8]) -> Result<()> {
        let saved = self.history.pending.as_ref().ok_or(Failure::Stale)?;
        if saved.fixture_record() != record {
            return Err(Failure::Stale);
        }
        self.check_frame(frame, saved.minimum)?;
        self.history.latest = self.history.pending.take().ok_or(Failure::Stale)?;
        Ok(())
    }

    /// Scan results may be unregistered. Never infer a ZIP 32 index from
    /// discovery or infer an issuance record from an outgoing transaction.
    pub fn issued_index(
        &self,
        saved: &Snapshot,
        frame: &[u8],
        scope: Scope,
        recipient: &PaymentAddress,
    ) -> Result<Option<DiversifierIndex>> {
        self.resume(Some(saved), frame)?;
        Ok(self
            .history
            .latest
            .issued
            .iter()
            .find(|entry| entry.scope == scope && entry.recipient == *recipient)
            .map(|entry| entry.index))
    }

    /// Observation alone never qualifies an output for change. Recompute
    /// the approved internal receiver even after snapshot authentication.
    pub fn check_change(
        &self,
        saved: &Snapshot,
        frame: &[u8],
        address: &PaymentAddress,
    ) -> Result<()> {
        self.resume(Some(saved), frame)?;
        let entry = self
            .history
            .latest
            .issued
            .iter()
            .find(|entry| entry.recipient == *address)
            .ok_or(Failure::Issuance)?;
        let expected = derive(
            self.history.latest.network,
            entry.generation,
            Issue::DefaultChange,
        )?;
        if *entry != expected {
            return Err(Failure::Issuance);
        }
        Ok(())
    }
}

#[cfg(test)]
pub(crate) mod persistent;
