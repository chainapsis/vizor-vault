//! Selected-context account export authority.

use super::*;
use seal_core::native_vault::{PAYLOAD_BYTES, VaultMaterial};
use seal_protocol::{AccountPairingEnvelopeV1, TexAccountExtension};

const EXPORT_INTENT_BYTES: usize = 32;
const ACCOUNT_EXPORT_KIND: u32 = 1;
const TEX_ACCOUNT_EXTENSION_KIND: u32 = 6;
const ACCOUNT_PAIRING_ENVELOPE_KIND: u32 = 9;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ExportKind {
    Account,
    TexAccountExtension,
    AccountPairingEnvelope,
}

impl TryFrom<u32> for ExportKind {
    type Error = SealNativeStatus;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            ACCOUNT_EXPORT_KIND => Ok(Self::Account),
            TEX_ACCOUNT_EXTENSION_KIND => Ok(Self::TexAccountExtension),
            ACCOUNT_PAIRING_ENVELOPE_KIND => Ok(Self::AccountPairingEnvelope),
            _ => Err(SealNativeStatus::InvalidInput),
        }
    }
}

pub(super) struct ExportAuthorizingSession {
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Instant,
    kind: ExportKind,
    intent: Zeroizing<[u8; EXPORT_INTENT_BYTES]>,
    authorization: viewing_api::SelectedAuthorizationClaim,
}

pub(super) struct ExportingSession {
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    opened_at: Instant,
    kind: ExportKind,
    intent: Zeroizing<[u8; EXPORT_INTENT_BYTES]>,
    generation: u64,
}

pub(super) fn is_export_state(state: &SessionState) -> bool {
    matches!(
        state,
        SessionState::ExportAuthorizing(_) | SessionState::Exporting(_)
    )
}

pub(super) fn is_expired(state: &SessionState, now: Instant) -> bool {
    let opened_at = match state {
        SessionState::ExportAuthorizing(value) => value.opened_at,
        SessionState::Exporting(value) => value.opened_at,
        _ => return false,
    };
    now.saturating_duration_since(opened_at) >= SESSION_TIMEOUT
}

pub(super) fn active_handle(state: &SessionState) -> Option<[u8; HANDLE_BYTES]> {
    match state {
        SessionState::ExportAuthorizing(value) => Some(*value.lease),
        SessionState::Exporting(value) => Some(*value.lease),
        _ => None,
    }
}

fn begin(
    kind: ExportKind,
    intent: [u8; EXPORT_INTENT_BYTES],
    now: Instant,
) -> Result<SealNativeToken, SealNativeStatus> {
    viewing_api::begin_selected_authorization(|owner, authorization| {
        owner.clear_expired(now);
        if !matches!(owner.state, SessionState::Idle) || vault_api::has_draft(now) {
            return Err(SealNativeStatus::Pending);
        }
        let lease = random_handle().map_err(|_| SealNativeStatus::Unavailable)?;
        owner.state = SessionState::ExportAuthorizing(ExportAuthorizingSession {
            lease: Zeroizing::new(lease),
            opened_at: now,
            kind,
            intent: Zeroizing::new(intent),
            authorization,
        });
        Ok(SealNativeToken { bytes: lease })
    })?
}

fn take_authorization(
    lease: SealNativeToken,
    now: Instant,
) -> Result<(viewing_api::SelectedExportClaim, ExportKind), SealNativeStatus> {
    viewing_api::take_selected_export_authorization(|owner| {
        if is_expired(&owner.state, now) {
            owner.state = SessionState::Idle;
            return Err(SealNativeStatus::Expired);
        }
        let SessionState::ExportAuthorizing(value) = &owner.state else {
            return Err(SealNativeStatus::InvalidLease);
        };
        if *value.lease != lease.bytes {
            return Err(SealNativeStatus::InvalidLease);
        }
        let SessionState::ExportAuthorizing(value) =
            std::mem::replace(&mut owner.state, SessionState::Idle)
        else {
            unreachable!("export authorizing state was checked above")
        };
        let generation = value.authorization.generation();
        let kind = value.kind;
        let authorization = value.authorization;
        owner.state = SessionState::Exporting(ExportingSession {
            lease: value.lease,
            opened_at: value.opened_at,
            kind,
            intent: value.intent,
            generation,
        });
        Ok((authorization, kind))
    })
}

fn clear_exact(lease: SealNativeToken) {
    let _ = native_api::with_owner(|owner| {
        if matches!(active_handle(&owner.state), Some(current) if current == lease.bytes) {
            owner.state = SessionState::Idle;
        }
    });
}

fn compiled_account_export(
    material: &VaultMaterial,
    authorization: &viewing_api::SelectedAuthorizationClaim,
) -> Result<seal_protocol::AccountExport, SealNativeStatus> {
    match authorization.passphrase() {
        Some(passphrase) => {
            vault_api::compiled_account_export_with_passphrase(material, passphrase)
        }
        None => vault_api::compiled_account_export(material),
    }
}

fn tex_account_extension(
    material: &VaultMaterial,
    authorization: &viewing_api::SelectedAuthorizationClaim,
) -> Result<TexAccountExtension, SealNativeStatus> {
    match authorization.passphrase() {
        Some(passphrase) => material
            .tex_account_extension_with_passphrase(passphrase)
            .map_err(|_| SealNativeStatus::SigningFailed),
        None => material
            .tex_account_extension()
            .map_err(|_| SealNativeStatus::SigningFailed),
    }
}

fn pairing_envelope(
    material: &VaultMaterial,
    authorization: &viewing_api::SelectedAuthorizationClaim,
) -> Result<AccountPairingEnvelopeV1, SealNativeStatus> {
    match authorization.passphrase() {
        Some(passphrase) => {
            vault_api::paired_account_envelope_with_passphrase(material, passphrase)
        }
        None => vault_api::paired_account_envelope(material),
    }
}

fn export_message(
    material: &VaultMaterial,
    authorization: &viewing_api::SelectedAuthorizationClaim,
    kind: ExportKind,
) -> Result<Message, SealNativeStatus> {
    Ok(match kind {
        ExportKind::Account => {
            Message::AccountExport(compiled_account_export(material, authorization)?)
        }
        ExportKind::TexAccountExtension => {
            Message::TexAccountExtension(tex_account_extension(material, authorization)?)
        }
        ExportKind::AccountPairingEnvelope => {
            Message::AccountPairingEnvelopeV1(Box::new(pairing_envelope(material, authorization)?))
        }
    })
}

struct ZeroizingExportMessage(Message);

impl Drop for ZeroizingExportMessage {
    fn drop(&mut self) {
        match &mut self.0 {
            Message::AccountExport(export) => export.canonical_ufvk.zeroize(),
            Message::TexAccountExtension(extension) => {
                extension.transparent_account_pubkey.zeroize();
            }
            Message::AccountPairingEnvelopeV1(envelope) => {
                envelope.base_account.canonical_ufvk.zeroize();
                if let Some(review) = envelope.review_context.as_mut() {
                    review.canonical_sapling_dfvk.zeroize();
                }
            }
            _ => {}
        }
    }
}

fn finish(
    lease: SealNativeToken,
    payload: &[u8],
) -> Result<SealNativeFinishResult, SealNativeStatus> {
    let (authorization, kind) = take_authorization(lease, Instant::now())?;
    let material = match vault_api::selected_material(payload) {
        Ok(material) => material,
        Err(status) => {
            clear_exact(lease);
            return Err(status);
        }
    };
    let base_identity = match material.process_viewing_identity() {
        Ok(identity) => identity,
        Err(_) => {
            drop(material);
            clear_exact(lease);
            return Err(SealNativeStatus::SigningFailed);
        }
    };
    if !authorization
        .authorization()
        .matches_base_identity(&base_identity)
    {
        drop(base_identity);
        drop(material);
        clear_exact(lease);
        return Err(SealNativeStatus::BindingMismatch);
    }
    drop(base_identity);
    let selected_identity = match authorization.authorization().passphrase() {
        Some(passphrase) => material.process_viewing_identity_with_passphrase(passphrase),
        None => material.process_viewing_identity(),
    };
    let selected_identity = match selected_identity {
        Ok(identity) => identity,
        Err(_) => {
            drop(material);
            clear_exact(lease);
            return Err(SealNativeStatus::SigningFailed);
        }
    };
    if !authorization
        .authorization()
        .matches_identity(&selected_identity)
    {
        drop(selected_identity);
        drop(material);
        clear_exact(lease);
        return Err(SealNativeStatus::BindingMismatch);
    }
    drop(selected_identity);
    match viewing_api::selected_authorization_is_current(authorization.authorization()) {
        Ok(true) => {}
        Ok(false) => {
            drop(material);
            clear_exact(lease);
            return Err(SealNativeStatus::ViewingStale);
        }
        Err(status) => {
            drop(material);
            clear_exact(lease);
            return Err(status);
        }
    }
    let message = match export_message(&material, authorization.authorization(), kind) {
        Ok(message) => ZeroizingExportMessage(message),
        Err(status) => {
            drop(material);
            clear_exact(lease);
            return Err(status);
        }
    };
    drop(material);
    let encoded = message
        .0
        .encode()
        .map(Zeroizing::new)
        .map_err(|_| SealNativeStatus::ResponseLimit);
    drop(message);
    let mut encoded = match encoded {
        Ok(bytes) if !bytes.is_empty() && bytes.len() <= MAX_OUTPUT_BYTES => bytes,
        Ok(_) => {
            clear_exact(lease);
            return Err(SealNativeStatus::ResponseLimit);
        }
        Err(status) => {
            clear_exact(lease);
            return Err(status);
        }
    };
    viewing_api::publish_selected_authorization(authorization.authorization(), |owner, current| {
        if !current {
            if matches!(active_handle(&owner.state), Some(value) if value == lease.bytes) {
                owner.state = SessionState::Idle;
            }
            return Err(SealNativeStatus::ViewingStale);
        }
        if is_expired(&owner.state, Instant::now()) {
            owner.state = SessionState::Idle;
            return Err(SealNativeStatus::Expired);
        }
        let SessionState::Exporting(value) = &owner.state else {
            return Err(SealNativeStatus::InvalidLease);
        };
        if *value.lease != lease.bytes
            || value.kind != kind
            || value.generation != authorization.authorization().generation()
        {
            return Err(SealNativeStatus::InvalidLease);
        }
        let SessionState::Exporting(value) =
            std::mem::replace(&mut owner.state, SessionState::Idle)
        else {
            unreachable!("exporting state was checked above")
        };
        // Moving the intent through the terminal state proves the original
        // approval binding was retained without exposing it in the response.
        drop(value.intent);
        Ok(SealNativeFinishResult {
            status: SealNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *encoded)),
        })
    })?
}

/// Starts one explicit native account disclosure. The exact kind and 32-byte
/// UI intent remain bound to the returned one-use lease for 120 seconds.
///
/// # Safety
/// `intent` must be readable for `intent_len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_export_begin(
    kind: u32,
    intent: *const u8,
    intent_len: usize,
) -> SealNativeLeaseResult {
    let result = catch_unwind(AssertUnwindSafe(|| {
        if intent.is_null() || intent_len != EXPORT_INTENT_BYTES {
            return Err(SealNativeStatus::InvalidInput);
        }
        let mut owned_intent = [0; EXPORT_INTENT_BYTES];
        // SAFETY: The caller provides an exact readable intent region.
        owned_intent.copy_from_slice(unsafe { std::slice::from_raw_parts(intent, intent_len) });
        begin(ExportKind::try_from(kind)?, owned_intent, Instant::now())
    }))
    .unwrap_or(Err(SealNativeStatus::Internal));
    match result {
        Ok(lease) => SealNativeLeaseResult {
            status: SealNativeStatus::Ok,
            lease,
        },
        Err(status) => SealNativeLeaseResult::failure(status),
    }
}

/// Completes the exact account disclosure using one fresh protected record.
/// The native caller must clear its borrowed plaintext after this call.
///
/// # Safety
/// `payload` must be readable for `len` bytes during this call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn seal_vault_export_finish(
    lease: SealNativeToken,
    payload: *const u8,
    len: usize,
) -> SealNativeFinishResult {
    if payload.is_null() || len != PAYLOAD_BYTES {
        clear_exact(lease);
        return SealNativeFinishResult::failure(SealNativeStatus::InvalidInput);
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: The caller provides an exact readable protected record.
        finish(lease, unsafe { std::slice::from_raw_parts(payload, len) })
    }))
    .unwrap_or_else(|_| {
        clear_exact(lease);
        Err(SealNativeStatus::Internal)
    });
    result.unwrap_or_else(SealNativeFinishResult::failure)
}

#[unsafe(no_mangle)]
pub extern "C" fn seal_vault_export_cancel(lease: SealNativeToken) -> SealNativeStatus {
    catch_unwind(|| {
        native_api::with_owner(|owner| {
            if is_expired(&owner.state, Instant::now()) {
                owner.state = SessionState::Idle;
                return SealNativeStatus::Expired;
            }
            if !matches!(active_handle(&owner.state), Some(value) if value == lease.bytes) {
                return SealNativeStatus::InvalidLease;
            }
            owner.state = SessionState::Idle;
            SealNativeStatus::Ok
        })
        .unwrap_or(SealNativeStatus::Internal)
    })
    .unwrap_or(SealNativeStatus::Internal)
}

#[cfg(test)]
pub(crate) fn export_for_test(kind: u32, payload: &[u8]) -> SealNativeFinishResult {
    let intent = [kind as u8; EXPORT_INTENT_BYTES];
    // SAFETY: Test-owned intent and protected record remain readable for each
    // synchronous call.
    let begun = unsafe { seal_vault_export_begin(kind, intent.as_ptr(), intent.len()) };
    if begun.status != SealNativeStatus::Ok {
        return SealNativeFinishResult::failure(begun.status);
    }
    unsafe { seal_vault_export_finish(begun.lease, payload.as_ptr(), payload.len()) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use seal_core::{native_vault::VaultDraft, passphrase::NativePassphrase};

    fn material(last_word: u16) -> VaultMaterial {
        let mut words = Zeroizing::new(vec![0; seal_core::native_vault::WORD_COUNT]);
        words[23] = last_word;
        let draft = VaultDraft::restore_for_network(&words, SIGNER_NETWORK).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .iter()
                .map(|position| words[*position as usize])
                .collect::<Vec<_>>(),
        );
        draft.confirm(&answers).unwrap()
    }

    fn generated_material() -> VaultMaterial {
        let draft = VaultDraft::generate_for_network(SIGNER_NETWORK).unwrap();
        let words = draft.word_indices().unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .iter()
                .map(|position| words[*position as usize])
                .collect::<Vec<_>>(),
        );
        draft.confirm(&answers).unwrap()
    }

    fn copied(result: SealNativeFinishResult) -> Zeroizing<Vec<u8>> {
        assert_eq!(result.status, SealNativeStatus::Ok);
        assert!(!result.response.data.is_null());
        let bytes = Zeroizing::new(
            // SAFETY: The Rust-owned result remains live until freed below.
            unsafe { std::slice::from_raw_parts(result.response.data, result.response.len) }
                .to_vec(),
        );
        // SAFETY: Every successful result is freed exactly once.
        unsafe { seal_mobile_free(result.response) };
        bytes
    }

    fn submit(context: SealNativeToken, first: &[u8], confirmation: &[u8]) {
        assert_eq!(
            // SAFETY: Both test-owned entries remain readable for this call.
            unsafe {
                seal_passphrase_context_submit(
                    context,
                    first.as_ptr(),
                    first.len(),
                    confirmation.as_ptr(),
                    confirmation.len(),
                )
            },
            SealNativeStatus::Ok
        );
    }

    fn open_hidden(payload: &[u8], first: &[u8], confirmation: &[u8]) -> SealNativeToken {
        let begun = seal_passphrase_context_begin();
        assert_eq!(begun.status, SealNativeStatus::Ok);
        submit(begun.context, first, confirmation);
        assert_eq!(
            // SAFETY: The test-owned record remains readable for this call.
            unsafe {
                seal_vault_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_passphrase_context_commit(begun.context),
            SealNativeStatus::Ok
        );
        begun.context
    }

    fn decode(kind: u32, payload: &[u8]) -> Message {
        Message::decode(copied(export_for_test(kind, payload)).as_slice()).unwrap()
    }

    #[test]
    fn selected_base_and_nfkd_hidden_export_all_three_canonical_kinds() {
        let _guard = crate::global_c_abi_test_guard();
        let vault = material(102);
        let payload = vault.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());

        let Message::AccountExport(base) = decode(ACCOUNT_EXPORT_KIND, payload.as_slice()) else {
            panic!("kind 1 account export")
        };
        assert_eq!(base.capabilities.0, 7);
        let Message::TexAccountExtension(base_tex) =
            decode(TEX_ACCOUNT_EXTENSION_KIND, payload.as_slice())
        else {
            panic!("kind 6 TEX extension")
        };
        assert_eq!(
            base_tex.ordinary_account_commitment,
            base.account_commitment
        );
        let Message::AccountPairingEnvelopeV1(base_pairing) =
            decode(ACCOUNT_PAIRING_ENVELOPE_KIND, payload.as_slice())
        else {
            panic!("kind 9 pairing envelope")
        };
        let expected_paired = vault.paired_account_export().unwrap();
        assert_eq!(base_pairing.base_account.capabilities.0, 7);
        assert_eq!(
            base_pairing.base_account.account_commitment,
            expected_paired.account_commitment
        );
        assert_eq!(
            base_pairing.base_account.canonical_ufvk,
            expected_paired.canonical_ufvk
        );
        assert_ne!(
            base_pairing.base_account.account_commitment,
            base.account_commitment
        );
        assert!(base_pairing.review_context.is_some());
        seal_core::transparent_operation::TransparentOperationContext::from_pairing(&base_pairing)
            .unwrap();

        let context = open_hidden(payload.as_slice(), "Café".as_bytes(), b"Cafe\xcc\x81");
        let passphrase = NativePassphrase::from_utf8("Café".as_bytes().to_vec().into()).unwrap();
        let expected = vault.account_export_with_passphrase(&passphrase).unwrap();
        let Message::AccountExport(hidden) = decode(ACCOUNT_EXPORT_KIND, payload.as_slice()) else {
            panic!("hidden kind 1 account export")
        };
        assert_eq!(hidden.capabilities.0, 7);
        assert_eq!(hidden.account_commitment, expected.account_commitment);
        assert_eq!(hidden.canonical_ufvk, expected.canonical_ufvk);
        let Message::TexAccountExtension(hidden_tex) =
            decode(TEX_ACCOUNT_EXTENSION_KIND, payload.as_slice())
        else {
            panic!("hidden kind 6 TEX extension")
        };
        let expected_tex = vault
            .tex_account_extension_with_passphrase(&passphrase)
            .unwrap();
        assert_eq!(hidden_tex, expected_tex);
        assert_eq!(
            hidden_tex.ordinary_account_commitment,
            hidden.account_commitment
        );
        let Message::AccountPairingEnvelopeV1(hidden_pairing) =
            decode(ACCOUNT_PAIRING_ENVELOPE_KIND, payload.as_slice())
        else {
            panic!("hidden kind 9 pairing envelope")
        };
        let expected_pairing =
            vault_api::paired_account_envelope_with_passphrase(&vault, &passphrase).unwrap();
        let expected_paired = vault
            .paired_account_export_with_passphrase(&passphrase)
            .unwrap();
        assert_eq!(*hidden_pairing, expected_pairing);
        assert_eq!(hidden_pairing.base_account.capabilities.0, 7);
        assert_eq!(
            hidden_pairing.base_account.account_commitment,
            expected_paired.account_commitment
        );
        assert_eq!(
            hidden_pairing.base_account.canonical_ufvk,
            expected_paired.canonical_ufvk
        );
        assert_ne!(
            hidden_pairing.base_account.account_commitment,
            hidden.account_commitment
        );
        assert_ne!(hidden.account_commitment, base.account_commitment);

        let closing = seal_passphrase_context_close_begin();
        assert_eq!(closing.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_passphrase_context_close_commit(closing.close),
            SealNativeStatus::Ok
        );
        assert_eq!(
            seal_passphrase_context_cancel(context),
            SealNativeStatus::ViewingStale
        );
    }

    #[test]
    fn empty_hidden_is_explicitly_selected_and_never_falls_back() {
        let _guard = crate::global_c_abi_test_guard();
        let vault = material(102);
        let payload = vault.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let Message::AccountExport(base) = decode(ACCOUNT_EXPORT_KIND, payload.as_slice()) else {
            panic!("base export")
        };
        open_hidden(payload.as_slice(), b"", b"");
        assert_eq!(seal_passphrase_context_status().kind, 2);
        let Message::AccountExport(hidden) = decode(ACCOUNT_EXPORT_KIND, payload.as_slice()) else {
            panic!("empty hidden export")
        };
        assert_eq!(hidden, base);
    }

    #[test]
    fn begin_validates_ready_kind_intent_exclusivity_and_exact_cancel() {
        let _guard = crate::global_c_abi_test_guard();
        let intent = [0x31; EXPORT_INTENT_BYTES];
        let invalid = unsafe {
            seal_vault_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len() - 1)
        };
        assert_eq!(invalid.status, SealNativeStatus::InvalidInput);
        assert_eq!(invalid.lease.bytes, [0; HANDLE_BYTES]);
        let invalid = unsafe { seal_vault_export_begin(17, intent.as_ptr(), intent.len()) };
        assert_eq!(invalid.status, SealNativeStatus::InvalidInput);
        let unavailable =
            unsafe { seal_vault_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
        assert_eq!(unavailable.status, SealNativeStatus::ViewingUnavailable);

        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let begun =
            unsafe { seal_vault_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
        assert_eq!(begun.status, SealNativeStatus::Ok);
        native_api::with_owner(|owner| {
            let SessionState::ExportAuthorizing(value) = &owner.state else {
                panic!("export authorizing")
            };
            assert_eq!(value.kind, ExportKind::Account);
            assert_eq!(*value.intent, intent);
        })
        .unwrap();
        let pending = unsafe {
            seal_vault_export_begin(TEX_ACCOUNT_EXTENSION_KIND, intent.as_ptr(), intent.len())
        };
        assert_eq!(pending.status, SealNativeStatus::Pending);
        let mut stale = begun.lease;
        stale.bytes[0] ^= 1;
        assert_eq!(
            seal_vault_export_cancel(stale),
            SealNativeStatus::InvalidLease
        );
        assert_eq!(seal_vault_export_cancel(begun.lease), SealNativeStatus::Ok);
        assert_eq!(
            seal_vault_export_cancel(begun.lease),
            SealNativeStatus::InvalidLease
        );
    }

    #[test]
    fn finish_is_one_use_and_rejects_foreign_base_family_without_output() {
        let _guard = crate::global_c_abi_test_guard();
        let vault = material(102);
        let payload = vault.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let intent = [0x44; EXPORT_INTENT_BYTES];
        let begun =
            unsafe { seal_vault_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
        let foreign = generated_material().protected_payload().unwrap();
        let rejected =
            unsafe { seal_vault_export_finish(begun.lease, foreign.as_ptr(), foreign.len()) };
        assert_eq!(rejected.status, SealNativeStatus::BindingMismatch);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
        let retry =
            unsafe { seal_vault_export_finish(begun.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(retry.status, SealNativeStatus::InvalidLease);

        let success = export_for_test(ACCOUNT_EXPORT_KIND, payload.as_slice());
        assert_eq!(success.status, SealNativeStatus::Ok);
        unsafe { seal_mobile_free(success.response) };
    }

    #[test]
    fn hidden_export_rejects_a_foreign_base_family_before_selected_output() {
        let _guard = crate::global_c_abi_test_guard();
        let vault = material(102);
        let payload = vault.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        open_hidden(payload.as_slice(), b"hidden", b"hidden");
        let intent = [0x45; EXPORT_INTENT_BYTES];
        let begun =
            unsafe { seal_vault_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
        let foreign = generated_material().protected_payload().unwrap();
        let rejected =
            unsafe { seal_vault_export_finish(begun.lease, foreign.as_ptr(), foreign.len()) };
        assert_eq!(rejected.status, SealNativeStatus::BindingMismatch);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
    }

    #[test]
    fn original_deadline_expires_without_refresh() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let intent = [0x55; EXPORT_INTENT_BYTES];
        let begun =
            unsafe { seal_vault_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len()) };
        native_api::with_owner(|owner| {
            let SessionState::ExportAuthorizing(value) = &mut owner.state else {
                panic!("export authorizing")
            };
            value.opened_at = Instant::now() - SESSION_TIMEOUT;
        })
        .unwrap();
        let expired =
            unsafe { seal_vault_export_finish(begun.lease, payload.as_ptr(), payload.len()) };
        assert_eq!(expired.status, SealNativeStatus::Expired);
        assert!(expired.response.data.is_null());
        assert_eq!(
            seal_vault_export_cancel(begun.lease),
            SealNativeStatus::InvalidLease
        );
    }

    #[test]
    fn in_flight_cancel_blocks_publication_and_drains_hidden_before_cleanup() {
        let _guard = crate::global_c_abi_test_guard();
        let vault = material(102);
        let payload = vault.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        open_hidden(payload.as_slice(), b"hidden", b"hidden");
        let intent = [0x66; EXPORT_INTENT_BYTES];
        let begun = unsafe {
            seal_vault_export_begin(ACCOUNT_PAIRING_ENVELOPE_KIND, intent.as_ptr(), intent.len())
        };
        assert_eq!(begun.status, SealNativeStatus::Ok);
        let (authorization, kind) = take_authorization(begun.lease, Instant::now()).unwrap();
        assert_eq!(kind, ExportKind::AccountPairingEnvelope);
        assert_eq!(seal_vault_export_cancel(begun.lease), SealNativeStatus::Ok);

        let closing = seal_passphrase_context_close_begin();
        assert_eq!(closing.status, SealNativeStatus::Ok);
        assert_eq!(
            seal_passphrase_context_close_commit(closing.close),
            SealNativeStatus::Pending
        );
        let publication = viewing_api::publish_selected_authorization(
            authorization.authorization(),
            |owner, current| {
                assert!(!current);
                assert!(matches!(owner.state, SessionState::Idle));
                Err::<(), _>(SealNativeStatus::ViewingStale)
            },
        )
        .unwrap();
        assert_eq!(publication, Err(SealNativeStatus::ViewingStale));
        drop(authorization);
        assert_eq!(
            seal_passphrase_context_close_commit(closing.close),
            SealNativeStatus::Ok
        );
    }

    #[test]
    fn full_invalidation_waits_for_base_export_worker_and_preserves_replacement() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let first_intent = [0x71; EXPORT_INTENT_BYTES];
        let first = unsafe {
            seal_vault_export_begin(
                ACCOUNT_EXPORT_KIND,
                first_intent.as_ptr(),
                first_intent.len(),
            )
        };
        let (authorization, _) = take_authorization(first.lease, Instant::now()).unwrap();
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Pending);
        assert_eq!(seal_viewing_status(), SealNativeStatus::ViewingUnavailable);
        assert_eq!(
            seal_vault_export_cancel(first.lease),
            SealNativeStatus::InvalidLease
        );
        drop(authorization);
        assert_eq!(seal_viewing_invalidate(), SealNativeStatus::Ok);

        crate::install_viewing_for_test(payload.as_slice());
        let replacement_intent = [0x72; EXPORT_INTENT_BYTES];
        let replacement = unsafe {
            seal_vault_export_begin(
                ACCOUNT_EXPORT_KIND,
                replacement_intent.as_ptr(),
                replacement_intent.len(),
            )
        };
        assert_eq!(replacement.status, SealNativeStatus::Ok);
        assert_ne!(replacement.lease.bytes, first.lease.bytes);
        assert_eq!(
            seal_vault_export_cancel(first.lease),
            SealNativeStatus::InvalidLease
        );
        assert_eq!(
            seal_vault_export_cancel(replacement.lease),
            SealNativeStatus::Ok
        );
    }
}
