//! Admit first-wallet setup and transfer an open selection into one-use addition setup.

use super::*;

/// Transfer an exact open selection into keyless setup authority after its drain.
/// `false` means only this transition's old claims are still draining.
pub(crate) fn begin_addition() -> Result<bool, VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let prior = {
        let mut owner = healthy_lock()?;
        match owner.wallet_addition.take() {
            Some(AdditionSetup::Draining {
                switch,
                network,
                activation,
            }) => Some((switch, network, activation)),
            Some(other) => {
                owner.wallet_addition = Some(other);
                return Err(VaultNativeStatus::ViewingStale);
            }
            None => None,
        }
    };
    let (switch, network, activation) = if let Some(prior) = prior {
        prior
    } else {
        let source = begin_action()?;
        let switch = start_switch(Some(&source), true, None)?;
        (switch, source.network, source.activation)
    };
    let status = poll_switch(&switch);
    if !matches!(status, VaultNativeStatus::Ok | VaultNativeStatus::Pending) {
        return Err(status);
    }
    let mut owner = healthy_lock()?;
    if owner.session_control.lock_or_fault()
        || !owner.wallet_transition
        || owner.wallet_epoch != switch.epoch
        || owner.wallet_addition.is_some()
        || crate::selected_network() != network
        || network::activation_epoch() != activation
        || network::mutation_pending(&owner)
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    if status == VaultNativeStatus::Pending {
        owner.wallet_addition = Some(AdditionSetup::Draining {
            switch,
            network,
            activation,
        });
        return Ok(false);
    }
    owner.wallet_transition = false;
    owner.wallet_addition = Some(AdditionSetup::Pending(SetupTicket {
        epoch: owner.wallet_epoch,
        network,
        activation,
    }));
    Ok(true)
}

fn addition_setup_is_current(owner: &ViewingOwner, ticket: &SetupTicket) -> bool {
    owner.wallet.is_none()
        && !owner.session_control.admission_blocked()
        && !owner.wallet_transition
        && owner.wallet_epoch == ticket.epoch
        && crate::selected_network() == ticket.network
        && network::activation_epoch() == ticket.activation
        && !network::mutation_pending(owner)
}

/// A second entry cannot claim an already admitted recovery flow.
pub(crate) fn claim_addition() -> Result<u64, VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    match owner.wallet_addition.take() {
        Some(AdditionSetup::Pending(mut ticket)) if addition_setup_is_current(&owner, &ticket) => {
            let epoch = owner
                .wallet_epoch
                .checked_add(1)
                .ok_or(VaultNativeStatus::Internal)?;
            owner.wallet_epoch = epoch;
            ticket.epoch = epoch;
            owner.wallet_addition = Some(AdditionSetup::Active(ticket));
            Ok(epoch)
        }
        other => {
            owner.wallet_addition = other;
            Err(VaultNativeStatus::ViewingStale)
        }
    }
}

pub(crate) fn take_addition_setup() -> Result<SetupTicket, VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    match owner.wallet_addition.take() {
        Some(AdditionSetup::Active(ticket)) if addition_setup_is_current(&owner, &ticket) => {
            owner.wallet_addition = Some(AdditionSetup::Taken {
                epoch: ticket.epoch,
                network: ticket.network,
                activation: ticket.activation,
            });
            Ok(ticket)
        }
        other => {
            owner.wallet_addition = other;
            Err(VaultNativeStatus::ViewingStale)
        }
    }
}

/// Only the exact, durably acknowledged duplicate-PIN result may retry this flow.
pub(crate) fn return_addition_setup(ticket: SetupTicket) -> Result<(), VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    if !addition_setup_is_current(&owner, &ticket)
        || !matches!(owner.wallet_addition, Some(AdditionSetup::Taken { epoch, network, activation })
            if epoch == ticket.epoch && network == ticket.network && activation == ticket.activation)
    {
        return Err(VaultNativeStatus::ViewingStale);
    }
    owner.wallet_addition = Some(AdditionSetup::Active(ticket));
    Ok(())
}

/// The exact drained attempt yields a fresh one-use ticket, never its consumed one.
/// The caller holds the wallet ABI worker fence; issuance excludes draft admission.
pub(crate) fn renew_addition_setup(epoch: u64, capacity: bool) -> Result<(), VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    let (network, activation) = match owner.wallet_addition.as_ref() {
        Some(AdditionSetup::Active(ticket)) if ticket.epoch == epoch => {
            (ticket.network, ticket.activation)
        }
        Some(AdditionSetup::Taken {
            epoch: current,
            network,
            activation,
        }) if *current == epoch => (*network, *activation),
        _ => return Err(VaultNativeStatus::ViewingStale),
    };
    if !addition_setup_is_current(
        &owner,
        &SetupTicket {
            epoch,
            network,
            activation,
        },
    ) {
        return Err(VaultNativeStatus::ViewingStale);
    }
    crate::vault_api::without_draft(|| {
        let next = owner
            .wallet_epoch
            .checked_add(1)
            .ok_or(VaultNativeStatus::Internal)?;
        owner.wallet_epoch = next;
        owner.wallet_addition = capacity.then_some(AdditionSetup::Pending(SetupTicket {
            epoch: next,
            network,
            activation,
        }));
        Ok(())
    })
}

pub(crate) fn begin_setup() -> Result<SetupTicket, VaultNativeStatus> {
    let _entry = crate::network_api::entry();
    let owner = healthy_lock()?;
    if owner.wallet.is_some()
        || owner.session_control.admission_blocked()
        || owner.wallet_transition
        || owner.base_ready.is_some()
        || owner.active_hidden.is_some()
        || owner.pending_hidden.is_some()
        || owner.closing_hidden.is_some()
        || network::mutation_pending(&owner)
    {
        return Err(VaultNativeStatus::Pending);
    }
    Ok(SetupTicket {
        epoch: owner.wallet_epoch,
        network: crate::selected_network(),
        activation: network::activation_epoch(),
    })
}
/// Whether this exact claimed addition attempt is still the current
/// addition authority. Cleanup of an older attempt must not lock a newer one.
pub(crate) fn addition_attempt_is_current(attempt_epoch: u64) -> bool {
    let _entry = crate::network_api::entry();
    let Ok(owner) = healthy_lock() else {
        return false;
    };
    match owner.wallet_addition.as_ref() {
        Some(AdditionSetup::Active(ticket)) if ticket.epoch == attempt_epoch => {
            addition_setup_is_current(&owner, ticket)
        }
        Some(AdditionSetup::Taken {
            epoch,
            network,
            activation,
        }) if *epoch == attempt_epoch => addition_setup_is_current(
            &owner,
            &SetupTicket {
                epoch: *epoch,
                network: *network,
                activation: *activation,
            },
        ),
        _ => false,
    }
}

pub(crate) fn setup_is_current(ticket: &SetupTicket) -> bool {
    healthy_lock().is_ok_and(|owner| {
        owner.wallet.is_none()
            && !owner.session_control.admission_blocked()
            && !owner.wallet_transition
            && owner.wallet_epoch == ticket.epoch
            && crate::selected_network() == ticket.network
            && network::activation_epoch() == ticket.activation
    })
}
pub(crate) fn commit_setup_switch(ticket: SetupTicket) -> Result<SwitchTicket, VaultNativeStatus> {
    start_switch(None, false, Some(ticket))
}
