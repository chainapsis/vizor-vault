//! Native-only discriminator for the currently owned signing route.

use super::*;

/// Zero means unknown, one ordinary shared spend, and four independent batch.
/// The profile is read only from the exact active owner, never inferred from
/// token bytes or from an unvalidated UR family.
#[unsafe(no_mangle)]
pub extern "C" fn vault_request_profile(token: VaultNativeToken) -> u32 {
    let _network_entry = crate::network_api::entry();
    catch_unwind(AssertUnwindSafe(|| {
        native_api::with_owner(|owner| {
            owner.clear_expired(Instant::now());
            profile(&owner.state, &token.bytes)
        })
        .unwrap_or(0)
    }))
    .unwrap_or(0)
}

fn profile(state: &SessionState, token: &[u8; HANDLE_BYTES]) -> u32 {
    match state {
        SessionState::SpendAwaitingCameraStop(value) | SessionState::SpendAwaitingReview(value)
            if value.handle == *token =>
        {
            match value.request {
                spend_api::SpendPreflightRequest::Legacy(_) => 1,
                spend_api::SpendPreflightRequest::IndependentBatch(_) => 4,
            }
        }
        SessionState::SpendReviewAuthenticating(value) if value.handle == *token => value.profile,
        SessionState::Reviewing(value) if value.handle == *token => match value.request {
            PendingRequest::IndependentBatch(_) => 4,
            PendingRequest::Ordinary(_) | PendingRequest::MultipleRecipient(_) => 1,
        },
        state if native_api::request_profile(state, token).is_some() => {
            native_api::request_profile(state, token).unwrap_or(0)
        }
        state if spend_api::request_profile(state, token).is_some() => {
            spend_api::request_profile(state, token).unwrap_or(0)
        }
        _ => 0,
    }
}
