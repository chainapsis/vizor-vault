use super::*;

/// Reads the unified snapshot, even while an address flow shares the ticket.
#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_flow_snapshot(ticket: u64) -> VaultFlowSnapshot {
    crate::ffi_guard(
        || {
            let Ok(owner) = healthy_lock() else {
                return closed_snapshot();
            };
            owner.scans.unified_flows.exact_ref(ticket).map_or(
                VaultFlowSnapshot {
                    status: 0,
                    kind: 0,
                    phase: UNIFIED_PHASE_NONE,
                    revision: 0,
                    unique_fragments: 0,
                    expected_fragments: 0,
                    guidance: 0,
                    detected_network: 0,
                    refusal: 0,
                    flags: 0,
                },
                UnifiedFlow::snapshot,
            )
        },
        closed_snapshot,
    )
}

pub(super) fn closed_snapshot() -> VaultFlowSnapshot {
    VaultFlowSnapshot {
        status: VaultNativeStatus::Internal as u32,
        kind: 0,
        phase: UNIFIED_PHASE_CLOSED,
        revision: 0,
        unique_fragments: 0,
        expected_fragments: 0,
        guidance: 0,
        detected_network: 0,
        refusal: VaultNativeStatus::Internal as u32,
        flags: 0,
    }
}

/// Packed phase/kind/flags snapshot for one native relay call.
#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_flow_state(ticket: u64) -> u32 {
    crate::ffi_guard(
        || {
            let state = vault_unified_flow_snapshot(ticket);
            (state.phase & 0xff) | ((state.kind & 0xff) << 8) | ((state.flags & 0xffff) << 16)
        },
        || UNIFIED_PHASE_CLOSED,
    )
}

/// Packed unique/expected mailbox counts for one native adoption reply.
#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_flow_progress(ticket: u64) -> u64 {
    crate::ffi_guard(
        || {
            let state = vault_unified_flow_snapshot(ticket);
            (u64::from(state.unique_fragments) << 32) | u64::from(state.expected_fragments)
        },
        || 0,
    )
}

fn flow_storage_faulted(cleanup_faulted: bool, flow: &UnifiedFlow) -> bool {
    cleanup_faulted
        || flow.failure_code == FLOW_CODE_STORAGE
        || flow.refusal == VaultNativeStatus::Internal as u32
        || flow.mailbox.as_ref().is_some_and(|mailbox| {
            mailbox.contract_fault
                || mailbox.failure_code == FLOW_CODE_STORAGE
                || mailbox.native_status == VaultNativeStatus::Internal as u32
        })
}

/// Consumes the exact selected mailbox revision. Returns one of `FLOW_CONSUME_*`.
#[unsafe(no_mangle)]
pub extern "C" fn vault_flow_consume(ticket: u64, requested: u32) -> u32 {
    crate::ffi_guard(
        || {
            let _network_entry = crate::network_api::entry();
            let Ok(mut owner) = healthy_lock() else {
                return FLOW_CONSUME_ABSENT;
            };
            let cleanup_faulted = owner.lifecycle.session_control.cleanup_faulted();
            let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
                return FLOW_CONSUME_ABSENT;
            };
            let storage_fault = flow_storage_faulted(cleanup_faulted, flow);
            let closing = !flow.open();
            let Some(mailbox) = flow.mailbox.as_mut() else {
                return FLOW_CONSUME_ABSENT;
            };
            if requested == 0 || requested > mailbox.revision {
                return FLOW_CONSUME_ABSENT;
            }
            if requested < mailbox.revision {
                return FLOW_CONSUME_CHANGED;
            }
            if storage_fault {
                return FLOW_CONSUME_ABSENT;
            }
            if mailbox.retired {
                return FLOW_CONSUME_CHANGED;
            }
            if closing {
                return FLOW_CONSUME_ABSENT;
            }
            if mailbox.phase == FLOW_FLAG_MAILBOX_SCANNING {
                return FLOW_CONSUME_BUSY;
            }
            mailbox.consumed = true;
            FLOW_CONSUME_CONSUMED
        },
        || FLOW_CONSUME_ABSENT,
    )
}

/// Value-carrying reports for the selected mailbox and native-side flow
/// failures. Returned effects follow the ordinary lifecycle rules.
#[unsafe(no_mangle)]
pub extern "C" fn vault_unified_report(
    ticket: u64,
    report: u32,
    value: u32,
    extra: u32,
) -> VaultLifecycleResult {
    crate::ffi_guard(
        || {
            let mut result = unified_report(ticket, report, value, extra);
            crate::viewing_api::camera::follow_clocked(&mut result);
            result
        },
        || VaultLifecycleResult::fail_closed(crate::VaultNativeStatus::Internal),
    )
}

pub(super) fn unified_report(
    ticket: u64,
    report: u32,
    value: u32,
    extra: u32,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    let mut result = VaultLifecycleResult::new(0, 0);
    let Ok(mut owner) = healthy_lock() else {
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
        return result;
    };
    report_locked(&mut owner, ticket, report, value, extra, &mut result);
    result
}

pub(super) fn report_locked(
    owner: &mut ViewingOwner,
    ticket: u64,
    report: u32,
    value: u32,
    extra: u32,
    result: &mut VaultLifecycleResult,
) {
    let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
        result.status = VaultNativeStatus::InvalidHandle;
        return;
    };
    match report {
        FLOW_REPORT_PROGRESS => {
            let Some(mailbox) = flow.mailbox.as_mut() else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            let before = mailbox.revision;
            if mailbox.progress(value, extra) && mailbox.revision != before {
                result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
            }
            if mailbox.contract_fault {
                result.status = VaultNativeStatus::Internal;
            }
        }
        FLOW_REPORT_READY => {
            let Some(mailbox) = flow.mailbox.as_mut() else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            let before = mailbox.revision;
            if mailbox.ready(value, extra) && mailbox.revision != before {
                result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
            }
            if mailbox.contract_fault {
                result.status = VaultNativeStatus::Internal;
            }
        }
        FLOW_REPORT_FAILURE | FLOW_REPORT_REVOKED => {
            let Some(mailbox) = flow.mailbox.as_mut() else {
                result.status = VaultNativeStatus::InvalidHandle;
                return;
            };
            if extra != 0 && !unified_refusal_status(extra) {
                mailbox.contract_fault = true;
                result.status = VaultNativeStatus::Internal;
                return;
            }
            let phase = if report == FLOW_REPORT_FAILURE {
                FLOW_FLAG_MAILBOX_ERROR
            } else {
                FLOW_FLAG_MAILBOX_REVOKED
            };
            let before = (mailbox.revision, mailbox.phase);
            if mailbox.failure(phase, value, extra) && (mailbox.revision, mailbox.phase) != before {
                result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
            }
            if mailbox.contract_fault {
                result.status = VaultNativeStatus::Internal;
            }
        }
        FLOW_REPORT_FLOW_FAILURE => {
            if owner.lifecycle.session_control.cleanup_faulted()
                || value == FLOW_CODE_STORAGE
                || extra == VaultNativeStatus::Internal as u32
                || !(FLOW_CODE_UNSUPPORTED_QR..=FLOW_CODE_CONTEXT_CHANGED).contains(&value)
                || (extra != 0 && !unified_refusal_status(extra))
            {
                result.merge_scan(fault_close(owner, ticket));
            } else if flow.open() {
                result.merge_scan(close_flow_with_code(owner, ticket, value, extra));
            }
        }
        _ => result.status = VaultNativeStatus::InvalidInput,
    }
}

pub(super) fn selected_absent_json(id: &str, handle: &str, status: &str) -> serde_json::Value {
    serde_json::json!({
        "version": 1,
        "id": id,
        "handle": handle,
        "status": status,
    })
}

/// Complete selected-scan read reply serialized as JSON for the channel.
/// The caller already matched the selected channel id and handle.
///
/// # Safety
/// `id` and `handle` must remain readable for their lengths during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_flow_selected_read(
    ticket: u64,
    id: *const u8,
    id_len: usize,
    handle: *const u8,
    handle_len: usize,
) -> crate::VaultMobileBuffer {
    crate::ffi_guard(
        || {
            let _network_entry = crate::network_api::entry();
            let Some(id) = (unsafe { bounded_utf8(id, id_len, 128) }) else {
                return crate::into_buffer(Vec::new());
            };
            let Some(handle) = (unsafe { bounded_utf8(handle, handle_len, 128) }) else {
                return crate::into_buffer(Vec::new());
            };
            let reply = (|| -> serde_json::Value {
                let Ok(owner) = healthy_lock() else {
                    return selected_absent_json(id, handle, "absent");
                };
                let Some(flow) = owner.scans.unified_flows.exact_ref(ticket) else {
                    return selected_absent_json(id, handle, "absent");
                };
                let storage_fault =
                    flow_storage_faulted(owner.lifecycle.session_control.cleanup_faulted(), flow);
                let closing = !flow.open();
                let state = flow.snapshot();
                if state.status != 0 {
                    return selected_absent_json(id, handle, "absent");
                }
                if state.flags & FLOW_FLAG_MAILBOX_RETIRED != 0 {
                    return selected_absent_json(id, handle, "retired");
                }
                if state.phase == UNIFIED_PHASE_NONE || state.revision == 0 {
                    return selected_absent_json(id, handle, "absent");
                }
                let (phase, consumed) = if storage_fault {
                    ("error", false)
                } else if state.flags & FLOW_FLAG_MAILBOX_REVOKED != 0 {
                    ("revoked", !closing && state.flags & FLOW_FLAG_CONSUMED != 0)
                } else if state.flags & FLOW_FLAG_MAILBOX_ERROR != 0 {
                    ("error", !closing && state.flags & FLOW_FLAG_CONSUMED != 0)
                } else if closing {
                    if state.refusal != 0 || state.guidance != FLOW_CODE_NONE {
                        ("error", false)
                    } else {
                        ("revoked", false)
                    }
                } else if state.flags & FLOW_FLAG_MAILBOX_READY != 0 {
                    ("scanReady", state.flags & FLOW_FLAG_CONSUMED != 0)
                } else {
                    ("scanning", state.flags & FLOW_FLAG_CONSUMED != 0)
                };
                let mut reply = serde_json::Map::new();
                reply.insert("version".into(), serde_json::json!(1));
                reply.insert("id".into(), serde_json::json!(id));
                reply.insert("handle".into(), serde_json::json!(handle));
                reply.insert("status".into(), serde_json::json!("snapshot"));
                reply.insert("revision".into(), serde_json::json!(state.revision));
                reply.insert("phase".into(), serde_json::json!(phase));
                reply.insert("consumed".into(), serde_json::json!(consumed));
                if phase == "error" || phase == "revoked" {
                    if storage_fault {
                        reply.insert("code".into(), serde_json::json!("storage"));
                    } else if phase == "error"
                        && state.refusal != 0
                        && unified_refusal_status(state.refusal)
                    {
                        reply.insert("nativeStatus".into(), serde_json::json!(state.refusal));
                    } else if phase == "error" && state.refusal != 0 {
                        reply.insert(
                            "code".into(),
                            serde_json::json!(unified_failure_name(state.refusal)),
                        );
                    } else if phase == "revoked" && state.guidance == FLOW_CODE_NONE {
                        reply.insert("code".into(), serde_json::json!("cancelled"));
                    } else {
                        reply.insert(
                            "code".into(),
                            serde_json::json!(flow_code_name_text(state.guidance)),
                        );
                    }
                } else {
                    reply.insert(
                        "progress".into(),
                        serde_json::json!({
                            "uniqueFragments": state.unique_fragments,
                            "expectedFragments": state.expected_fragments,
                        }),
                    );
                }
                serde_json::Value::Object(reply)
            })();
            crate::into_buffer(serde_json::to_vec(&reply).unwrap_or_default())
        },
        || crate::into_buffer(Vec::new()),
    )
}

pub(super) fn event_u32(value: Option<&serde_json::Value>) -> Option<u32> {
    match value? {
        serde_json::Value::Number(number) => {
            number.as_u64().and_then(|value| u32::try_from(value).ok())
        }
        _ => None,
    }
}

pub(super) fn mailbox_error_report(
    result: &serde_json::Map<String, serde_json::Value>,
) -> (u32, u32) {
    if result.len() == 1 && result.contains_key("nativeStatus") {
        if let Some(status) = event_u32(result.get("nativeStatus"))
            && unified_refusal_status(status)
        {
            return (FLOW_CODE_NATIVE, status);
        }
        return (FLOW_CODE_NATIVE, 0);
    }
    let code = result
        .get("code")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("native");
    if let Some(flow) = flow_code_for_name(code) {
        return (flow, 0);
    }
    (FLOW_CODE_NATIVE, unified_refusal_status_for_name(code))
}

/// Applies one selected-owner event map serialized as JSON to the Rust mailbox.
/// The caller already matched the event id to the selected channel identity.
///
/// `progress` packs `unique << 32 | expected`, or `u64::MAX` when native has
/// no final ready count to relay.
///
/// The returned `flags` sets `LIFECYCLE_FLAG_SELECTED_MAILBOX` only for a
/// `scanProgress` or `scanReady` event while this exact request's selected
/// mailbox is live and not retired. Native may omit the direct
/// `sharedSpendEvent` only when that bit is set; other phases, including
/// `error`, `revoked` and `cleanupDelayed`, leave it clear.
///
/// # Safety
/// `bytes` and `handle` must remain readable for their lengths during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_flow_selected_event(
    ticket: u64,
    bytes: *const u8,
    len: usize,
    handle: *const u8,
    handle_len: usize,
    progress: u64,
) -> VaultLifecycleResult {
    crate::ffi_guard(
        || {
            // SAFETY: This entry forwards the caller's pointer and length contract.
            let mut result =
                unsafe { flow_selected_event(ticket, bytes, len, handle, handle_len, progress) };
            crate::viewing_api::camera::follow_clocked(&mut result);
            result
        },
        || VaultLifecycleResult::fail_closed(crate::VaultNativeStatus::Internal),
    )
}

/// # Safety
/// `bytes` and `handle` must remain readable for their lengths during this call.
pub(super) unsafe fn flow_selected_event(
    ticket: u64,
    bytes: *const u8,
    len: usize,
    handle: *const u8,
    handle_len: usize,
    progress: u64,
) -> VaultLifecycleResult {
    let _network_entry = crate::network_api::entry();
    let mut result = VaultLifecycleResult::new(0, 0);
    let Some(raw) = (unsafe { bounded_utf8(bytes, len, 16 * 1024) }) else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    let Some(selected_handle) = (unsafe { bounded_utf8(handle, handle_len, 128) }) else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    let Ok(mut event) = serde_json::from_str::<serde_json::Value>(raw) else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    let Some(object) = event.as_object() else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    if event_u32(object.get("version")) != Some(1)
        || object.get("kind").and_then(serde_json::Value::as_str) != Some("sharedSpend")
        || object
            .get("id")
            .and_then(serde_json::Value::as_str)
            .is_none()
        || object
            .get("phase")
            .and_then(serde_json::Value::as_str)
            .is_none()
    {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    }
    let phase = object
        .get("phase")
        .and_then(serde_json::Value::as_str)
        .unwrap_or_default()
        .to_owned();
    if phase == "scanReady" && progress != u64::MAX {
        let Some(result_value) = event
            .as_object_mut()
            .and_then(|value| value.get_mut("result"))
            .and_then(serde_json::Value::as_object_mut)
        else {
            result.status = VaultNativeStatus::InvalidInput;
            return result;
        };
        result_value.insert("uniqueFragments".into(), serde_json::json!(progress >> 32));
        result_value.insert(
            "expectedFragments".into(),
            serde_json::json!(progress as u32),
        );
    }
    let Some(object) = event.as_object() else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    let Some(result_object) = object.get("result").and_then(serde_json::Value::as_object) else {
        result.status = VaultNativeStatus::InvalidInput;
        return result;
    };
    let (report, value, extra) = match phase.as_str() {
        "scanProgress" => {
            if result_object.len() != 2 {
                (FLOW_REPORT_FAILURE, FLOW_CODE_NATIVE, 0)
            } else {
                match (
                    event_u32(result_object.get("uniqueFragments")),
                    event_u32(result_object.get("expectedFragments")),
                ) {
                    (Some(unique), Some(expected)) => (FLOW_REPORT_PROGRESS, unique, expected),
                    _ => (FLOW_REPORT_FAILURE, FLOW_CODE_NATIVE, 0),
                }
            }
        }
        "scanReady" => {
            if result_object
                .get("handle")
                .and_then(serde_json::Value::as_str)
                != Some(selected_handle)
            {
                return result;
            }
            let Ok(owner) = healthy_lock() else {
                result.status = VaultNativeStatus::Internal;
                return result;
            };
            let Some(flow) = owner.scans.unified_flows.exact_ref(ticket) else {
                result.status = VaultNativeStatus::InvalidHandle;
                return result;
            };
            let state = flow.snapshot();
            let unique =
                event_u32(result_object.get("uniqueFragments")).unwrap_or(state.unique_fragments);
            let expected = event_u32(result_object.get("expectedFragments"))
                .unwrap_or(state.expected_fragments);
            (FLOW_REPORT_READY, unique, expected)
        }
        "error" => {
            let (code, status) = mailbox_error_report(result_object);
            (FLOW_REPORT_FAILURE, code, status)
        }
        "revoked" => (FLOW_REPORT_REVOKED, FLOW_CODE_CANCELLED, 0),
        _ => return result,
    };
    let Ok(mut owner) = healthy_lock() else {
        result.status = VaultNativeStatus::Internal;
        result.merge_scan(SCAN_SIGNAL_UNIFIED_CHANGED);
        return result;
    };
    if owner.scans.unified_flows.exact_ref(ticket).is_none() {
        result.status = VaultNativeStatus::InvalidHandle;
        return result;
    }
    report_locked(&mut owner, ticket, report, value, extra, &mut result);
    if matches!(phase.as_str(), "scanProgress" | "scanReady")
        && owner
            .scans
            .unified_flows
            .exact_ref(ticket)
            .and_then(|flow| flow.mailbox.as_ref())
            .is_some_and(Mailbox::live)
    {
        result.flags |= LIFECYCLE_FLAG_SELECTED_MAILBOX;
    }
    result
}

pub(super) fn close_flow_with_code(
    owner: &mut ViewingOwner,
    ticket: u64,
    code: u32,
    native_status: u32,
) -> u32 {
    let is_refusal = (native_status != 0 && unified_refusal_status(native_status))
        || code == FLOW_CODE_SCAN_PURPOSE_REQUEST_NOT_ALLOWED;
    let reason = if is_refusal && owner.lifecycle.private_work.live(ticket) {
        CloseReason::Refused
    } else {
        CloseReason::Protect
    };
    let effects = close_flow(owner, VaultNativeStatus::Ok, reason, code);
    if let Some(flow) = owner.scans.unified_flows.exact(ticket) {
        flow.failure_code = code;
        flow.failure_native = native_status;
        if native_status != 0 {
            flow.refusal = native_status;
        }
    }
    effects
}

pub(super) fn unified_failure_name(status: u32) -> &'static str {
    match status {
        1 => "invalid_input",
        2 | 6 => "cancelled",
        3 => "binding_mismatch",
        4 => "busy",
        5 => "expired",
        7 | 14 | 15 => "unavailable",
        8 => "signing_failed",
        9 => "storage",
        11 => "network_mismatch",
        13 => "resource_limit",
        19 => "unsupported_address",
        20 => "consensus_branch_expiry",
        21 => "one_time_address_verification_disabled",
        22 => "unsupported_request",
        23 => "unsupported_version",
        26 => "round_continuation_unavailable",
        27 => "external_sapling_recipient",
        28 => "orchard_inflow",
        29 => "sapling_new_funds",
        30 => "mixed_purpose",
        31 => "expiry_out_of_range",
        35 => "unreviewable_memo",
        36 => "mainnet_blocked_pending_audit",
        37 => "hybrid_not_supported",
        38 => "fee_exceeds_minimum",
        _ => "native",
    }
}

pub(super) fn ios_failure_result(refusal: u32) -> serde_json::Value {
    if unified_refusal_status(refusal) {
        return serde_json::json!({"nativeStatus": refusal});
    }
    let code = match refusal {
        2 | 6 => "cancelled",
        4 => "busy",
        5 => "expired",
        7 | 14 | 15 => "unavailable",
        9 => "storage",
        _ => "native",
    };
    serde_json::json!({"code": code})
}

/// One flow change notification serialized as JSON: the event map to publish
/// and/or the new selected-mailbox hint revision. A repeated read returns none.
#[unsafe(no_mangle)]
pub extern "C" fn vault_flow_notice(ticket: u64) -> crate::VaultMobileBuffer {
    crate::ffi_guard(
        || notice_buffer(ticket, false),
        || crate::into_buffer(Vec::new()),
    )
}

/// iOS-formatted notification; refusals keep the native status form.
#[unsafe(no_mangle)]
pub extern "C" fn vault_flow_notice_ios(ticket: u64) -> crate::VaultMobileBuffer {
    crate::ffi_guard(
        || notice_buffer(ticket, true),
        || crate::into_buffer(Vec::new()),
    )
}

pub(super) fn notice_buffer(ticket: u64, ios: bool) -> crate::VaultMobileBuffer {
    let _network_entry = crate::network_api::entry();
    let Ok(mut owner) = healthy_lock() else {
        return crate::into_buffer(Vec::new());
    };
    let Some(flow) = owner.scans.unified_flows.exact(ticket) else {
        return crate::into_buffer(Vec::new());
    };
    let snapshot = flow.snapshot();
    let mut notice = serde_json::Map::new();
    if snapshot.phase == UNIFIED_PHASE_SCANNING
        && (FLOW_CODE_UNSUPPORTED_QR..=FLOW_CODE_ADDRESS_TOO_LONG_UNAVAILABLE_NETWORK)
            .contains(&snapshot.guidance)
        && flow.notice_guidance != Some((snapshot.guidance, snapshot.detected_network))
    {
        flow.notice_guidance = Some((snapshot.guidance, snapshot.detected_network));
        notice.insert(
            "event".into(),
            serde_json::json!({
                "phase": "unsupported",
                "result": {
                    "code": flow_code_name_text(snapshot.guidance),
                    "detectedNetwork": if snapshot.detected_network == 0 {
                        serde_json::Value::Null
                    } else {
                        serde_json::json!(match snapshot.detected_network {
                            1 => "mainnet",
                            2 => "testnet",
                            3 => "regtest",
                            _ => "",
                        })
                    },
                },
            }),
        );
    } else if snapshot.phase == UNIFIED_PHASE_CANDIDATE && !flow.notice_candidate {
        flow.notice_candidate = true;
        notice.insert(
            "event".into(),
            serde_json::json!({"phase": "candidate", "result": {}}),
        );
    } else if (snapshot.phase == UNIFIED_PHASE_CLOSING || snapshot.phase == UNIFIED_PHASE_DRAINED)
        && (snapshot.refusal != 0 || snapshot.guidance != FLOW_CODE_NONE)
        && !(snapshot.refusal == 0 && snapshot.guidance == FLOW_CODE_CANCELLED)
        && !flow.notice_error
    {
        flow.notice_error = true;
        let result = if ios {
            if snapshot.refusal != 0 {
                ios_failure_result(snapshot.refusal)
            } else {
                serde_json::json!({"code": flow_code_name_text(snapshot.guidance)})
            }
        } else if snapshot.refusal != 0 && snapshot.refusal != 24 {
            serde_json::json!({"code": unified_failure_name(snapshot.refusal)})
        } else {
            serde_json::json!({"code": flow_code_name_text(snapshot.guidance)})
        };
        notice.insert(
            "event".into(),
            serde_json::json!({"phase": "error", "result": result}),
        );
    }
    let hinted = flow.mailbox.as_ref().and_then(|mailbox| {
        (mailbox.flags() & FLOW_FLAG_MAILBOX_RETIRED == 0
            && snapshot.phase != UNIFIED_PHASE_NONE
            && mailbox.revision > flow.hinted_revision)
            .then_some(mailbox.revision)
    });
    if let Some(revision) = hinted {
        flow.hinted_revision = revision;
        notice.insert("hint".into(), serde_json::json!(revision));
    }
    crate::into_buffer(serde_json::to_vec(&serde_json::Value::Object(notice)).unwrap_or_default())
}

#[cfg(test)]
pub(crate) const TEST_FRONT: u32 = VAULT_FACT_DEVICE_SAFE | VAULT_FACT_FOREGROUND;
