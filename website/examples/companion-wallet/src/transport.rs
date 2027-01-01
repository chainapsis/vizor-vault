//! Show a request as a repeating cycle of QR frames.

use vizor_vault_protocol::{QrFrameEncoder, signing_round::SigningRoundRequest};
use zeroize::Zeroizing;

use crate::Error;

// ANCHOR: frame_cycle
/// An endless animation: every original frame, then every repair frame.
pub struct FrameCycle {
    encoder: QrFrameEncoder,
    next: u32,
}

impl FrameCycle {
    pub fn for_request(request: &SigningRoundRequest, bytes_per_qr: usize) -> Result<Self, Error> {
        let encoder = QrFrameEncoder::for_signing_round_request(request, bytes_per_qr)?;
        Ok(Self { encoder, next: 1 })
    }

    /// Shows smaller QR codes without starting a new scan session.
    pub fn with_smaller_codes(self) -> Result<Self, Error> {
        let encoder = self.encoder.with_packing(1)?;
        Ok(Self { encoder, next: 1 })
    }

    /// Frames in one full cycle. A single frame needs no repair frame.
    pub fn len(&self) -> u32 {
        match self.encoder.fragment_count() as u32 {
            1 => 1,
            originals => originals * 2,
        }
    }

    pub fn is_empty(&self) -> bool {
        false
    }

    /// The exact bytes of the next QR code. Sequence numbers start at 1.
    pub fn next_frame(&mut self) -> Result<Zeroizing<Vec<u8>>, Error> {
        let frame = self.encoder.frame_with_sequence(self.next)?;
        self.next = self.next % self.len() + 1;
        Ok(frame)
    }
}
// ANCHOR_END: frame_cycle
