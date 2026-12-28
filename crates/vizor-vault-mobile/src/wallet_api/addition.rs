use super::*;
use vizor_vault_store::multi_wallet::WalletPlaintext;

pub(super) fn addition_entry(command: u32, f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    if f.iter().any(|field| !field.is_empty()) {
        return Err(MultiWalletError::InvalidInput);
    }
    let (epoch, _worker) = {
        let mut gate = gate()?;
        if gate.busy
            || gate.entry.is_some()
            || gate.change.is_some()
            || gate.addition.is_some()
            || gate.read.is_some()
        {
            return Err(MultiWalletError::StaleSelection);
        }
        let worker = Worker::begin();
        gate.busy = true;
        (gate.epoch, worker)
    };
    let result = if command == 17 {
        selection::begin_addition().map(|ready| (ready, Vec::new()))
    } else {
        selection::claim_addition().map(|epoch| (true, epoch.to_be_bytes().to_vec()))
    };
    clear_claim(epoch);
    match result {
        Ok((ready, attempt)) => Ok(response(
            if ready { OK } else { PENDING },
            0,
            &EMPTY_TOKEN,
            &[],
            &[],
            &attempt,
        )),
        Err(VaultNativeStatus::Internal) => Err(MultiWalletError::InvalidDocument),
        Err(_) => Err(MultiWalletError::StaleSelection),
    }
}

pub(super) fn renew_addition(f: [&[u8]; 8]) -> Result<Vec<u8>, MultiWalletError> {
    let attempt = u64::from_be_bytes(
        f[6].try_into()
            .map_err(|_| MultiWalletError::InvalidInput)?,
    );
    if f.iter()
        .enumerate()
        .any(|(i, value)| i != 6 && !value.is_empty())
    {
        return Err(MultiWalletError::InvalidInput);
    }
    let (epoch, _worker) = {
        let mut gate = gate()?;
        if gate.busy
            || gate.entry.is_some()
            || gate.change.is_some()
            || gate.addition.is_some()
            || gate.read.is_some()
            || workers_pending()
        {
            return Err(MultiWalletError::AttemptInProgress);
        }
        gate.busy = true;
        (gate.epoch, Worker::begin())
    };
    let result = (|| {
        if crate::vault_api::has_draft(Instant::now()) {
            return Err(MultiWalletError::AttemptInProgress);
        }
        let document = match crate::storage::with_wallet(|files| files.document_required()) {
            Ok(document) => document,
            Err(_) => {
                selection::renew_addition_setup(attempt, false)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                return Err(MultiWalletError::InvalidDocument);
            }
        };
        let capacity = match VaultDocument::capacity_reached_hint(&document[..]) {
            Ok(full) => !full,
            Err(_) => {
                selection::renew_addition_setup(attempt, false)
                    .map_err(|_| MultiWalletError::StaleSelection)?;
                return Err(MultiWalletError::InvalidDocument);
            }
        };
        selection::renew_addition_setup(attempt, capacity).map_err(|status| match status {
            VaultNativeStatus::Pending => MultiWalletError::AttemptInProgress,
            _ => MultiWalletError::StaleSelection,
        })?;
        if !capacity {
            return Err(MultiWalletError::Full);
        }
        Ok(response(OK, 0, &EMPTY_TOKEN, &[], &[], &[]))
    })();
    clear_claim(epoch);
    result
}

pub(super) fn finish_addition(
    f: [&[u8]; 8],
    draft: Option<Box<VaultNativeToken>>,
) -> Result<Vec<u8>, MultiWalletError> {
    let _worker = Worker::begin();
    let (epoch, handle, mut auth) = {
        let mut gate = gate()?;
        if gate.busy || gate.entry.is_some() {
            return Err(MultiWalletError::AttemptInProgress);
        }
        if !gate
            .addition
            .as_ref()
            .is_some_and(|(token, _)| f[6] == token.bytes)
        {
            return Err(MultiWalletError::StaleSelection);
        }
        let (handle, auth) = gate
            .addition
            .take()
            .ok_or(MultiWalletError::StaleSelection)?;
        gate.busy = true;
        gate.entry_deadline = Some(
            auth.deadline
                .unwrap_or_else(|| Instant::now() + SESSION_TIMEOUT),
        );
        (gate.epoch, handle, auth)
    };
    let result = (|| {
        if auth
            .deadline
            .is_some_and(|deadline| deadline <= Instant::now())
            || (auth.deadline.is_none() && draft.is_none())
            || (!f[2].is_empty() && &auth.counter[..] != f[2])
            || !selection::setup_is_current(&auth.ticket)
        {
            return Err(MultiWalletError::StaleSelection);
        }
        let (disk_document, disk_counter) =
            crate::storage::with_wallet(|files| Ok((files.document_required()?, files.counter()?)))
                .map_err(|_| MultiWalletError::StaleSelection)?;
        if &disk_document[..] != auth.document.as_slice()
            || !counter_matches_staged(
                disk_counter.as_ref().map(|value| &value[..]),
                auth.original_counter.as_ref().map(|value| &value[..]),
                auth.counter_written,
                &auth.counter,
            )
        {
            return Err(MultiWalletError::StaleSelection);
        }
        let root = RootRecord::from_protected_record(f[0])?;
        let mut document = VaultDocument::open(&root, &disk_document[..])?;
        let material =
            vizor_vault_store::native_vault::VerifiedVaultCustody::from_protected_payload(f[4])
                .map_err(|_| MultiWalletError::InvalidDocument)?
                .derive_network_material(NetworkId::Mainnet);
        let (name, avatar) = random_vault_presentation()?;
        let mut plaintext = WalletPlaintext::from_material(material, &name, avatar)?;
        if !f[7].is_empty() {
            let (origin, month) = setup_metadata(f[7])?;
            plaintext.set_setup(origin, Some(month))?;
        }
        if let Some(token) = &draft {
            crate::vault_api::wallet_storage_is_current(token)
                .map_err(|_| MultiWalletError::StaleSelection)?;
        }
        let opened = document.finish_add(&mut auth.prepared, plaintext)?;
        let ticket = auth.ticket;
        let write = document.prepare_write(&root)?;
        let bytes = Zeroizing::new(write.bytes().to_vec());
        publish_prepared(
            epoch,
            handle,
            Prepared {
                remaining_delay_ms: 0,
                cleared_failures: 0,
                original_document: disk_document,
                original_counter: auth.original_counter,
                counter_written: auth.counter_written,
                document: bytes,
                counter: auth.counter,
                publication: Publication::Open(
                    ticket,
                    opened,
                    Proof {
                        draft,
                        pending: Some(write),
                        committed: None,
                    },
                ),
                receipt: None,
                session_fence: None,
                retired_log_wallet: None,
            },
        )
    })();
    if result.is_err() {
        clear_claim(epoch);
    }
    result
}
