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
    pub purpose: Purpose,
    pub scope: Scope,
    pub index: DiversifierIndex,
    pub recipient: PaymentAddress,
}

/// Untrusted replica. It contains neither a pin constructor nor a full
/// viewing key. The candidate ID commits to the profile and address policy.
#[derive(Clone, PartialEq, Eq)]
pub struct Snapshot {
    pub network: NetworkId,
    pub id: AccountCommitment,
    pub fingerprint: [u8; 32],
    pub minimum: Mode,
    pub generation: u64,
    pub issued: Vec<Issued>,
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

fn derive(network: NetworkId, request: Issue) -> Result<Issued> {
    let source = fixture(network)?
        .account_export()
        .map_err(|_| Failure::Source)?;
    let account = vault_core::AccountContext::from_ufvk(
        network,
        &source.canonical_ufvk,
        source.account_commitment,
    )
    .map_err(|_| Failure::Source)?;
    let sapling = account.sapling_dfvk();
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

/// Represents a trusted comparison service, never a Wallet database row.
/// The service retains the complete latest ordered snapshot. No digest
/// supplied by the caller can substitute for comparison with that copy.
pub struct Authority {
    pin: Pin,
    latest: Snapshot,
    pending: Option<Snapshot>,
}

impl Authority {
    /// Only for a known fresh fixture. Calling this on recovery would reset
    /// the high-water mark. A missing authority offers no recovery operation.
    pub fn enroll_fixture(
        network: NetworkId,
        requested: Mode,
        frame: &[u8],
        comparison_confirmed: bool,
    ) -> Result<Self> {
        if !comparison_confirmed {
            return Err(Failure::Comparison);
        }
        let vault = fixture(network)?;
        let identity = vault
            .process_viewing_identity()
            .map_err(|_| Failure::Source)?;
        let source = identity.account_export().map_err(|_| Failure::Source)?;
        let local = Projection::from_local(&source).map_err(|_| Failure::Source)?;
        let pin = local.pin().map_err(|_| Failure::Source)?;
        let authority = Self {
            pin,
            latest: Snapshot {
                network,
                id: local.profile().commitment().map_err(|_| Failure::Source)?,
                fingerprint: *source.seed_fingerprint.as_bytes(),
                minimum: requested,
                generation: 0,
                issued: Vec::new(),
            },
            pending: None,
        };
        authority.check_frame(frame, requested)?;
        Ok(authority)
    }

    fn check_frame(&self, frame: &[u8], mode: Mode) -> Result<()> {
        let admitted = Admission::verify(frame, &self.pin, mode).map_err(|_| Failure::Pairing)?;
        if let Some(keys) = admitted.pq_keys() {
            let vault = fixture(self.latest.network)?;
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
        if self.pending.is_some() {
            return Err(Failure::Stale);
        }
        Ok(&self.latest)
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
        if let Some(request) = issue {
            let entry = derive(current.network, request)?;
            if next.issued.iter().any(|old| {
                old.recipient == entry.recipient
                    || (old.scope == entry.scope && old.index == entry.index)
            }) {
                return Err(Failure::Issuance);
            }
            next.issued.push(entry);
        }
        next.minimum = mode;
        next.generation = next.generation.checked_add(1).ok_or(Failure::Issuance)?;
        self.pending = Some(next.clone());
        Ok(next)
    }

    /// Model readback after a durable write. A failed confirmation leaves
    /// both versions unusable until the exact pending state is reconciled.
    pub fn confirm(&mut self, saved: &Snapshot, frame: &[u8]) -> Result<()> {
        if self.pending.as_ref() != Some(saved) {
            return Err(Failure::Stale);
        }
        self.check_frame(frame, saved.minimum)?;
        self.latest = self.pending.take().ok_or(Failure::Stale)?;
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
        let expected = derive(self.latest.network, Issue::DefaultChange)?;
        if expected.recipient != *address || !self.latest.issued.contains(&expected) {
            return Err(Failure::Issuance);
        }
        Ok(())
    }
}
