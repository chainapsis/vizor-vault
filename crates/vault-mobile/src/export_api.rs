//! Selected-context account export authority.

use super::*;
#[cfg(test)]
use vault_store::native_vault::VaultMaterial;

const EXPORT_INTENT_BYTES: usize = 32;
const ACCOUNT_EXPORT_KIND: u32 = 1;
const RECEIVE_ADDRESS_EXPORT_KIND: u32 = 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum ExportKind {
    Account,
    ReceiveAddress,
}

impl TryFrom<u32> for ExportKind {
    type Error = VaultNativeStatus;

    fn try_from(value: u32) -> Result<Self, Self::Error> {
        match value {
            ACCOUNT_EXPORT_KIND => Ok(Self::Account),
            RECEIVE_ADDRESS_EXPORT_KIND => Ok(Self::ReceiveAddress),
            _ => Err(VaultNativeStatus::InvalidInput),
        }
    }
}

pub(super) struct ExportAuthorizingSession {
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    lifetime: qr_lifetime::QrLifetime,
    kind: ExportKind,
    intent: Zeroizing<[u8; EXPORT_INTENT_BYTES]>,
    viewing: viewing_api::SelectedDisclosureClaim,
    credential_verified: bool,
}

pub(super) struct ExportingSession {
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    lifetime: qr_lifetime::QrLifetime,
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
        if !owner.is_idle() || vault_api::has_draft(now) {
            return Err(VaultNativeStatus::Pending);
        }
        let lease = random_handle().map_err(|_| VaultNativeStatus::Unavailable)?;
        owner.state = SessionState::ExportAuthorizing(ExportAuthorizingSession {
            lease: Zeroizing::new(lease),
            lifetime,
            kind,
            intent: Zeroizing::new(intent),
            viewing,
            credential_verified: false,
        });
        Ok(VaultNativeToken { bytes: lease })
    })?
}

/// A verification-only claim for the exact already-admitted account export.
/// It contains no credential, secret-read grant or spending authorization.
pub(crate) struct AccountRevealAuthorization {
    lease: Zeroizing<[u8; HANDLE_BYTES]>,
    intent: Zeroizing<[u8; EXPORT_INTENT_BYTES]>,
    generation: u64,
    deadline: Instant,
}

impl AccountRevealAuthorization {
    pub(crate) fn deadline(&self) -> Instant {
        self.deadline
    }
}

pub(crate) fn capture_account_authorization(
    lease: &[u8],
) -> Result<AccountRevealAuthorization, VaultNativeStatus> {
    viewing_api::begin_selected_disclosure(|owner, current| {
        let SessionState::ExportAuthorizing(value) = &owner.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if value.kind != ExportKind::Account
            || value.credential_verified
            || lease != value.lease.as_slice()
            || value.viewing.generation() != current.generation()
            || !std::ptr::eq(value.viewing.identity(), current.identity())
        {
            return Err(VaultNativeStatus::InvalidLease);
        }
        if value.lifetime.is_expired() {
            return Err(VaultNativeStatus::Expired);
        }
        Ok(AccountRevealAuthorization {
            lease: Zeroizing::new(*value.lease),
            intent: Zeroizing::new(*value.intent),
            generation: value.viewing.generation(),
            deadline: value.lifetime.bounded_action_deadline(SESSION_TIMEOUT)?,
        })
    })?
}

pub(crate) fn authorize_account(
    authorization: AccountRevealAuthorization,
) -> Result<(), VaultNativeStatus> {
    viewing_api::begin_selected_disclosure(|owner, current| {
        let SessionState::ExportAuthorizing(value) = &mut owner.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if value.kind != ExportKind::Account
            || value.credential_verified
            || *value.lease != *authorization.lease
            || *value.intent != *authorization.intent
            || value.viewing.generation() != authorization.generation
            || value.viewing.generation() != current.generation()
            || !std::ptr::eq(value.viewing.identity(), current.identity())
        {
            return Err(VaultNativeStatus::InvalidLease);
        }
        if Instant::now() >= authorization.deadline || value.lifetime.is_expired() {
            return Err(VaultNativeStatus::Expired);
        }
        value.credential_verified = true;
        Ok(())
    })?
}

#[cfg(test)]
pub(crate) fn authorize_account_for_test(lease: VaultNativeToken) {
    // Metadata/QR fixture helpers do not exercise credential admission. The
    // wallet API tests separately use the real durable verification protocol.
    authorize_account(capture_account_authorization(&lease.bytes).unwrap()).unwrap();
}

fn take_authorization(
    lease: VaultNativeToken,
    now: Instant,
) -> Result<(viewing_api::SelectedExportClaim, ExportKind), VaultNativeStatus> {
    viewing_api::take_selected_export_viewing(|owner| {
        if is_expired(&owner.state, now) {
            owner.state = SessionState::Idle;
            return Err(VaultNativeStatus::Expired);
        }
        let SessionState::ExportAuthorizing(value) = &owner.state else {
            return Err(VaultNativeStatus::InvalidLease);
        };
        if *value.lease != lease.bytes
            || (value.kind == ExportKind::Account && !value.credential_verified)
        {
            return Err(VaultNativeStatus::InvalidLease);
        }
        let SessionState::ExportAuthorizing(value) =
            std::mem::replace(&mut owner.state, SessionState::Idle)
        else {
            unreachable!("export authorizing state was checked above")
        };
        let generation = value.viewing.generation();
        let kind = value.kind;
        let authorization = value.viewing;
        owner.state = SessionState::Exporting(ExportingSession {
            lease: value.lease,
            lifetime: value.lifetime,
            kind,
            intent: value.intent,
            generation,
        });
        Ok((authorization, kind))
    })
}

fn clear_exact(lease: VaultNativeToken) {
    let _ = native_api::with_owner(|owner| {
        if matches!(active_handle(&owner.state), Some(current) if current == lease.bytes) {
            owner.state = SessionState::Idle;
        }
    });
}

fn prepare_disclosure(
    viewing: &viewing_api::SelectedDisclosureClaim,
    kind: ExportKind,
) -> Result<Vec<u8>, VaultNativeStatus> {
    let identity = viewing.identity();
    match kind {
        ExportKind::Account => {
            let message = ZeroizingExportMessage(Message::AccountExport(
                identity
                    .account_export()
                    .map_err(|_| VaultNativeStatus::BindingMismatch)?
                    .with_wallet_start_height(viewing.wallet_start_height())
                    .map_err(|_| VaultNativeStatus::BindingMismatch)?,
            ));
            message
                .0
                .encode()
                .map_err(|_| VaultNativeStatus::ResponseLimit)
        }
        ExportKind::ReceiveAddress => {
            let account = identity.signing_account().account_context();
            let mut index = [0; 11];
            getrandom::fill(&mut index).map_err(|_| VaultNativeStatus::Unavailable)?;
            if index == [0; 11] {
                return Err(VaultNativeStatus::Unavailable);
            }
            let address = Zeroizing::new(account.orchard_receive_address(index));
            display::receive_address_display(&address, account.network())
                .map_err(|_| VaultNativeStatus::ResponseLimit)
        }
    }
}

struct ZeroizingExportMessage(Message);

impl Drop for ZeroizingExportMessage {
    fn drop(&mut self) {
        if let Message::AccountExport(export) = &mut self.0 {
            export.canonical_ufvk.zeroize();
        }
    }
}

fn finish(lease: VaultNativeToken) -> Result<VaultNativeFinishResult, VaultNativeStatus> {
    let (authorization, kind) = take_authorization(lease, Instant::now())?;
    let encoded = prepare_disclosure(authorization.viewing(), kind).map(Zeroizing::new);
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
/// Kind one returns the canonical account map. Kind two returns a plain
/// Orchard-only address and its matching local QR matrix.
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
    if crate::viewing_api::cleanup_if_poisoned() {
        return VaultNativeStatus::Internal;
    }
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
    if kind == ACCOUNT_EXPORT_KIND {
        authorize_account_for_test(begun.lease);
    }
    vault_custody_export_finish(begun.lease)
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_store::{native_vault::VaultDraft, passphrase::NativePassphrase};

    fn material(last_word: u16) -> VaultMaterial {
        let mut words = Zeroizing::new(vec![0; vault_store::native_vault::WORD_COUNT]);
        words[23] = last_word;
        let draft = VaultDraft::restore_for_network(words.as_slice(), selected_network()).unwrap();

        draft.complete_restore().unwrap()
    }

    fn generated_material() -> VaultMaterial {
        let draft = VaultDraft::generate_for_network(selected_network()).unwrap();
        let words = draft.word_indices().unwrap();

        VaultDraft::restore_for_network(words.as_slice(), selected_network())
            .unwrap()
            .complete_restore()
            .unwrap()
    }

    fn select_wallet_start_with_material(
        material: VaultMaterial,
        origin: vault_store::multi_wallet::SetupOrigin,
        month: Option<&str>,
        start: vault_store::multi_wallet::WalletStart,
    ) {
        use crate::viewing_api::wallet_selection as selection;
        use vault_store::multi_wallet::*;
        let root = RootRecord::generate().unwrap();
        let mut document = VaultDocument::empty(&root).unwrap();
        let clock = Clock {
            boot: [1; 16],
            milliseconds: 0,
        };
        let mut budget = AttemptBudget::fresh(root.store_id(), clock);
        let mut plain = WalletPlaintext::from_material(material, "Public fixture", 0).unwrap();
        plain.set_setup(origin, month).unwrap();
        plain.set_wallet_start(start).unwrap();
        let pin = Passcode::from_digits(b"123456").unwrap();
        let reserved = budget.begin(AttemptKind::Duplicate, clock, &root).unwrap();
        let persisted = reserved.checkpoint().to_vec();
        let mut attempt = budget.acknowledge_reserved(reserved, &persisted).unwrap();
        document.add(&pin, plain, &mut attempt).unwrap();
        budget.complete(attempt, clock).unwrap();
        let write = document.prepare_write(&root).unwrap();
        let stored = write.bytes().to_vec();
        let committed = write.acknowledge(&stored).unwrap();
        let reserved = budget.begin(AttemptKind::Unlock, clock, &root).unwrap();
        let persisted = reserved.checkpoint().to_vec();
        let mut attempt = budget.acknowledge_reserved(reserved, &persisted).unwrap();
        let opened = document.unlock(&pin, &mut attempt).unwrap();
        budget.complete(attempt, clock).unwrap();
        let switch = selection::begin_switch().unwrap();
        assert_eq!(
            selection::commit_switch(switch, opened, &committed),
            VaultNativeStatus::Ok
        );
    }

    fn select_wallet_start(
        origin: vault_store::multi_wallet::SetupOrigin,
        month: Option<&str>,
        start: vault_store::multi_wallet::WalletStart,
    ) {
        select_wallet_start_with_material(material(102), origin, month, start);
    }

    #[test]
    fn selected_wallet_start_is_bound_to_the_actual_account_receipt() {
        use vault_store::multi_wallet::{SetupOrigin::*, WalletStart};
        let _guard = crate::global_c_abi_test_guard();
        for (origin, month, start, expected) in [
            (Created, Some("2026-11"), WalletStart::None, Some(3493200)),
            (
                Restored,
                Some("2026-11"),
                WalletStart::Month(202205),
                Some(1643200),
            ),
            (
                Restored,
                Some("2026-11"),
                WalletStart::Height(419200),
                Some(419200),
            ),
            (Restored, Some("2026-11"), WalletStart::None, None),
            (Unknown, None, WalletStart::None, None),
        ] {
            select_wallet_start(origin, month, start);
            let Message::AccountExport(base) = decode(ACCOUNT_EXPORT_KIND) else {
                panic!("account")
            };
            assert_eq!(base.wallet_start_height, expected);
            let bytes = Message::AccountExport(base).encode().unwrap();
            let display = crate::display::account_display(&hex::encode(&bytes)).unwrap();
            let receipt: serde_json::Value = serde_json::from_slice(&display).unwrap();
            assert_eq!(receipt["walletStartHeight"], serde_json::json!(expected));
            assert_eq!(receipt["protocolVersion"], 2);
            assert_eq!(receipt["frames"].as_array().unwrap().len(), 2);
            assert_eq!(receipt["coarserFrames"][0].as_array().unwrap().len(), 4);
            assert_eq!(receipt["coarserFrames"][1].as_array().unwrap().len(), 8);
            let payload = material(102).protected_payload().unwrap();
            open_hidden(
                payload.as_slice(),
                b"public hidden fixture",
                b"public hidden fixture",
            );
            let Message::AccountExport(hidden) = decode(ACCOUNT_EXPORT_KIND) else {
                panic!("account")
            };
            assert_eq!(hidden.wallet_start_height, None);
            assert_eq!(
                crate::viewing_api::wallet_selection::lock(),
                VaultNativeStatus::Ok
            );
        }
    }

    #[test]
    fn wallet_start_never_leaks_to_testnet_hidden_or_a_retired_selection() {
        use crate::viewing_api::wallet_selection as selection;
        use vault_store::multi_wallet::{SetupOrigin::*, WalletStart};
        let _guard = crate::global_c_abi_test_guard();
        for (origin, month, start) in [
            (Created, Some("2026-11"), WalletStart::None),
            (Restored, Some("2026-11"), WalletStart::Month(202205)),
            (Restored, Some("2026-11"), WalletStart::Height(u32::MAX)),
            (Restored, Some("2026-11"), WalletStart::None),
            (Unknown, None, WalletStart::None),
        ] {
            select_wallet_start(origin, month, start);
            let payload = material(102).protected_payload().unwrap();
            if selected_network() != NetworkId::Testnet {
                let generation = [1u8; 32];
                // SAFETY: All fixture buffers remain live for each bounded call.
                assert_eq!(
                    unsafe { crate::vault_network_bind_current(generation.as_ptr(), 32) },
                    VaultNativeStatus::Ok
                );
                let switch = crate::network_api::begin_with_verified_fixture(2, &generation);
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
            assert_eq!(selected_network(), NetworkId::Testnet);
            let Message::AccountExport(account) = decode(1) else {
                panic!("account")
            };
            assert_eq!(account.wallet_start_height, None);
            let session = selection::session().unwrap();
            assert_eq!(selection::wallet_start_preview(&session).unwrap(), None);
            // Product custody remains a Mainnet record after selecting Testnet.
            let mut words = [0u16; vault_store::native_vault::WORD_COUNT];
            words[23] = 102;
            let payload = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet)
                .unwrap()
                .complete_restore()
                .unwrap()
                .protected_payload()
                .unwrap();
            open_hidden(
                payload.as_slice(),
                b"public hidden fixture",
                b"public hidden fixture",
            );
            let Message::AccountExport(account) = decode(1) else {
                panic!("hidden")
            };
            assert_eq!(account.wallet_start_height, None);
            assert!(selection::wallet_start_preview(&session).is_err());
            assert_eq!(selection::lock(), VaultNativeStatus::Ok);
        }
    }

    #[test]
    fn captured_wallet_start_does_not_survive_selection_retirement() {
        use vault_store::multi_wallet::{SetupOrigin, WalletStart};
        let _guard = crate::global_c_abi_test_guard();
        select_wallet_start(
            SetupOrigin::Restored,
            Some("2026-11"),
            WalletStart::Height(419200),
        );
        let intent = [0x71; 32];
        // SAFETY: This immutable public intent remains readable for the call.
        let started = unsafe { vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
        assert_eq!(started.status, VaultNativeStatus::Ok);
        assert_eq!(
            crate::viewing_api::wallet_selection::lock(),
            VaultNativeStatus::Ok
        );
        let late = vault_custody_export_finish(started.lease);
        assert_ne!(late.status, VaultNativeStatus::Ok);
        assert!(late.response.data.is_null());
    }

    #[test]
    fn wallet_switch_without_lock_uses_only_the_new_wallet_start() {
        use vault_store::multi_wallet::{SetupOrigin, WalletStart};
        let _guard = crate::global_c_abi_test_guard();
        select_wallet_start(
            SetupOrigin::Restored,
            Some("2026-11"),
            WalletStart::Height(419200),
        );
        let Message::AccountExport(first) = decode(ACCOUNT_EXPORT_KIND) else {
            panic!("first account")
        };
        assert_eq!(first.wallet_start_height, Some(419200));

        select_wallet_start_with_material(
            generated_material(),
            SetupOrigin::Restored,
            Some("2026-11"),
            WalletStart::Month(202205),
        );
        let Message::AccountExport(second) = decode(ACCOUNT_EXPORT_KIND) else {
            panic!("second account")
        };
        assert_ne!(second.account_commitment, first.account_commitment);
        assert_eq!(second.wallet_start_height, Some(1643200));
    }

    #[test]
    fn export_lease_blocks_hidden_open_and_restores_the_same_base_after_close() {
        use vault_store::multi_wallet::{SetupOrigin, WalletStart};
        let _guard = crate::global_c_abi_test_guard();
        select_wallet_start(
            SetupOrigin::Restored,
            Some("2026-11"),
            WalletStart::Height(419200),
        );
        let intent = [0x72; EXPORT_INTENT_BYTES];
        // SAFETY: This immutable public intent remains readable for the call.
        let started = unsafe {
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
        };
        assert_eq!(started.status, VaultNativeStatus::Ok);

        let hidden = vault_passphrase_context_begin();
        assert_eq!(hidden.status, VaultNativeStatus::Pending);
        authorize_account_for_test(started.lease);
        let bytes = copied(vault_custody_export_finish(started.lease));
        let Message::AccountExport(base) =
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), bytes.as_slice()).unwrap()
        else {
            panic!("base account")
        };
        assert_eq!(base.wallet_start_height, Some(419200));

        // The pending open was not admitted while export owned the base. Once
        // it drains, exercise a real hidden open/close and reject lease reuse.
        let payload = material(102).protected_payload().unwrap();
        open_hidden(payload.as_slice(), b"public fixture", b"public fixture");
        let Message::AccountExport(hidden) = decode(ACCOUNT_EXPORT_KIND) else {
            panic!("hidden account")
        };
        assert_eq!(hidden.wallet_start_height, None);
        let late = vault_custody_export_finish(started.lease);
        assert_ne!(late.status, VaultNativeStatus::Ok);
        assert!(late.response.data.is_null());
        let closing = vault_passphrase_context_close_begin();
        assert_eq!(closing.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Ok
        );
        let Message::AccountExport(restored_base) = decode(ACCOUNT_EXPORT_KIND) else {
            panic!("restored base account")
        };
        assert_eq!(restored_base.wallet_start_height, Some(419200));
    }

    #[test]
    fn wallet_start_height_is_omitted_for_an_injected_identity_mismatch() {
        use vault_store::multi_wallet::{SetupOrigin, WalletStart};
        let _guard = crate::global_c_abi_test_guard();
        select_wallet_start(
            SetupOrigin::Restored,
            Some("2026-11"),
            WalletStart::Height(419200),
        );
        let foreign_identity = std::sync::Arc::new(
            generated_material()
                .into_process_viewing_identity()
                .unwrap(),
        );
        crate::viewing_api::inject_wallet_identity_for_test(foreign_identity);

        let Message::AccountExport(account) = decode(ACCOUNT_EXPORT_KIND) else {
            panic!("account")
        };
        assert_eq!(account.wallet_start_height, None);
    }

    #[test]
    fn selected_wallet_rejects_a_foreign_legacy_viewing_install() {
        use vault_store::multi_wallet::{SetupOrigin, WalletStart};
        let _guard = crate::global_c_abi_test_guard();
        select_wallet_start(
            SetupOrigin::Restored,
            Some("2026-11"),
            WalletStart::Height(419200),
        );
        let foreign = generated_material().protected_payload().unwrap();
        let install = vault_viewing_install_begin();
        assert_eq!(install.status, VaultNativeStatus::Ok);
        assert_eq!(
            // SAFETY: The immutable fixture payload remains readable for this call.
            unsafe {
                crate::vault_custody_viewing_install_prepare(
                    install.install,
                    foreign.as_ptr(),
                    foreign.len(),
                )
            },
            VaultNativeStatus::BindingMismatch
        );
        assert_eq!(
            vault_viewing_install_cancel(install.install),
            VaultNativeStatus::ViewingStale
        );
        let replacement = vault_viewing_install_begin();
        assert_eq!(replacement.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_viewing_install_cancel(replacement.install),
            VaultNativeStatus::Ok
        );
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
        Message::decode_for_ur_type(
            UrMessageType::Account.as_str(),
            copied(export_for_test(kind)).as_slice(),
        )
        .unwrap()
    }

    #[test]
    fn receive_disclosure_uses_the_selected_viewing_context_and_plain_qr() {
        let _guard = crate::global_c_abi_test_guard();
        use vault_store::multi_wallet::{SetupOrigin, WalletStart};
        let network = selected_network();
        assert_ne!(
            export_for_test(RECEIVE_ADDRESS_EXPORT_KIND).status,
            VaultNativeStatus::Ok
        );
        select_wallet_start(SetupOrigin::Restored, None, WalletStart::None);
        let selected = viewing_api::snapshot().unwrap();
        let account = selected.identity.signing_account().account_context();
        let mut addresses = Vec::new();
        for _ in 0..2 {
            let display: serde_json::Value =
                serde_json::from_slice(&copied(export_for_test(RECEIVE_ADDRESS_EXPORT_KIND)))
                    .unwrap();
            assert_eq!(display["kind"], "receiveAddress");
            assert_eq!(
                display["network"],
                if network == NetworkId::Mainnet {
                    "mainnet"
                } else {
                    "testnet"
                }
            );
            let address = display["address"].as_str().unwrap();
            let owner =
                vault_core::address_check::verify_address(account, address, |_| true).unwrap();
            assert_eq!(
                owner.verdict(),
                vault_core::address_check::AddressVerdict::OwnedReceive
            );
            assert_ne!(address, account.orchard_receive_address([0; 11]));
            let matrix = &display["frame"];
            let expected =
                qrcode::QrCode::with_error_correction_level(address.as_bytes(), qrcode::EcLevel::M)
                    .unwrap();
            assert_eq!(matrix["size"], expected.width());
            let modules: String = expected
                .into_colors()
                .into_iter()
                .map(|color| {
                    if color == qrcode::Color::Dark {
                        '1'
                    } else {
                        '0'
                    }
                })
                .collect();
            assert_eq!(matrix["modules"], modules);
            addresses.push(address.to_owned());
        }
        assert_ne!(addresses[0], addresses[1]);
        assert_eq!(
            vault_core::address_check::verify_address(account, &addresses[0], |_| true)
                .unwrap()
                .verdict(),
            vault_core::address_check::AddressVerdict::OwnedReceive
        );
        assert_eq!(viewing_api::wallet_selection::lock(), VaultNativeStatus::Ok);
        assert_ne!(
            export_for_test(RECEIVE_ADDRESS_EXPORT_KIND).status,
            VaultNativeStatus::Ok
        );
    }

    #[test]
    fn selected_base_and_nfkd_hidden_export_the_current_account() {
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

        let context = open_hidden(payload.as_slice(), "Café".as_bytes(), b"Cafe\xcc\x81");
        let passphrase = NativePassphrase::from_utf8("Café".as_bytes().to_vec().into()).unwrap();
        let expected = vault.account_export_with_passphrase(&passphrase).unwrap();
        let Message::AccountExport(hidden) = decode(ACCOUNT_EXPORT_KIND) else {
            panic!("hidden kind 1 account export")
        };

        assert_eq!(hidden.account_commitment, expected.account_commitment);
        assert_eq!(hidden.canonical_ufvk, expected.canonical_ufvk);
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
        let unsupported = unsafe { vault_custody_export_begin(6, intent.as_ptr(), intent.len()) };
        assert_eq!(unsupported.status, VaultNativeStatus::InvalidInput);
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
    fn account_verification_cannot_follow_cancelled_or_hidden_successor_owner() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        open_hidden(payload.as_slice(), b"first hidden", b"first hidden");
        let intent = [0x64; EXPORT_INTENT_BYTES];
        // SAFETY: The fixed public intent is readable for these synchronous calls.
        let first = unsafe {
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
        };
        let proof = capture_account_authorization(&first.lease.bytes).unwrap();
        assert_eq!(
            vault_custody_export_cancel(first.lease),
            VaultNativeStatus::Ok
        );
        let closing = vault_passphrase_context_close_begin();
        assert_eq!(closing.status, VaultNativeStatus::Ok);
        assert_eq!(
            vault_passphrase_context_close_commit(closing.close),
            VaultNativeStatus::Ok
        );
        open_hidden(payload.as_slice(), b"second hidden", b"second hidden");
        // SAFETY: The same fixed public intent remains readable for this call.
        let second = unsafe {
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
        };
        assert_eq!(second.status, VaultNativeStatus::Ok);
        assert_eq!(
            authorize_account(proof),
            Err(VaultNativeStatus::InvalidLease)
        );
        assert_eq!(
            vault_custody_export_finish(second.lease).status,
            VaultNativeStatus::InvalidLease
        );
        authorize_account_for_test(second.lease);
        let bytes = copied(vault_custody_export_finish(second.lease));
        assert!(!bytes.is_empty());
    }

    #[test]
    fn account_verification_keeps_original_lifetime_and_rejects_late_publication() {
        let _guard = crate::global_c_abi_test_guard();
        let payload = material(102).protected_payload().unwrap();
        crate::install_viewing_for_test(payload.as_slice());
        let intent = [0x65; EXPORT_INTENT_BYTES];
        // SAFETY: The fixed public intent is readable for this call.
        let begun = unsafe {
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
        };
        let deadline = Instant::now() + Duration::from_secs(10);
        native_api::with_owner(|owner| {
            let SessionState::ExportAuthorizing(value) = &mut owner.state else {
                panic!("pending export")
            };
            value.lifetime.set_deadline_for_test(deadline);
        })
        .unwrap();
        let mut proof = capture_account_authorization(&begun.lease.bytes).unwrap();
        assert_eq!(proof.deadline(), deadline);
        proof.deadline = Instant::now() - Duration::from_secs(1);
        assert_eq!(authorize_account(proof), Err(VaultNativeStatus::Expired));
        assert_eq!(
            vault_custody_export_finish(begun.lease).status,
            VaultNativeStatus::InvalidLease
        );
        let proof = capture_account_authorization(&begun.lease.bytes).unwrap();
        authorize_account(proof).unwrap();
        native_api::with_owner(|owner| {
            let SessionState::ExportAuthorizing(value) = &mut owner.state else {
                panic!("pending export")
            };
            assert_eq!(value.lifetime.deadline(), Some(deadline));
            value.lifetime.set_deadline_for_test(Instant::now());
        })
        .unwrap();
        assert_eq!(
            vault_custody_export_finish(begun.lease).status,
            VaultNativeStatus::Expired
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
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
        };
        authorize_account_for_test(begun.lease);
        let bytes = copied(vault_custody_export_finish(begun.lease));
        assert!(matches!(
            Message::decode_for_ur_type(UrMessageType::Account.as_str(), &bytes).unwrap(),
            Message::AccountExport(_)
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
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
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
        let begun = unsafe { vault_custody_export_begin(1, intent.as_ptr(), intent.len()) };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        let before = crate::network_api::vault_network_state();
        let target = if before.network == 1 { 2 } else { 1 };
        let rejected = unsafe {
            crate::network_api::vault_network_switch_begin(
                target,
                [1u8; 32].as_ptr(),
                32,
                std::ptr::null(),
                0,
            )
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
            vault_custody_export_begin(ACCOUNT_EXPORT_KIND, intent.as_ptr(), intent.len())
        };
        assert_eq!(begun.status, VaultNativeStatus::Ok);
        authorize_account_for_test(begun.lease);
        let (authorization, kind) = take_authorization(begun.lease, Instant::now()).unwrap();
        assert_eq!(kind, ExportKind::Account);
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
        authorize_account_for_test(first.lease);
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
