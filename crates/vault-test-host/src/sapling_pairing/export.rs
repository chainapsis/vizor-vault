//! Stage C rehearsal with a fixed public account. This is deliberately not
//! a general signer. No caller supplies a seed, commitment or receiver list.

use super::{Admission, Error, Mode, Pin, Projection, Result};
use crate::fixture::SYNTHETIC_VAULT_SEED;
use qrcode::{EcLevel, QrCode};
use vault_protocol::{
    MAX_FRAGMENT_DATA_BYTES, MAX_UR_FRAGMENT_BYTES, NetworkId, UrMessageType,
    signing_limits::MAX_SIDE,
};
use vault_store::native_vault::VaultDraft;

/// Only aggregate geometry leaves the transport rehearsal.
#[derive(Debug, PartialEq, Eq)]
pub struct Density {
    pub frames: usize,
    pub max_fragment_bytes: usize,
    pub max_side: usize,
}

/// A bounded synthetic candidate, never a product account message.
pub struct SyntheticExport {
    body: Vec<u8>,
}

impl SyntheticExport {
    /// Reconstruct the full local identity on each reveal. Compare the
    /// separately restored selection before requesting either PQ binding.
    pub fn restore(
        network: NetworkId,
        selected: &Pin,
        mode: Mode,
        name: Option<&str>,
    ) -> Result<Self> {
        let mut words = [0; 24];
        words[23] = 102;
        let material = VaultDraft::restore_for_network(&words, network)
            .and_then(|draft| draft.complete_restore())
            .map_err(|_| Error::Source)?;
        let identity = material
            .process_viewing_identity()
            .map_err(|_| Error::Source)?;
        let source = identity.account_export().map_err(|_| Error::Source)?;
        let local = Projection::from_local(&source)?;
        let pin = local.pin()?;
        if pin.network != selected.network || pin.id != selected.id {
            return Err(Error::Identity);
        }
        if pin.fingerprint != selected.fingerprint {
            return Err(Error::Origin);
        }
        // Validate presentation bounds before any reissue.
        let plain = local.encode(name, None)?;
        let body = match mode {
            Mode::Plain => plain,
            Mode::Quantum => {
                // Compare with the current material-backed receiver set.
                // The original signature must never enter the new profile.
                let current = material
                    .pq_account_keys(None, &identity)
                    .map_err(|_| Error::Source)?;
                let account = vault_core::bonsai::PqAccount {
                    account_index: source.checked_index().map_err(|_| Error::Source)?,
                    network,
                    commitment: pin.id,
                    seed_fingerprint: pin.fingerprint,
                    transparent_account: *local.profile().transparent(),
                    orchard_viewing_key: *local.profile().orchard(),
                };
                let reissued = vault_core::bonsai::account_keys(&SYNTHETIC_VAULT_SEED, &account)
                    .map_err(|_| Error::Binding)?;
                if current.public_keys() != reissued.public_keys() {
                    return Err(Error::Binding);
                }
                local.encode(name, Some(&reissued))?
            }
        };
        Admission::verify(&body, selected, mode)?;
        Ok(Self { body })
    }

    pub fn body(&self) -> &[u8] {
        &self.body
    }

    /// Mirror the three account display densities without registering a
    /// transport type. Only locally generated fragments enter this decoder.
    pub fn measure(&self) -> Result<[Density; 3]> {
        Ok([self.cycle(2)?, self.cycle(4)?, self.cycle(8)?])
    }

    fn cycle(&self, frames: usize) -> Result<Density> {
        // Same length and QR character class as the product label. Never
        // emit a synthetic candidate under the product account namespace.
        const LABEL: &str = "vv-fixture";
        let piece = self.body.len().div_ceil(frames);
        if LABEL.len() != UrMessageType::Account.as_str().len()
            || piece == 0
            || piece > MAX_FRAGMENT_DATA_BYTES
        {
            return Err(Error::Limit);
        }
        let mut encoder = ur::Encoder::new(&self.body, piece, LABEL).map_err(|_| Error::Format)?;
        if encoder.fragment_count() != frames {
            return Err(Error::Limit);
        }
        let mut decoder = ur::Decoder::default();
        let mut density = Density {
            frames,
            max_fragment_bytes: 0,
            max_side: 0,
        };
        for index in 0..frames {
            let part = encoder.next_part().map_err(|_| Error::Format)?;
            if part.len() > MAX_UR_FRAGMENT_BYTES {
                return Err(Error::Limit);
            }
            let qr = QrCode::with_error_correction_level(part.to_ascii_uppercase(), EcLevel::M)
                .map_err(|_| Error::Limit)?;
            if qr.width() > MAX_SIDE {
                return Err(Error::Limit);
            }
            density.max_fragment_bytes = density.max_fragment_bytes.max(part.len());
            density.max_side = density.max_side.max(qr.width());
            decoder.receive(&part).map_err(|_| Error::Format)?;
            if decoder.complete() != (index + 1 == frames) {
                return Err(Error::Format);
            }
        }
        if decoder.message().map_err(|_| Error::Format)?.as_deref() != Some(self.body()) {
            return Err(Error::Format);
        }
        Ok(density)
    }
}
