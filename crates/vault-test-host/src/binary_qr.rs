//! Independent QR Byte Mode rendering and systematic-frame builder for
//! synthetic boundary tests. Only the test host can bypass product limits.
use anyhow::{Result, bail, ensure};
use crc::{CRC_32_ISO_HDLC, Crc};
use qrcode::{EcLevel, QrCode, Version, bits::Bits};
use vault_protocol::{UrFragmentEncoder, qr_frame_bytes, qr_frame_text};

const CRC: Crc<u32> = Crc::<u32>::new(&CRC_32_ISO_HDLC);

pub fn render(frame: &str) -> Result<QrCode> {
    let wire = qr_frame_bytes(frame)?;
    for version in 1..=40 {
        let mut bits = Bits::new(Version::Normal(version));
        let header = if version < 10 { 12 } else { 20 };
        if header + wire.len() * 8 <= bits.max_len(EcLevel::M)? {
            bits.push_byte_data(&wire)?;
            bits.push_terminator(EcLevel::M)?;
            return Ok(QrCode::with_bits(bits, EcLevel::M)?);
        }
    }
    bail!("QR frame exceeds level M")
}

fn read(field: u8, raw: &mut &[u8]) -> Result<usize> {
    ensure!(raw.first() == Some(&field), "unexpected QR field");
    *raw = &raw[1..];
    let mut n = 0;
    for shift in (0..32).step_by(7) {
        let Some((&byte, rest)) = raw.split_first() else {
            bail!("truncated field")
        };
        *raw = rest;
        n |= ((byte & 127) as usize) << shift;
        if byte < 128 {
            return Ok(n);
        }
    }
    bail!("oversized field")
}

pub(crate) fn body(mut encoder: UrFragmentEncoder) -> Result<Vec<u8>> {
    let frames = (0..encoder.fragment_count())
        .map(|_| encoder.next_fragment())
        .collect::<Result<Vec<_>, _>>()?;
    reconstruct(&frames)
}

pub(crate) fn reconstruct(frames: &[String]) -> Result<Vec<u8>> {
    let mut body = Vec::new();
    let mut meta = None;
    for (i, text) in frames.iter().enumerate() {
        let frame = qr_frame_bytes(text)?;
        ensure!(
            frame.len() > 16
                && frame[frame.len() - 5] == 69
                && CRC.checksum(&frame[..frame.len() - 5]).to_le_bytes()
                    == frame[frame.len() - 4..]
        );
        let mut raw = &frame[..frame.len() - 5];
        ensure!(read(8, &mut raw)? == 1);
        let kind = read(16, &mut raw)?;
        let len = read(24, &mut raw)?;
        ensure!(raw.len() >= 5 && raw[0] == 37);
        let checksum = u32::from_le_bytes(raw[1..5].try_into()?);
        raw = &raw[5..];
        let k = read(40, &mut raw)?;
        ensure!(k > 0 && k.is_multiple_of(frames.len()));
        ensure!(read(48, &mut raw)? == i * (k / frames.len()));
        let size = read(58, &mut raw)?;
        ensure!(size == raw.len() && size == len.div_ceil(k * 2) * 2 * (k / frames.len()));
        ensure!(*meta.get_or_insert((kind, len, checksum, k)) == (kind, len, checksum, k));
        body.extend_from_slice(raw);
    }
    let Some((_, len, checksum, _)) = meta else {
        bail!("no frames")
    };
    ensure!(body[len..].iter().all(|b| *b == 0));
    body.truncate(len);
    ensure!(CRC.checksum(&body) == checksum);
    Ok(body)
}

pub(crate) fn varint(out: &mut Vec<u8>, mut n: usize) {
    while n >= 128 {
        out.push(n as u8 | 128);
        n >>= 7;
    }
    out.push(n as u8);
}

pub(crate) fn field(out: &mut Vec<u8>, key: u8, value: &[u8]) {
    out.push(key);
    varint(out, value.len());
    out.extend_from_slice(value);
}

pub(crate) fn originals(kind: u8, body: &[u8], k: usize, packing: usize) -> Result<Vec<String>> {
    ensure!(k > 0 && packing > 0 && k.is_multiple_of(packing));
    let size = body.len().div_ceil(2 * k) * 2;
    let mut padded = body.to_vec();
    padded.resize(size * k, 0);
    let checksum = CRC.checksum(body);
    padded
        .chunks_exact(size * packing)
        .enumerate()
        .map(|(i, shard)| {
            let mut raw = vec![8, 1, 16, kind, 24];
            varint(&mut raw, body.len());
            raw.push(37);
            raw.extend_from_slice(&checksum.to_le_bytes());
            raw.push(40);
            varint(&mut raw, k);
            raw.push(48);
            varint(&mut raw, i * packing);
            field(&mut raw, 58, shard);
            let crc = CRC.checksum(&raw);
            raw.push(69);
            raw.extend_from_slice(&crc.to_le_bytes());
            Ok(qr_frame_text(&raw)?)
        })
        .collect()
}

pub(crate) fn conflict(frame: &str) -> Result<String> {
    let mut wire = qr_frame_bytes(frame)?;
    let end = wire.len() - 5;
    wire[end - 1] ^= 1;
    let crc = CRC.checksum(&wire[..end]);
    wire[end + 1..].copy_from_slice(&crc.to_le_bytes());
    Ok(qr_frame_text(&wire)?)
}
