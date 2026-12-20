//! One value-free session projection and one context-echo policy. Native reads
//! and forwards this metadata; Dart never predicts a custody transition.

use super::*;

#[derive(Clone, Copy, PartialEq, Eq)]
struct Context {
    kind: u32,
    generation: u64,
}

/// `VaultSessionSnapshotResult::flags`.
pub(crate) const SNAPSHOT_LOCK_FAILED: u32 = 1;
pub(crate) const SNAPSHOT_ADDITION: u32 = 1 << 1;
pub(crate) const SNAPSHOT_RUST_OPERATION_ACTIVE: u32 = 1 << 2;
pub(crate) const SNAPSHOT_PRIVATE_PRESENTATION: u32 = 1 << 3;

#[derive(Clone, Copy, PartialEq, Eq)]
struct Facts {
    selection: u32,
    hidden: u32,
    fault: u32,
    context: Context,
    flags: u32,
    // A replacement while both projections are unavailable must still advance.
    generation: u64,
    wallet_epoch: u64,
}

struct BoundData {
    id: Zeroizing<[u8; HANDLE_BYTES]>,
    context: Context,
}

#[derive(Default)]
pub(super) struct Presentation {
    revision: u64,
    previous: Option<Facts>,
    data_owner: Option<BoundData>,
}

#[repr(C)]
pub struct VaultSessionSnapshotResult {
    pub status: VaultNativeStatus,
    pub selection: u32,
    pub hidden: u32,
    pub fault: u32,
    pub revision: u64,
    pub generation: u64,
    pub kind: u32,
    pub flags: u32,
}

impl VaultSessionSnapshotResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            selection: 1,
            hidden: 0,
            fault: 1,
            revision: 0,
            generation: 0,
            kind: 0,
            flags: SNAPSHOT_LOCK_FAILED,
        }
    }
}

#[repr(C)]
pub struct VaultWalletContextCheckResult {
    pub status: VaultNativeStatus,
    pub required: u32,
    pub kind: u32,
    pub reserved: u32,
    pub generation: u64,
}

impl VaultWalletContextCheckResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            required: 1,
            kind: 0,
            reserved: 0,
            generation: 0,
        }
    }
}

fn context(owner: &ViewingOwner) -> Context {
    if selection_mutation_pending(owner)
        || owner.lifecycle.session_control.cleanup_faulted()
        || owner.lifecycle.privacy_cover.inventory_unavailable()
        || selected_identity(owner).is_none()
        || owner.selection.generation == 0
    {
        Context {
            kind: 0,
            generation: 0,
        }
    } else {
        Context {
            kind: if owner.selection.active_hidden.is_some() {
                2
            } else {
                1
            },
            generation: owner.selection.generation,
        }
    }
}

fn facts(owner: &ViewingOwner) -> Facts {
    let (failed, close_pending) = owner.lifecycle.session_control.presentation_flags();
    let fault = owner.lifecycle.session_control.cleanup_faulted();
    Facts {
        selection: if owner.lifecycle.session_control.lock_pending() {
            4
        } else if owner.selection.wallet_transition || network::mutation_pending(owner) {
            3
        } else if owner.selection.base_ready.is_some() {
            2
        } else {
            1
        },
        hidden: if close_pending || owner.selection.closing_hidden.is_some() {
            3
        } else if owner.selection.pending_hidden.is_some() {
            1
        } else if owner.selection.active_hidden.is_some() {
            2
        } else {
            0
        },
        fault: u32::from(fault),
        context: context(owner),
        flags: owner.activity_summary().flags()
            | if failed { SNAPSHOT_LOCK_FAILED } else { 0 }
            | if owner.selection.wallet_addition.is_some() {
                SNAPSHOT_ADDITION
            } else {
                0
            },
        generation: owner.selection.generation,
        wallet_epoch: owner.selection.wallet_epoch,
    }
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_session_snapshot(native_fault: u32) -> VaultSessionSnapshotResult {
    let _entry = crate::network_api::entry();
    catch_unwind(|| {
        if native_fault > 1 {
            return Err(VaultNativeStatus::InvalidInput);
        }
        let mut owner = healthy_lock()?;
        if native_fault != 0 {
            owner.lifecycle.session_control.report_cleanup_fault();
        }
        let current = facts(&owner);
        let projection = &mut owner.lifecycle.presentation;
        if projection.previous != Some(current) {
            let Some(revision) = projection
                .revision
                .checked_add(1)
                .filter(|revision| *revision <= i64::MAX as u64)
            else {
                owner.lifecycle.session_control.report_cleanup_fault();
                return Err(VaultNativeStatus::Internal);
            };
            projection.revision = revision;
            projection.previous = Some(current);
        }
        Ok(VaultSessionSnapshotResult {
            status: VaultNativeStatus::Ok,
            selection: current.selection,
            hidden: current.hidden,
            fault: current.fault,
            revision: projection.revision,
            generation: current.context.generation,
            kind: current.context.kind,
            flags: current.flags,
        })
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(VaultSessionSnapshotResult::failure)
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Metadata<'a> {
    method: &'a str,
    context_kind: Option<&'a str>,
    context_generation: Option<&'a str>,
    id: Option<&'a str>,
    #[serde(borrow)]
    reply: Option<Reply<'a>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Reply<'a> {
    version: Option<u32>,
    id: Option<&'a str>,
    owner_id: Option<&'a str>,
    phase: Option<&'a str>,
    outcome: Option<&'a str>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Method {
    Start,
    Read,
    Transfer,
}

fn method(value: &str) -> Option<Method> {
    match value {
        "revealAccount"
        | "revealReceiveAddress"
        | "revealQuantumSafeAccount"
        | "startUnifiedScan"
        | "startSigningScan"
        | "startVaultAddressScan" => Some(Method::Start),
        "acknowledgeSigningScanHidden" => Some(Method::Transfer),
        "readAccountReveal"
        | "adoptUnifiedScan"
        | "readSelectedScanState"
        | "consumeSelectedScanState"
        | "finishSharedSpend"
        | "sharedSpendResponseFrame"
        | "redisplaySharedSpendResponse"
        | "verifyVaultAddress" => Some(Method::Read),
        _ => None,
    }
}

fn id(value: Option<&str>) -> Result<Zeroizing<[u8; HANDLE_BYTES]>, VaultNativeStatus> {
    let value = value.ok_or(VaultNativeStatus::InvalidInput)?;
    if value.len() != 64
        || !value
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
    {
        return Err(VaultNativeStatus::InvalidInput);
    }
    let mut bytes = Zeroizing::new([0; HANDLE_BYTES]);
    hex::decode_to_slice(value, &mut *bytes).map_err(|_| VaultNativeStatus::InvalidInput)?;
    Ok(bytes)
}

fn check(
    owner: &mut ViewingOwner,
    stage: u32,
    input: Metadata<'_>,
) -> Result<VaultWalletContextCheckResult, VaultNativeStatus> {
    let Some(method) = method(input.method) else {
        return Ok(VaultWalletContextCheckResult {
            status: VaultNativeStatus::Ok,
            required: 0,
            kind: 0,
            reserved: 0,
            generation: 0,
        });
    };
    let current = context(owner);
    let generation = input
        .context_generation
        .and_then(|s| s.parse::<u64>().ok().filter(|value| value.to_string() == s))
        .ok_or(VaultNativeStatus::InvalidInput)?;
    let kind = match input.context_kind {
        Some("base") => 1,
        Some("passphrase") => 2,
        _ => return Err(VaultNativeStatus::InvalidInput),
    };
    if current.kind == 0 || current != (Context { kind, generation }) {
        return Err(VaultNativeStatus::ViewingStale);
    }
    let request = id(input.id)?;
    if method != Method::Start
        && !owner
            .lifecycle
            .presentation
            .data_owner
            .as_ref()
            .is_some_and(|value| value.context == current && *value.id == *request)
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    if stage == 2 {
        let mut next = None;
        if method == Method::Start {
            next = Some(request);
        } else if method == Method::Transfer
            && let Some(reply) = input.reply
        {
            let reviewed = reply.phase == Some("reviewing")
                && matches!(reply.outcome, Some("reviewed" | "replaced"));
            let replay = reply.phase == Some("response") && reply.outcome == Some("replay");
            if reply.version == Some(1) && reply.id == input.id && (reviewed || replay) {
                let successor = id(reply.owner_id)?;
                if successor.iter().all(|byte| *byte == 0) {
                    return Err(VaultNativeStatus::InvalidInput);
                }
                next = Some(successor);
            }
        }
        if let Some(id) = next {
            owner.lifecycle.presentation.data_owner = Some(BoundData {
                id,
                context: current,
            });
        }
    }
    Ok(VaultWalletContextCheckResult {
        status: VaultNativeStatus::Ok,
        required: 1,
        kind: current.kind,
        reserved: 0,
        generation: current.generation,
    })
}

/// Checks only bounded nonsecret method/identity metadata, never a payload.
///
/// # Safety
/// `metadata` must point to `length` live, immutable bytes for this call. The
/// caller retains and releases its buffer; Rust never stores its address.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_wallet_context_check(
    stage: u32,
    metadata: *const u8,
    length: usize,
) -> VaultWalletContextCheckResult {
    let _entry = crate::network_api::entry();
    catch_unwind(|| {
        if !matches!(stage, 1 | 2) || metadata.is_null() || !(1..=1024).contains(&length) {
            return Err(VaultNativeStatus::InvalidInput);
        }
        // SAFETY: The caller guarantees this bounded buffer remains live and
        // immutable; no slice or borrowed JSON field escapes the call.
        let bytes = unsafe { std::slice::from_raw_parts(metadata, length) };
        let input: Metadata<'_> =
            serde_json::from_slice(bytes).map_err(|_| VaultNativeStatus::InvalidInput)?;
        if method(input.method).is_none() {
            return Ok(VaultWalletContextCheckResult {
                status: VaultNativeStatus::Ok,
                required: 0,
                kind: 0,
                reserved: 0,
                generation: 0,
            });
        }
        let mut owner = healthy_lock()?;
        check(&mut owner, stage, input)
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(VaultWalletContextCheckResult::failure)
}

#[cfg(test)]
mod tests;
