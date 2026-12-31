//! Window privacy proof policy. Native owns the pixels and supplies OS facts;
//! neither this proof nor a released cover grants custody admission.

use super::*;

pub(crate) const BIND: u32 = 1;
pub(crate) const PROTECT: u32 = 2;
pub(crate) const OBSERVE: u32 = 3;
pub(crate) const SETTLE: u32 = 4;
pub(crate) const WORD_SETTLED: u32 = 5;
pub(crate) const RETRY: u32 = 6;
pub(crate) const READY: u32 = 7;
pub(crate) const REMOVED: u32 = 8;
pub(crate) const DETACH: u32 = 9;
pub(crate) const SNAPSHOT: u32 = 10;

pub(crate) const OS_SAFE: u32 = 4;
pub(crate) const SURFACES_SAFE: u32 = 8;
pub(crate) const WORD_BORROW: u32 = 16;
pub(crate) const NATIVE_FAULT: u32 = 32;
pub(crate) const FORCE: u32 = 64;
pub(crate) const SELECTION_RETIRED: u32 = 128;
pub(crate) const DID_REMOVE: u32 = 256;
pub(crate) const ATTACH: u32 = 512;
// The custody inventory, in the two low bits of the facts.
pub(crate) const INVENTORY_DEFERRED: u32 = 0;
pub(crate) const INVENTORY_EMPTY: u32 = 1;
pub(crate) const INVENTORY_OCCUPIED: u32 = 2;
pub(crate) const INVENTORY_UNAVAILABLE: u32 = 3;
const KNOWN_FACTS: u32 = 1023;
const MAX_EPOCH: u64 = i64::MAX as u64;

pub(crate) const HELD: u32 = 1;
pub(crate) const RELEASABLE: u32 = 2;
pub(crate) const PUBLISH: u32 = 4;
pub(crate) const INSTALL: u32 = 8;
pub(crate) const ATTACHED: u32 = 16;
pub(crate) const EXHAUSTED: u32 = 32;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub(crate) enum State {
    Open = 1,
    Locked = 2,
    Empty = 3,
    LockUnconfirmed = 4,
    Unavailable = 5,
}

impl State {
    fn from_wire(value: u32) -> Result<Self, VaultNativeStatus> {
        match value {
            1 => Ok(Self::Open),
            2 => Ok(Self::Locked),
            3 => Ok(Self::Empty),
            4 => Ok(Self::LockUnconfirmed),
            5 => Ok(Self::Unavailable),
            _ => Err(VaultNativeStatus::InvalidInput),
        }
    }

    fn guidance(self) -> bool {
        matches!(self, Self::LockUnconfirmed | Self::Unavailable)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Tuple {
    cover: u64,
    selection: u64,
    state: State,
}

#[derive(Clone, Copy)]
#[repr(u32)]
pub(crate) enum Reply {
    Snapshot = 0,
    Remove = 1,
    Released = 2,
    Unsafe = 3,
    Stale = 4,
}

#[repr(C)]
pub struct VaultPrivacyCoverResult {
    pub status: VaultNativeStatus,
    pub reply: u32,
    pub owner: u64,
    pub cover_epoch: u64,
    pub selection_epoch: u64,
    pub state: u32,
    pub flags: u32,
}

impl VaultPrivacyCoverResult {
    fn failure(status: VaultNativeStatus) -> Self {
        Self {
            status,
            reply: Reply::Unsafe as u32,
            owner: 0,
            cover_epoch: 0,
            selection_epoch: 0,
            state: 0,
            flags: HELD | INSTALL,
        }
    }
}

pub(super) struct PrivacyCover {
    owner: u64,
    serial: u64,
    current: Tuple,
    // Storage is an OS observation: 0 unknown, 1 empty, 2 occupied, 3 unavailable.
    inventory: u32,
    inventory_resolved: bool,
    attached: bool,
    held: bool,
    waiting: bool,
    release: Option<Tuple>,
    exhausted: bool,
    // Projection of SessionControl's existing managed retirement epoch.
    // Pending, completion, duplicate OS reports and executor retry are one Lock.
    lock_epoch: Option<u64>,
}

impl PrivacyCover {
    /// A cover installed and released between two observations also revokes work.
    pub(super) fn uncovered_open_epoch(&self) -> Option<u64> {
        (self.attached
            && !self.held
            && !self.exhausted
            && !self.inventory_unavailable()
            && self.current.state == State::Open)
            .then_some(self.current.cover)
    }

    pub(super) fn inventory_unavailable(&self) -> bool {
        self.inventory == INVENTORY_UNAVAILABLE
    }
}

impl Default for PrivacyCover {
    fn default() -> Self {
        Self {
            owner: 0,
            serial: 0,
            current: Tuple {
                cover: 1,
                selection: 1,
                state: State::Unavailable,
            },
            inventory: INVENTORY_DEFERRED,
            inventory_resolved: false,
            attached: false,
            held: true,
            waiting: false,
            release: None,
            exhausted: false,
            lock_epoch: None,
        }
    }
}

impl PrivacyCover {
    fn bump(&mut self, selection: bool) -> bool {
        let next_cover = self
            .current
            .cover
            .checked_add(1)
            .filter(|value| *value <= MAX_EPOCH);
        let next_selection = if selection {
            self.current
                .selection
                .checked_add(1)
                .filter(|value| *value <= MAX_EPOCH)
        } else {
            Some(self.current.selection)
        };
        match (next_cover, next_selection) {
            (Some(cover), Some(selection)) => {
                self.current.cover = cover;
                self.current.selection = selection;
                true
            }
            _ => {
                self.exhausted = true;
                self.attached = false;
                self.held = true;
                self.release = None;
                false
            }
        }
    }

    fn protect(&mut self, next: State, selection: bool, force: bool) -> u32 {
        let changed = !self.held
            || self.current.state != next
            || selection
            || force
            || self.release.is_some();
        self.held = true;
        self.release = None;
        if !changed {
            return 0;
        }
        if !self.bump(selection) {
            return INSTALL;
        }
        self.current.state = next;
        INSTALL | if self.attached { PUBLISH } else { 0 }
    }

    fn record_inventory(&mut self, event: u32, facts: u32) {
        if event != SNAPSHOT && facts & 3 != 0 {
            if self.inventory == INVENTORY_DEFERRED {
                self.inventory_resolved = true;
            }
            self.inventory = facts & 3;
        }
    }

    fn apply(
        &mut self,
        event: u32,
        facts: u32,
        next: State,
        policy_safe: bool,
        candidate: Option<Tuple>,
        lock_epoch: Option<u64>,
    ) -> Result<(Reply, u32), VaultNativeStatus> {
        let inventory_resolved = std::mem::take(&mut self.inventory_resolved);
        let os_safe = facts & (OS_SAFE | SURFACES_SAFE) == OS_SAFE | SURFACES_SAFE
            && facts & WORD_BORROW == 0;
        let changed = next != self.current.state;
        let retired = facts & SELECTION_RETIRED != 0;
        if self.exhausted {
            return Ok((
                Reply::Unsafe,
                if matches!(event, SNAPSHOT | WORD_SETTLED) {
                    0
                } else {
                    INSTALL
                },
            ));
        }
        if let Some(epoch) = lock_epoch
            && self.lock_epoch != Some(epoch)
        {
            self.lock_epoch = Some(epoch);
            self.release = None;
            if !self.bump(true) {
                return Ok((Reply::Unsafe, INSTALL));
            }
        }
        // SessionControl accounts for a managed Lock once. Native state changes
        // and redundant selection-retired facts must not count it again.
        let retire = |value: bool| value && lock_epoch.is_none();
        match event {
            BIND => {
                let Some(serial) = self
                    .serial
                    .checked_add(1)
                    .filter(|value| *value <= MAX_EPOCH)
                else {
                    self.exhausted = true;
                    self.held = true;
                    self.attached = false;
                    self.release = None;
                    return Ok((Reply::Unsafe, INSTALL));
                };
                self.serial = serial;
                self.owner = self.serial;
                self.attached = facts & ATTACH != 0;
                self.waiting = false;
                let effects = self.protect(
                    next,
                    retire(retired || changed && next != State::Open),
                    true,
                );
                Ok((Reply::Snapshot, effects))
            }
            PROTECT => Ok((
                Reply::Snapshot,
                self.protect(
                    next,
                    retire(retired || changed && next != State::Open),
                    facts & FORCE != 0,
                ),
            )),
            OBSERVE => {
                if !changed && !retired {
                    if inventory_resolved {
                        self.waiting = false;
                        let effects = self.protect(next, false, true);
                        return Ok((Reply::Snapshot, effects));
                    }
                    return Ok((Reply::Snapshot, 0));
                }
                if !retired && self.current.state == State::Locked && next == State::Open {
                    self.release = None;
                    self.current.state = next;
                    Ok((Reply::Snapshot, if self.attached { PUBLISH } else { 0 }))
                } else {
                    self.waiting = false;
                    let effects = self.protect(next, retire(retired || changed), true);
                    Ok((Reply::Snapshot, effects))
                }
            }
            SETTLE => {
                // An already-active word/quiz scope is not an OS departure.
                // Its read and surface guards still apply to Ready/Removed.
                if self.held || facts & OS_SAFE == 0 || next.guidance() {
                    let effects =
                        self.protect(next, retire(retired || next.guidance() && changed), true);
                    Ok((Reply::Snapshot, effects))
                } else {
                    if changed {
                        self.release = None;
                    }
                    // Already-painted public Lock may advance privacy generation
                    // without adding a plate or another frame dependency.
                    if changed && next != State::Open && !self.bump(retire(true)) {
                        return Ok((Reply::Unsafe, INSTALL));
                    }
                    self.current.state = next;
                    // A public PIN or addition frame already conceals the prior wallet.
                    // Publish its retired selection before another draft is admitted.
                    // A managed lock can advance the epoch even if already locked.
                    let publish = self.attached && next == State::Locked;
                    Ok((Reply::Snapshot, if publish { PUBLISH } else { 0 }))
                }
            }
            WORD_SETTLED => {
                if !self.held {
                    return Ok((Reply::Snapshot, 0));
                }
                let effects = self.protect(
                    next,
                    retire(retired || changed && next != State::Open),
                    true,
                );
                // The OS plate is already installed; do not reenter word cleanup.
                Ok((Reply::Snapshot, effects & !INSTALL))
            }
            RETRY => {
                if !self.waiting || !self.held || !self.attached {
                    return Ok((Reply::Snapshot, 0));
                }
                if changed || os_safe && policy_safe {
                    self.waiting = false;
                    let effects = self.protect(next, retire(changed && next != State::Open), true);
                    Ok((Reply::Snapshot, effects))
                } else {
                    Ok((Reply::Snapshot, 0))
                }
            }
            READY | REMOVED => {
                // A word borrow is its own protected surface. A stray public
                // Ready must not interrupt it or introduce ordinary navigation
                // cover work; the real OS transition installs protection first.
                if event == READY && facts & WORD_BORROW != 0 {
                    return Ok((Reply::Unsafe, 0));
                }
                if changed {
                    let effects = self.protect(next, retire(next != State::Open), true);
                    return Ok((Reply::Stale, effects));
                }
                if candidate != Some(self.current) {
                    return Ok((Reply::Stale, 0));
                }
                if event == READY {
                    if !self.attached || !os_safe || !policy_safe {
                        self.waiting = true;
                        if !self.held {
                            let effects = self.protect(next, false, true);
                            return Ok((Reply::Stale, effects));
                        }
                        return Ok((Reply::Unsafe, 0));
                    }
                    if self.release.is_some() {
                        return Ok((Reply::Unsafe, 0));
                    }
                    self.waiting = false;
                    self.release = Some(self.current);
                    Ok((Reply::Remove, 0))
                } else {
                    if self.release != candidate {
                        return Ok((Reply::Unsafe, 0));
                    }
                    self.release = None;
                    if facts & DID_REMOVE != 0 && self.attached && os_safe && policy_safe {
                        self.held = false;
                        self.waiting = false;
                        Ok((Reply::Released, 0))
                    } else {
                        self.waiting = true;
                        let effects = if facts & DID_REMOVE != 0 {
                            self.protect(next, false, true)
                        } else {
                            0
                        };
                        Ok((Reply::Unsafe, effects))
                    }
                }
            }
            DETACH => {
                self.attached = false;
                self.waiting = false;
                Ok((Reply::Snapshot, self.protect(next, false, true)))
            }
            SNAPSHOT => Ok((Reply::Snapshot, 0)),
            _ => Err(VaultNativeStatus::InvalidInput),
        }
    }

    fn result(&self, reply: Reply, effects: u32, releasable: bool) -> VaultPrivacyCoverResult {
        VaultPrivacyCoverResult {
            status: VaultNativeStatus::Ok,
            reply: reply as u32,
            owner: self.owner,
            cover_epoch: self.current.cover,
            selection_epoch: self.current.selection,
            state: self.current.state as u32,
            flags: effects
                | if self.held { HELD } else { 0 }
                | if releasable && self.attached && !self.exhausted {
                    RELEASABLE
                } else {
                    0
                }
                | if self.attached { ATTACHED } else { 0 }
                | if self.exhausted { EXHAUSTED } else { 0 },
        }
    }
}

#[cfg(test)]
mod tests;

fn state(owner: &ViewingOwner, inventory: u32, facts: u32) -> State {
    if facts & NATIVE_FAULT != 0
        || owner.lifecycle.session_control.cleanup_faulted()
        || inventory == INVENTORY_UNAVAILABLE
    {
        State::Unavailable
    } else if owner.lifecycle.session_control.lock_pending() || owner.selection.wallet_transition {
        State::LockUnconfirmed
    } else if owner.selection.wallet.is_some() && selected_identity(owner).is_some() {
        State::Open
    } else {
        match inventory {
            INVENTORY_EMPTY => State::Empty,
            INVENTORY_OCCUPIED => State::Locked,
            _ => State::Unavailable,
        }
    }
}

fn inventory_pending(owner: &ViewingOwner, inventory: u32, facts: u32) -> bool {
    inventory == INVENTORY_DEFERRED
        && facts & NATIVE_FAULT == 0
        && !owner.lifecycle.session_control.cleanup_faulted()
        && !owner.lifecycle.session_control.lock_pending()
        && !owner.selection.wallet_transition
        && !(owner.selection.wallet.is_some() && selected_identity(owner).is_some())
}

fn releasable(owner: &ViewingOwner, inventory: u32, facts: u32, state: State) -> bool {
    if inventory_pending(owner, inventory, facts) {
        return false;
    }
    state.guidance()
        || (!owner.selection.wallet_transition
            && !owner.lifecycle.session_control.lock_or_fault()
            && owner.selection.pending.is_none()
            && owner.selection.pending_hidden.is_none()
            && owner
                .selection
                .closing_hidden
                .as_ref()
                .is_none_or(|value| !value.has_claims()))
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_privacy_transition(
    event: u32,
    context: u64,
    facts: u32,
    cover_epoch: u64,
    selection_epoch: u64,
    candidate_state: u32,
) -> VaultPrivacyCoverResult {
    let _entry = crate::network_api::entry();
    catch_unwind(|| {
        let common = 63;
        let allowed_facts = common
            | if matches!(event, BIND | PROTECT) {
                FORCE
            } else {
                0
            }
            | if matches!(event, BIND | PROTECT | OBSERVE | SETTLE) {
                SELECTION_RETIRED
            } else {
                0
            }
            | if event == REMOVED { DID_REMOVE } else { 0 }
            | if event == BIND { ATTACH } else { 0 };
        if !(BIND..=SNAPSHOT).contains(&event)
            || facts & !KNOWN_FACTS != 0
            || facts & !allowed_facts != 0
            || context > MAX_EPOCH
            || (event == BIND) != (context == 0)
        {
            return Err(VaultNativeStatus::InvalidInput);
        }
        let candidate = if matches!(event, READY | REMOVED) {
            if cover_epoch == 0
                || selection_epoch == 0
                || cover_epoch > MAX_EPOCH
                || selection_epoch > MAX_EPOCH
            {
                return Err(VaultNativeStatus::InvalidInput);
            }
            Some(Tuple {
                cover: cover_epoch,
                selection: selection_epoch,
                state: State::from_wire(candidate_state)?,
            })
        } else {
            if cover_epoch != 0 || selection_epoch != 0 || candidate_state != 0 {
                return Err(VaultNativeStatus::InvalidInput);
            }
            None
        };
        let mut owner = healthy_lock()?;
        if event != BIND && context != owner.lifecycle.privacy_cover.owner {
            return Err(VaultNativeStatus::ViewingStale);
        }
        owner.lifecycle.privacy_cover.record_inventory(event, facts);
        let next = if event == SNAPSHOT {
            owner.lifecycle.privacy_cover.current.state
        } else {
            state(&owner, owner.lifecycle.privacy_cover.inventory, facts)
        };
        let allowed = releasable(&owner, owner.lifecycle.privacy_cover.inventory, facts, next);
        let lock_epoch = if event == SNAPSHOT {
            None
        } else {
            owner
                .lifecycle
                .session_control
                .privacy_lock_epoch(owner.selection.generation, owner.selection.wallet_epoch)?
        };
        let (reply, effects) = owner
            .lifecycle
            .privacy_cover
            .apply(event, facts, next, allowed, candidate, lock_epoch)?;
        Ok(owner
            .lifecycle
            .privacy_cover
            .result(reply, effects, allowed))
    })
    .unwrap_or(Err(VaultNativeStatus::Internal))
    .unwrap_or_else(VaultPrivacyCoverResult::failure)
}

#[cfg(any(target_os = "android", test))]
pub(crate) fn delivery_failed(event: u32, result: &VaultPrivacyCoverResult) {
    if event != READY
        || result.status != VaultNativeStatus::Ok
        || result.reply != Reply::Remove as u32
    {
        return;
    }
    if let Ok(mut owner) = healthy_lock() {
        let cover = &mut owner.lifecycle.privacy_cover;
        if cover.owner == result.owner
            && cover.current.cover == result.cover_epoch
            && cover.current.selection == result.selection_epoch
            && cover.current.state as u32 == result.state
            && cover.release == Some(cover.current)
        {
            cover.release = None;
        }
    }
}
