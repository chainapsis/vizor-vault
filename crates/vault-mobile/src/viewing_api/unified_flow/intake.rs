use super::*;

pub(crate) fn fragment_too_large(ticket: u64) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    let mut result = VaultLifecycleResult::new(0, 0);
    let Ok(mut owner) = healthy_lock() else {
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(
            LIFECYCLE_EFFECT_UNIFIED_COVER
                | LIFECYCLE_EFFECT_UNIFIED_RETIRE
                | SCAN_SIGNAL_UNIFIED_CHANGED,
        );
        return result;
    };
    let ok = owner
        .scans
        .unified_flows
        .exact_ref(ticket)
        .is_some_and(|flow| flow.phase == UNIFIED_PHASE_SCANNING && flow.open());
    if !ok {
        result.status = VaultNativeStatus::InvalidHandle;
        result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    }
    let reply = crate::viewing_api::camera::frame_reply(
        &owner,
        ticket,
        crate::viewing_api::camera::VAULT_CAMERA_PURPOSE_UNIFIED,
        None,
        true,
    );
    if reply != crate::viewing_api::camera::VAULT_CAMERA_FRAME_PROGRESS
        && reply != crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    {
        result.reply = reply;
        return result;
    }
    result.merge_scan(close_flow(
        &mut owner,
        VaultNativeStatus::ResourceLimit,
        CloseReason::Refused,
        FLOW_CODE_NONE,
    ));
    result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL;
    result
}

pub(crate) fn fragment_for_epoch(
    ticket: u64,
    bytes: &[u8],
    epoch: Option<u64>,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    if bytes.len() > MAX_FRAGMENT_BYTES {
        return fragment_too_large(ticket);
    }
    let mut result = VaultLifecycleResult::new(0, 0);
    if bytes.is_empty() {
        let Ok(owner) = healthy_lock() else {
            result.status = VaultNativeStatus::Internal;
            return result;
        };
        result.status = if owner.scans.unified_flows.exact_ref(ticket).is_some() {
            VaultNativeStatus::Ok
        } else {
            VaultNativeStatus::InvalidHandle
        };
        result.reply = if result.status == VaultNativeStatus::Ok {
            crate::viewing_api::camera::frame_reply(
                &owner,
                ticket,
                crate::viewing_api::camera::VAULT_CAMERA_PURPOSE_UNIFIED,
                epoch,
                false,
            )
        } else {
            crate::viewing_api::camera::VAULT_CAMERA_FRAME_IGNORED
        };
        return result;
    }
    let Ok(mut owner) = healthy_lock() else {
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(
            LIFECYCLE_EFFECT_UNIFIED_COVER
                | LIFECYCLE_EFFECT_UNIFIED_RETIRE
                | SCAN_SIGNAL_UNIFIED_CHANGED,
        );
        return result;
    };
    let Some((phase, address_only)) = owner
        .scans
        .unified_flows
        .exact_ref(ticket)
        .map(|flow| (flow.phase, flow.address_only))
    else {
        result.status = VaultNativeStatus::InvalidHandle;
        result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    };
    if phase != UNIFIED_PHASE_SCANNING || phase >= UNIFIED_PHASE_CLOSING {
        result.status = VaultNativeStatus::InvalidHandle;
        result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    }
    if let Some(refusal) = interruption(&owner, ticket, VAULT_FACT_FOREGROUND) {
        result.merge_scan(close_flow(
            &mut owner,
            refusal,
            CloseReason::Protect,
            FLOW_CODE_NONE,
        ));
        result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_IGNORED;
        return result;
    }
    let reply = crate::viewing_api::camera::frame_reply(
        &owner,
        ticket,
        crate::viewing_api::camera::VAULT_CAMERA_PURPOSE_UNIFIED,
        epoch,
        true,
    );
    if reply != crate::viewing_api::camera::VAULT_CAMERA_FRAME_PROGRESS
        && reply != crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL
    {
        result.reply = reply;
        return result;
    }
    result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_PROGRESS;
    let ascii = bytes.iter().all(u8::is_ascii);
    let bounded = bytes.len() <= MAX_FRAGMENT_BYTES;
    let message_type = crate::native_ur_message_type(bytes);
    if message_type == crate::UR_RETIRED_PROTOCOL {
        result.merge_scan(close_flow(
            &mut owner,
            VaultNativeStatus::RetiredRequest,
            CloseReason::Refused,
            FLOW_CODE_NONE,
        ));
        result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    if message_type == crate::UR_UNSUPPORTED_PROTOCOL {
        result.merge_scan(close_flow(
            &mut owner,
            VaultNativeStatus::UnsupportedVersion,
            CloseReason::Refused,
            FLOW_CODE_NONE,
        ));
        result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    let round_request = vault_protocol::UrMessageType::RoundRequest as u32;
    let is_request = ascii
        && bounded
        && message_type == round_request
        && !bytes.iter().any(u8::is_ascii_uppercase);
    if ascii && bounded && message_type == round_request && address_only {
        result.merge_scan(close_flow(
            &mut owner,
            VaultNativeStatus::Ok,
            CloseReason::Refused,
            FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED,
        ));
        result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    if ascii
        && bounded
        && message_type != round_request
        && message_type != vault_protocol::UrMessageType::Unknown as u32
    {
        result.merge_scan(close_flow(
            &mut owner,
            VaultNativeStatus::UnsupportedRequest,
            CloseReason::Refused,
            FLOW_CODE_NONE,
        ));
        result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    if ascii
        && bounded
        && message_type == vault_protocol::UrMessageType::Unknown as u32
        && bytes.starts_with(b"ur:")
    {
        result.merge_scan(close_flow(
            &mut owner,
            VaultNativeStatus::UnsupportedRequest,
            CloseReason::Refused,
            FLOW_CODE_NONE,
        ));
        result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    if is_request {
        if let Some(flow) = owner.scans.unified_flows.exact(ticket) {
            flow.candidate = Some(Zeroizing::new(bytes.to_vec()));
            flow.kind = UNIFIED_KIND_REQUEST;
            flow.phase = UNIFIED_PHASE_STOPPING;
            flow.guidance = FLOW_CODE_NONE;
            flow.detected_network = 0;
        }
        if let Some(epoch) = crate::viewing_api::camera::epoch(&owner, ticket) {
            let _ = crate::viewing_api::camera::fence(&mut owner, ticket, epoch);
        }
        result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL;
        return result;
    }
    // Address classification for every other ASCII input.
    if ascii {
        let classified = address_api::classify_bytes(bytes);
        if classified.status != VaultNativeStatus::Ok {
            result.merge_scan(close_flow(
                &mut owner,
                classified.status,
                CloseReason::Refused,
                FLOW_CODE_NONE,
            ));
            return result;
        }
        match classified.category {
            1 => {
                if let Some(flow) = owner.scans.unified_flows.exact(ticket) {
                    flow.candidate = Some(Zeroizing::new(bytes.to_vec()));
                    flow.kind = UNIFIED_KIND_ADDRESS;
                    flow.phase = UNIFIED_PHASE_STOPPING;
                    flow.guidance = FLOW_CODE_NONE;
                    flow.detected_network = 0;
                }
                if let Some(epoch) = crate::viewing_api::camera::epoch(&owner, ticket) {
                    crate::viewing_api::camera::close_owned(
                        &mut owner,
                        ticket,
                        epoch,
                        VaultNativeStatus::Ok,
                    );
                }
                result.reply = crate::viewing_api::camera::VAULT_CAMERA_FRAME_TERMINAL;
                return result;
            }
            2 => {
                let selected = selected_network() as u32;
                let detected = classified.detected_network;
                let (code, network) = match detected {
                    3 => (FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK, 3),
                    1 | 2 => {
                        if detected == selected {
                            (FLOW_CODE_ADDRESS_TOO_LONG, detected)
                        } else {
                            (FLOW_CODE_ADDRESS_TOO_LONG_WRONG_NETWORK, detected)
                        }
                    }
                    _ => {
                        result.merge_scan(close_flow(
                            &mut owner,
                            VaultNativeStatus::Internal,
                            CloseReason::Protect,
                            FLOW_CODE_NONE,
                        ));
                        return result;
                    }
                };
                result.merge_scan(set_guidance(&mut owner, ticket, code, network));
            }
            3 => {
                result.merge_scan(set_guidance(
                    &mut owner,
                    ticket,
                    FLOW_CODE_ADDRESS_MALFORMED,
                    0,
                ));
            }
            4 => {
                let payment_link = bytes.len() > 6
                    && bytes.starts_with(b"zcash:")
                    && bytes.iter().all(|byte| (0x21..=0x7e).contains(byte));
                let code = if payment_link {
                    FLOW_CODE_PAYMENT_LINK
                } else {
                    FLOW_CODE_UNSUPPORTED_QR
                };
                result.merge_scan(set_guidance(&mut owner, ticket, code, 0));
            }
            _ => {
                result.merge_scan(close_flow(
                    &mut owner,
                    VaultNativeStatus::Internal,
                    CloseReason::Protect,
                    FLOW_CODE_NONE,
                ));
            }
        }
        return result;
    }
    // Non-ASCII text never selects; printable-invalid input may guide.
    if bounded && bytes.iter().any(|byte| !(0x21..=0x7e).contains(byte)) {
        result.merge_scan(set_guidance(
            &mut owner,
            ticket,
            FLOW_CODE_UNSUPPORTED_QR,
            0,
        ));
    }
    result
}

pub(super) fn set_guidance(
    owner: &mut ViewingOwner,
    ticket: u64,
    code: u32,
    detected_network: u32,
) -> u32 {
    let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
        return 0;
    };
    if flow.phase != UNIFIED_PHASE_SCANNING {
        return 0;
    }
    if flow.guidance == code && flow.detected_network == detected_network {
        return 0;
    }
    flow.guidance = code;
    flow.detected_network = detected_network;
    SCAN_SIGNAL_UNIFIED_CHANGED
}

/// Extracts the accepted request candidate for round adoption and enters the
/// transfer phase. The candidate bytes stay zeroizing and native keeps none.
pub(crate) fn begin_round_adopt(ticket: u64) -> Result<Zeroizing<Vec<u8>>, VaultNativeStatus> {
    let mut owner = healthy_lock()?;
    if owner.lifecycle.session_control.cleanup_faulted() {
        return Err(VaultNativeStatus::Internal);
    }
    if !owner.lifecycle.private_work.live(ticket) {
        return Err(VaultNativeStatus::Pending);
    }
    let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
        return Err(VaultNativeStatus::InvalidHandle);
    };
    if flow.phase != UNIFIED_PHASE_CANDIDATE
        || flow.kind != UNIFIED_KIND_REQUEST
        || flow.refusal != 0
    {
        return Err(VaultNativeStatus::InvalidHandle);
    }
    let candidate = flow
        .candidate
        .take()
        .ok_or(VaultNativeStatus::InvalidHandle)?;
    flow.phase = UNIFIED_PHASE_TRANSFERRING;
    flow.adopt_failure = None;
    Ok(candidate)
}

pub(crate) fn round_adopt_failed(ticket: u64, status: VaultNativeStatus) {
    if let Ok(mut owner) = healthy_lock()
        && let Some(flow) = owner.scans.unified_flows.exact(ticket)
    {
        flow.adopt_failure = Some(status);
    }
}

pub(crate) fn round_adopt_succeeded(ticket: u64, ready: bool, unique: u32, expected: u32) {
    if let Ok(mut owner) = healthy_lock()
        && let Some(flow) = owner.scans.unified_flows.exact(ticket)
        && flow.phase == UNIFIED_PHASE_TRANSFERRING
    {
        flow.selected_transfer = true;
        flow.kind = UNIFIED_KIND_REQUEST;
        flow.selected_ready = ready;
        flow.selected_initial_unique = unique;
        flow.selected_initial_expected = expected;
        flow.mailbox = Some(Mailbox::new(unique, expected));
        flow.adopt_failure = None;
    }
}

/// Records the physical capture close for an owning unified flow. A ready
/// selected request mailbox becomes ready exactly once from this fact whether
/// the close arrives before or after `UNIFIED_SELECTED`.
pub(in crate::viewing_api) fn capture_closed_locked(owner: &mut ViewingOwner, ticket: u64) -> u32 {
    let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
        return 0;
    };
    flow.capture_closed = true;
    if flow.phase == UNIFIED_PHASE_HANDOFF
        && flow.kind == UNIFIED_KIND_REQUEST
        && flow.selected_ready
    {
        let unique = flow.selected_initial_unique;
        let expected = flow.selected_initial_expected;
        if let Some(mailbox) = flow.mailbox.as_mut()
            && mailbox.phase == FLOW_FLAG_MAILBOX_SCANNING
        {
            let before = mailbox.revision;
            if mailbox.ready(unique, expected) && mailbox.revision != before {
                return SCAN_SIGNAL_UNIFIED_CHANGED;
            }
        }
    }
    0
}

/// Transfers the neutral owner into the address flow on this same ticket.
/// Native keeps no copy of the address bytes.
pub(crate) fn adopt_address(ticket: u64) -> Result<(), VaultNativeStatus> {
    let _network_entry = crate::network_api::entry();
    let mut owner = healthy_lock()?;
    let result = (|| -> Result<(), VaultNativeStatus> {
        if owner.lifecycle.session_control.cleanup_faulted() {
            return Err(VaultNativeStatus::Internal);
        }
        if !owner.lifecycle.private_work.live(ticket) {
            return Err(VaultNativeStatus::Pending);
        }
        let candidate = {
            let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
                return Err(VaultNativeStatus::InvalidHandle);
            };
            if flow.phase != UNIFIED_PHASE_CANDIDATE || flow.kind != UNIFIED_KIND_ADDRESS {
                return Err(VaultNativeStatus::InvalidHandle);
            }
            flow.candidate
                .take()
                .ok_or(VaultNativeStatus::InvalidHandle)?
        };
        if candidate.len() > MAX_SCANNED_ADDRESS_BYTES {
            return Err(VaultNativeStatus::ResourceLimit);
        }
        address_api::candidate(&candidate)?;
        if !address_flow::admits(&owner, ticket, VAULT_WORK_UNIFIED_SCAN) {
            return Err(VaultNativeStatus::Pending);
        }
        let handle = unified_scan_api::adopt_address_ticket_locked(&mut owner, ticket, candidate)?;
        address_flow::install(&mut owner, ticket, handle, address_flow::FLOW_CANDIDATE);
        if let Some(flow) = owner.scans.unified_flows.exact(ticket) {
            flow.phase = UNIFIED_PHASE_TRANSFERRING;
            flow.selected_transfer = true;
            flow.kind = UNIFIED_KIND_ADDRESS;
            flow.adopt_failure = None;
        }
        Ok(())
    })();
    if let Err(status) = result
        && let Some(flow) = owner.scans.unified_flows.exact(ticket)
    {
        flow.adopt_failure = Some(status);
    }
    result
}
