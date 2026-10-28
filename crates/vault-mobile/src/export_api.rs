//! Selected-context account export authority.

use super::*;
#[cfg(test)]
use vault_core::native_vault::VaultMaterial;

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
    type Error = VaultNativeStatus;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            ACCOUNT_EXPORT_KIND => Ok(Self::Account),
            TEX_ACCOUNT_EXTENSION_KIND => Ok(Self::TexAccountExtension),
            ACCOUNT_PAIRING_ENVELOPE_KIND => Ok(Self::AccountPairingEnvelope),
            _ => Err(VaultNativeStatus::InvalidInput),
        }
    }
}

pub(super) struct ExportAuthorizingSession {
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    lifetime: qr_lifetime::QrLifetime,
    kind: ExportKind,
    policy: Option<crate::one_time_policy::Publication>,
    intent: Zeroizing<[u8; EXPORT_INTENT_BYTES]>,
    viewing: viewing_api::SelectedDisclosureClaim,
}

pub(super) struct ExportingSession {
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    lifetime: qr_lifetime::QrLifetime,
    kind: ExportKind,
    policy: Option<crate::one_time_policy::Publication>,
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
    let lifetime = match state {
        SessionState::ExportAuthorizing(value) => value.lifetime,
        SessionState::Exporting(value) => value.lifetime,
        _ => return false,
    };
    lifetime.is_expired_at(now)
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
    lifetime: qr_lifetime::QrLifetime,
) -> Result<VaultNativeToken, VaultNativeStatus> {
    viewing_api::begin_selected_disclosure(|owner, viewing| {
        owner.clear_expired(now);
        if !matches!(owner.state, SessionState::Idle) || vault_api::has_draft(now) {
            return Err(VaultNativeStatus::Pending);
        }
        let lease = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        owner.state = SessionState::ExportAuthorizing(ExportAuthorizingSession {
            lease: Zeroizing::new(lease),
            lifetime,
            kind,
            policy: (kind == ExportKind::AccountPairingEnvelope)
                .then(crate::one_time_policy::Publication::capture),
            intent: Zeroizing::new(intent),
            viewing,
        });
        Ok(VaultNativeToken { bytes: lease })
    })?
}

fn take_authorization(
    lease: VaultNativeToken,
    now: Instant,
) -> Result<
    (
        viewing_api::SelectedExportClaim,
        (ExportKind, Option<crate::one_time_policy::Publication>),
    ),
    VaultNativeStatus,
> {
    viewing_api::take_selected_export_viewing(|owner| {
        if is_expired(&owner.state, now) {
            owner.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::ExportAuthorizing(value) = &owner.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if *value.lease != lease.bytes {
            return Err(VaultNativeStatus::InvalidLease);
        }
        let SessionState::ExportAuthorizing(value) =
            std::mem::replace(&mut owner.state, SessionState::Idle)
        else {
            unreachable!("export authorizing state was checked above")
        };
        let generation = value.viewing.generation();
        let kind = value.kind;
        let policy = value.policy;
        let authorization = value.viewing;
        owner.state = SessionState::Exporting(ExportingSession {
            lease: value.lease,
            lifetime: value.lifetime,
            kind,
            policy,
            intent: value.intent,
            generation,
        });
        Ok((authorization, (kind, policy)))
    })
}

fn clear_exact(lease: VaultNativeToken) {
    let _ = native_api::with_owner(|owner| {
        if matches!(active_handle(&owner.state), Some(current) if current == lease.bytes) {
            owner.state = SessionState::Idle;
        }
    });
}

fn export_message(
    viewing: &viewing_api::SelectedDisclosureClaim,
    kind: ExportKind,
    policy: Option<crate::one_time_policy::Publication>,
) -> Result<Message, VaultNativeStatus> {
    let identity = viewing.identity();
    Ok(match kind {
        ExportKind::Account => {
            let mut export = identity
                .account_export()
                .map_err(|_| VaultNativeStatus::BindingMismatch)?;
            export.capabilities = vault_protocol::AccountCapabilities::new(
                export.capabilities.0 | vault_protocol::AccountCapabilities::SIGN_SHARED_SPEND_V2,
            )
            .map_err(|_| VaultNativeStatus::BindingMismatch)?;
            Message::AccountExport(export)
        }
        ExportKind::TexAccountExtension => {
            Message::TexAccountExtension(identity.tex_extension().clone())
        }
        ExportKind::AccountPairingEnvelope => Message::AccountPairingEnvelopeV1(Box::new(
            policy
                .ok_or(VaultNativeStatus::BindingMismatch)?
                .project_pairing(
                    identity
                        .account_pairing_envelope()
                        .map_err(|_| VaultNativeStatus::BindingMismatch)?,
                ),
        )),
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
            }
            _ => {}
        }
    }
}

fn finish(lease: VaultNativeToken) -> Result<VaultNativeFinishResult, VaultNativeStatus> {
    let (authorization, (kind, policy)) = take_authorization(lease, Instant::now())?;
    if let Some(policy) = policy
        && let Err(status) = policy.check()
    {
        clear_exact(lease);
        return Err(status);
    }
    let message = match export_message(authorization.viewing(), kind, policy) {
        Ok(message) => ZeroizingExportMessage(message),
        Err(status) => {
            clear_exact(lease);
            return Err(status);
        }
    };
    let encoded = message
        .0
        .encode()
        .map(Zeroizing::new)
        .map_err(|_| VaultNativeStatus::ResponseLimit);
    drop(message);
    let mut encoded = match encoded {
        Ok(bytes) if !bytes.is_empty() && bytes.len() <= MAX_OUTPUT_BYTES => bytes,
        Ok(_) => {
            clear_exact(lease);
            return Err(VaultNativeStatus::ResponseLimit);
        }
        Err(status) => {
            clear_exact(lease);
            return Err(status);
        }
    };
    viewing_api::publish_selected_disclosure(authorization.viewing(), |owner, current| {
        if let Some(policy) = policy
            && let Err(status) = policy.check()
        {
            if matches!(active_handle(&owner.state), Some(current) if current == lease.bytes) {
                owner.state = SessionState::Idle;
            }
            return Err(status);
        }
        if !current {
            if matches!(active_handle(&owner.state), Some(value) if value == lease.bytes) {
                owner.state = SessionState::Idle;
            }
            return Err(VaultNativeStatus::ViewingStale);
        }
        if is_expired(&owner.state, Instant::now()) {
            owner.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::Exporting(value) = &owner.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if *value.lease != lease.bytes
            || value.kind != kind
            || value.policy != policy
            || value.generation != authorization.viewing().generation()
        {
            return Err(VaultNativeStatus::InvalidLease);
        }
        let SessionState::Exporting(value) =
            std::mem::replace(&mut owner.state, SessionState::Idle)
        else {
            unreachable!("exporting state was checked above")
        };
        // Moving the intent through the terminal state proves the original
        // approval binding was retained without exposing it in the response.
        drop(value.intent);
        Ok(VaultNativeFinishResult {
            status: VaultNativeStatus::Ok,
            response: into_buffer(std::mem::take(&mut *encoded)),
        })
    })?
}

/// Starts one explicit native account disclosure. The exact kind and 32-byte
/// UI intent remain bound to the returned one-use lease for 120 seconds.
///
/// # Safety
/// `intent` must remain valid, readable, and unchanged for `intent_len` bytes
/// during this call, with no concurrent mutation.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn vault_custody_export_begin(
    kind: u32,
    intent: *const u8,
    intent_len: usize,
) -> VaultQrLifetimeLeaseResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| {
        if intent.is_null() || intent_len != EXPORT_INTENT_BYTES {
            return Err(VaultNativeStatus::InvalidInput);
        }
        let mut owned_intent = [0; EXPORT_INTENT_BYTES];
        // SAFETY: The exact length was checked above, and the caller contract
        // keeps this intent valid and unchanged without concurrent mutation.
        owned_intent.copy_from_slice(unsafe { std::slice::from_raw_parts(intent, intent_len) });
        let lifetime = qr_lifetime::QrLifetime::capture(SESSION_TIMEOUT)?;
        begin(
            ExportKind::try_from(kind)?,
            owned_intent,
            Instant::now(),
            lifetime,
        )
        .map(|lease| (lease, lifetime))
    }))
    .unwrap_or(Err(VaultNativeStatus::Internal));
    match result {
        Ok((lease, lifetime)) => VaultQrLifetimeLeaseResult::success(lease, lifetime),
        Err(status) => VaultQrLifetimeLeaseResult::failure(status),
    }
}

/// Completes the exact disclosure from its native selected viewing identity.
/// No protected record, seed, or passphrase is accepted by this API.
#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_export_finish(lease: VaultNativeToken) -> VaultNativeFinishResult {
    let _network_entry = crate::network_api::entry();
    let result = catch_unwind(AssertUnwindSafe(|| finish(lease))).unwrap_or_else(|_| {
        clear_exact(lease);
        Err(VaultNativeStatus::Internal)
    });
    result.unwrap_or_else(VaultNativeFinishResult::failure)
}

#[unsafe(no_mangle)]
pub extern "C" fn vault_custody_export_cancel(lease: VaultNativeToken) -> VaultNativeStatus {
    let _network_entry = crate::network_api::entry();
    catch_unwind(|| {
        native_api::with_owner(|owner| {
            if is_expired(&owner.state, Instant::now()) {
                owner.state = SessionState::Idle;
                return VaultNativeStatus::Expired;
            }
            if !matches!(active_handle(&owner.state), Some(value) if value == lease.bytes) {
                return VaultNativeStatus::InvalidLease;
            }
            owner.state = SessionState::Idle;
            VaultNativeStatus::Ok
        })
        .unwrap_or(VaultNativeStatus::Internal)
    })
    .unwrap_or(VaultNativeStatus::Internal)
}

#[cfg(test)]
pub(crate) fn export_for_test(kind: u32) -> VaultNativeFinishResult {
    let intent = [kind as u8; EXPORT_INTENT_BYTES];
    // SAFETY: The test-owned intent remains readable during this synchronous call.
    let begun = unsafe { vault_custody_export_begin(kind, intent.as_ptr(), intent.len()) };
    if begun.status != VaultNativeStatus::Ok {
        return VaultNativeFinishResult::failure(begun.status);
    }
    vault_custody_export_finish(begun.lease)
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_core::{native_vault::VaultDraft, passphrase::NativePassphrase};

    fn material(last_word: u16) -> VaultMaterial {
        let mut words = Zeroizing::new(vec![0; vault_core::native_vault::WORD_COUNT]);
        words[23] = last_word;
        let draft = VaultDraft::restore_for_network(&words, selected_network()).unwrap();
        let answers = Zeroizing::new(
            draft
                .confirmation_positions()
                .iter()
                .map(|position| words[*position as usize])
                .collect::<Vec<_>>(),
        );
        draft.confirm(&answers).unwrap()
    }

    fn copied(result: VaultNativeFinishResult) -> Zeroizing<Vec<u8>> {
        assert_eq!(result.status, VaultNativeStatus::Ok);
        assert!(!result.response.data.is_null());
        let bytes = Zeroizing::new(
            // SAFETY: The Rust-owned result remains live until freed below.
            unsafe { std::slice::from_raw_parts(result.response.data, result.response.len) }
                .to_vec(),
        );
        // SAFETY: Every successful result is freed exactly once.
        unsafe { vault_mobile_free(result.response) };
        bytes
    }

    fn submit(context: VaultNativeToken, first: &[u8], confirmation: &[u8]) {
        assert_eq!(
            // SAFETY: Both test-owned entries remain readable for this call.
            unsafe {
                vault_passphrase_context_submit(
                    context,
                    first.as_ptr(),
                    first.len(),
                    confirmation.as_ptr(),
                    confirmation.len(),
                )
            },
            VaultNativeStatus::Ok
        );
    }

    fn open_hidden(payload: &[u8], first: &[u8], confirmation: &[u8]) -> VaultNativeToken {
        let begun = vault_passphrase_context_begin();
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        submit(begun.context, first, confirmation);
        assert_eq!(
            // SAFETY: The test-owned record remains readable for this call.
            unsafe {
                vault_custody_passphrase_context_prepare(
                    begun.context,
                    payload.as_ptr(),
                    payload.len(),
                )
            },
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_commit(begun.context),
            VaultNativeStatus::Ok
        );
        begun.context
    }

    fn decode(kind: u32) -> Message {
        Message::decode(copied(export_for_test(kind)).as_slice()).unwrap()
    }

    #[test]
    fn one_time_policy_changes_only_new_pairing_capability_not_identity() {
        let _guard = crate::global_c_abi_test_guard();
        let vault = material(102);
        let payload = vault.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let capture =
            std::env::var_os("VAULT_PUBLIC_PAIRING_EXPORT_DIR").map(std::path::PathBuf::from);
        if capture.is_some() {
            let generation = [1; 32];
            // SAFETY: The public fixture buffers remain readable for each synchronous call.
            let switch = unsafe {
                crate::vault_network_switch_begin(2, generation.as_ptr(), generation.len())
            };
            assert_eq!(switch.status, VaultNativeStatus::Ok);
            assert_eq!(
                unsafe {
                    crate::vault_network_switch_prepare(
                        switch.token,
                        payload.as_ptr(),
                        payload.len(),
                    )
                },
                VaultNativeStatus::Ok
            );
            assert_eq!(
                crate::vault_network_switch_commit(switch.token),
                VaultNativeStatus::Ok
            );
        }
        let canonical = viewing_api::snapshot()
            .unwrap()
            .identity
            .account_pairing_envelope()
            .unwrap();
        let Message::AccountPairingEnvelopeV1(off) = decode(ACCOUNT_PAIRING_ENVELOPE_KIND) else {
            panic!("kind9")
        };
        assert_eq!(off.base_account.capabilities.0, 7);
        let frozen_off = off.clone();
        assert_eq!(
            crate::vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        let Message::AccountPairingEnvelopeV1(on) = decode(ACCOUNT_PAIRING_ENVELOPE_KIND) else {
            panic!("kind9")
        };
        assert_eq!(*on, canonical);
        let mut only_bit = (*off).clone();
        only_bit.base_account.capabilities.0 |=
            vault_protocol::AccountCapabilities::SIGN_ONE_TIME_IVK_V1;
        assert_eq!(only_bit, *on);
        assert_eq!(frozen_off, off);
        assert_eq!(
            viewing_api::snapshot()
                .unwrap()
                .identity
                .account_pairing_envelope()
                .unwrap(),
            canonical
        );
        assert_eq!(
            crate::vault_one_time_address_verification_policy_set(0),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            decode(ACCOUNT_PAIRING_ENVELOPE_KIND),
            Message::AccountPairingEnvelopeV1(off)
        );
        if let Some(directory) = capture {
            std::fs::create_dir_all(&directory).unwrap();
            for hidden in [false, true] {
                if hidden {
                    open_hidden(payload.as_slice(), "Café".as_bytes(), b"Cafe\xcc\x81");
                }
                let label = if hidden { "hidden" } else { "base" };
                let before = viewing_api::snapshot()
                    .unwrap()
                    .identity
                    .account_pairing_envelope()
                    .unwrap();
                let before = Message::AccountPairingEnvelopeV1(Box::new(before))
                    .encode()
                    .unwrap();
                assert_eq!(
                    crate::vault_one_time_address_verification_policy_set(0),
                    VaultNativeStatus::Ok
                );
                let off = copied(export_for_test(ACCOUNT_PAIRING_ENVELOPE_KIND));
                assert_eq!(
                    crate::vault_one_time_address_verification_policy_set(1),
                    VaultNativeStatus::Ok
                );
                let on = copied(export_for_test(ACCOUNT_PAIRING_ENVELOPE_KIND));
                let Message::AccountPairingEnvelopeV1(mut projected) =
                    Message::decode(&off).unwrap()
                else {
                    panic!("kind9")
                };
                assert_eq!(projected.base_account.capabilities.0, 7);
                projected.base_account.capabilities.0 |=
                    vault_protocol::AccountCapabilities::SIGN_ONE_TIME_IVK_V1;
                assert_eq!(
                    Message::AccountPairingEnvelopeV1(projected)
                        .encode()
                        .unwrap(),
                    on.as_slice()
                );
                let after = viewing_api::snapshot()
                    .unwrap()
                    .identity
                    .account_pairing_envelope()
                    .unwrap();
                let after = Message::AccountPairingEnvelopeV1(Box::new(after))
                    .encode()
                    .unwrap();
                assert_eq!(before, after);
                assert_eq!(before, on.as_slice());
                for (suffix, bytes) in [
                    ("off", off.as_slice()),
                    ("on", on.as_slice()),
                    ("canonical-before", before.as_slice()),
                    ("canonical-after", after.as_slice()),
                ] {
                    std::fs::write(directory.join(format!("{label}-{suffix}.cbor")), bytes)
                        .unwrap();
                }
            }
        }
    }

    #[test]
    fn selected_base_and_nfkd_hidden_export_all_three_canonical_kinds() {
        let _guard = crate::global_c_abi_test_guard();
        assert_eq!(
            crate::vault_one_time_address_verification_policy_set(1),
            VaultNativeStatus::Ok
        );
        let vault = material(102);
        let payload = vault.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());

        let Message::AccountExport(base) = decode(ACCOUNT_EXPORT_KIND) else {
            panic!("kind 1 account export")
        };
        assert_eq!(base.capabilities.0, 7);
        let Message::TexAccountExtension(base_tex) = decode(TEX_ACCOUNT_EXTENSION_KIND) else {
            panic!("kind 6 TEX extension")
        };
        assert_eq!(
            base_tex.ordinary_account_commitment,
            base.account_commitment
        );
        let Message::AccountPairingEnvelopeV1(base_pairing) = decode(ACCOUNT_PAIRING_ENVELOPE_KIND)
        else {
            panic!("kind 9 pairing envelope")
        };
        let expected_paired = vault.paired_account_export().unwrap();
        assert_eq!(
            base_pairing.base_account.capabilities.0,
            vault_protocol::AccountCapabilities::LEGACY_ORDINARY_MASK
                | vault_protocol::AccountCapabilities::SIGN_SHARED_SPEND_V2
                | vault_protocol::AccountCapabilities::SIGN_ONE_TIME_IVK_V1
        );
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
        vault_core::transparent_operation::TransparentOperationContext::from_pairing(&base_pairing)
            .unwrap();

        let context = open_hidden(payload.as_slice(), "Café".as_bytes(), b"Cafe\xcc\x81");
        let passphrase = NativePassphrase::from_utf8("Café".as_bytes().to_vec().into()).unwrap();
        let expected = vault.account_export_with_passphrase(&passphrase).unwrap();
        let Message::AccountExport(hidden) = decode(ACCOUNT_EXPORT_KIND) else {
            panic!("hidden kind 1 account export")
        };
        assert_eq!(hidden.capabilities.0, 7);
        assert_eq!(hidden.account_commitment, expected.account_commitment);
        assert_eq!(hidden.canonical_ufvk, expected.canonical_ufvk);
        let Message::TexAccountExtension(hidden_tex) = decode(TEX_ACCOUNT_EXTENSION_KIND) else {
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
            decode(ACCOUNT_PAIRING_ENVELOPE_KIND)
        else {
            panic!("hidden kind 9 pairing envelope")
        };
        let expected_pairing =
            vault_api::paired_account_envelope_with_passphrase(&vault, &passphrase).unwrap();
        let expected_paired = vault
            .paired_account_export_with_passphrase(&passphrase)
            .unwrap();
        assert_eq!(*hidden_pairing, expected_pairing);
        assert_eq!(
            hidden_pairing.base_account.capabilities.0,
            vault_protocol::AccountCapabilities::LEGACY_ORDINARY_MASK
                | vault_protocol::AccountCapabilities::SIGN_SHARED_SPEND_V2
                | vault_protocol::AccountCapabilities::SIGN_ONE_TIME_IVK_V1
        );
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

        let closing = vault_passphrase_context_close_begin();
        assert_eq!(closing.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_passphrase_context_cancel(context),
            VaultNativeStatus::ViewingStale
        );
    }

    #[test]
    fn empty_hidden_is_explicitly_selected_and_never_falls_back() {
        let _guard = crate::global_c_abi_test_guard();
        let vault = material(102);
        let payload = vault.protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let Message::AccountExport(base) = decode(ACCOUNT_EXPORT_KIND) else {
            panic!("base export")
        };
        open_hidden(payload.as_slice(), b"", b"");
        assert_eq!(vault_passphrase_context_status().kind, 2);
        let Message::AccountExport(hidden) = decode(ACCOUNT_EXPORT_KIND) else {
            panic!("empty hidden export")
        };
        assert_eq!(hidden, base);
    }

    #[test]
    fn begin_validates_ready_kind_intent_exclusivity_and_exact_cancel() {
        let _guard = crate::global_c_abi_test_guard();
        let intent = [0x31; EXPORT_INTENT_BYTES];
        let invalid = unsafe {
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len() - 1)
        };
        assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
        assert_eq!(invalid.lease.bytes, [0; HANDLE_BYTES]);
        let invalid = unsafe { vault_custody_export_begin(17, intent.as_ptr(), intent.len()) };
        assert_eq!(invalid.status, VaultNativeStatus::InvalidInput);
        let unavailable = unsafe {
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
        };
        assert_eq!(unavailable.status, VaultNativeStatus::ViewingUnavailable);

        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let begun = unsafe {
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
        };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        native_api::with_owner(|owner| {
            let SessionState::ExportAuthorizing(value) = &owner.state else {
                panic!("export authorizing")
            };
            assert_eq!(value.kind, ExportKind::Account);
            assert_eq!(*value.intent, intent);
        })
        .unwrap();
        let pending = unsafe {
            vault_custody_export_begin(TEX_ACCOUNT_EXTENSION_KIND, intent.as_ptr(), intent.len())
        };
        assert_eq!(pending.status, VaultNativeStatus::Pending);
        let mut stale = begun.lease;
        stale.bytes[0] ^= 1;
        assert_eq!(
            vault_custody_export_cancel(stale),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            vault_custody_export_cancel(begun.lease),
            VaultNativeStatus::Ok
        );
        assert_eq!(
            vault_custody_export_cancel(begun.lease),
            VaultNativeStatus::InvalidLease
        );
    }

    #[test]
    fn finish_is_one_use_without_accepting_protected_material() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        drop(payload);
        let intent = [0x44; EXPORT_INTENT_BYTES];
        let begun = unsafe {
            vault_custody_export_begin(ACCOUNT_PAIRING_ENVELOPE_KIND, intent.as_ptr(), intent.len())
        };
        let bytes = copied(vault_custody_export_finish(begun.lease));
        assert!(matches!(
            Message::decode(&bytes).unwrap(),
            Message::AccountPairingEnvelopeV1(_)
        ));
        let retry = vault_custody_export_finish(begun.lease);
        assert_eq!(retry.status, VaultNativeStatus::InvalidLease);
        assert!(retry.response.data.is_null());
    }

    #[test]
    fn hidden_export_cannot_fall_back_after_the_selected_context_closes() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        open_hidden(payload.as_slice(), b"hidden", b"hidden");
        drop(payload);
        let intent = [0x45; EXPORT_INTENT_BYTES];
        let begun = unsafe {
            vault_custody_export_begin(ACCOUNT_PAIRING_ENVELOPE_KIND, intent.as_ptr(), intent.len())
        };
        let closing = vault_passphrase_context_close_begin();
        assert_eq!(closing.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Ok
        );
        let rejected = vault_custody_export_finish(begun.lease);
        assert_ne!(rejected.status, VaultNativeStatus::Ok);
        assert!(rejected.response.data.is_null());
        assert_eq!(rejected.response.len, 0);
    }

    #[test]
    fn a_pending_account_disclosure_blocks_network_activation() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let intent = [0x46; 32];
        let begun = unsafe { vault_custody_export_begin(9, intent.as_ptr(), intent.len()) };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let before = crate::network_api::vault_network_state();
        let target = if before.network == 1 { 2 } else { 1 };
        let rejected = unsafe {
            crate::network_api::vault_network_switch_begin(target, [1u8; 32].as_ptr(), 32)
        };
        assert_eq!(rejected.status, VaultNativeStatus::Pending);
        assert_eq!(
            crate::network_api::vault_network_state().epoch,
            before.epoch
        );
        assert_eq!(
            crate::network_api::vault_network_state().network,
            before.network
        );
        assert_eq!(
            vault_custody_export_cancel(begun.lease),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn original_deadline_expires_without_refresh() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let intent = [0x55; EXPORT_INTENT_BYTES];
        let begun = unsafe {
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
        };
        native_api::with_owner(|owner| {
            let SessionState::ExportAuthorizing(value) = &mut owner.state else {
                panic!("export authorizing")
            };
            value.lifetime = qr_lifetime::QrLifetime::Timed {
                deadline: Instant::now(),
                revision: 1,
            };
        })
        .unwrap();
        let expired = vault_custody_export_finish(begun.lease);
        assert_eq!(expired.status, VaultNativeStatus::Expired);
        assert!(expired.response.data.is_null());
        assert_eq!(
            vault_custody_export_cancel(begun.lease),
            VaultNativeStatus::InvalidLease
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
            vault_custody_export_begin(ACCOUNT_PAIRING_ENVELOPE_KIND, intent.as_ptr(), intent.len())
        };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let (authorization, (kind, _)) = take_authorization(begun.lease, Instant::now()).unwrap();
        assert_eq!(kind, ExportKind::AccountPairingEnvelope);
        assert_eq!(
            vault_custody_export_cancel(begun.lease),
            VaultNativeStatus::Ok
        );

        let closing = vault_passphrase_context_close_begin();
        assert_eq!(closing.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Pending
        );
        let publication =
            viewing_api::publish_selected_disclosure(authorization.viewing(), |owner, current| {
                assert!(!current);
                assert!(matches!(owner.state, SessionState::Idle));
                Err::<(), _>(VaultNativeStatus::ViewingStale)
            })
            .unwrap();
        assert_eq!(publication, Err(VaultNativeStatus::ViewingStale));
        drop(authorization);
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn full_invalidation_waits_for_base_export_worker_and_preserves_replacement() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let first_intent = [0x71; EXPORT_INTENT_BYTES];
        let first = unsafe {
            vault_custody_export_begin(
                ACCOUNT_EXPORT_KIND,
                first_intent.as_ptr(),
                first_intent.len(),
            )
        };
        let (authorization, _) = take_authorization(first.lease, Instant::now()).unwrap();
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Pending);
        assert_eq!(
            vault_viewing_status(),
            VaultNativeStatus::ViewingUnavailable
        );
        assert_eq!(
            vault_custody_export_cancel(first.lease),
            VaultNativeStatus::InvalidLease
        );
        drop(authorization);
        assert_eq!(vault_viewing_invalidate(), VaultNativeStatus::Ok);

        crate::install_viewing_for_test(payload.as_slice());
        let replacement_intent = [0x72; EXPORT_INTENT_BYTES];
        let replacement = unsafe {
            vault_custody_export_begin(
                ACCOUNT_EXPORT_KIND,
                replacement_intent.as_ptr(),
                replacement_intent.len(),
            )
        };
        assert_eq!(replacement.status, VaultNativeStatus::Ok);
        assert_ne!(replacement.lease.bytes, first.lease.bytes);
        assert_eq!(
            vault_custody_export_cancel(first.lease),
            VaultNativeStatus::InvalidLease
        );
        assert_eq!(
            vault_custody_export_cancel(replacement.lease),
            VaultNativeStatus::Ok
        );
    }
}
