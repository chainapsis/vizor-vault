//! Read the product's display slots. No QR encoding or parity generation here.
use crate::wallet::{Buffer, Result};
use base64::{Engine, engine::general_purpose::STANDARD};
use serde::Deserialize;
use serde_json::{Value, json};
use vizor_vault_mobile::{
    VaultNativeStatus as Status, VaultRoundResponseHandle, vault_round_redisplay,
    vault_round_response_frame,
};
use vizor_vault_protocol::signing_limits::MAX_SIDE;
use zeroize::Zeroizing;

#[derive(Deserialize, Copy, Clone)]
#[serde(rename_all = "snake_case")]
pub enum Render {
    Bytes,
    Png,
    Both,
    // Only the desktop renderer consumes packed modules. Keep v2 closed.
    #[serde(skip)]
    Modules,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Account {
    frame_sizes: [usize; 2],
    coarser_frame_sizes: ([usize; 4], [usize; 8]),
}

struct Matrix<'a> {
    size: usize,
    modules: &'a [u8],
}

impl<'a> Matrix<'a> {
    fn read(size: usize, remaining: &mut &'a [u8]) -> Result<Self> {
        if !(21..=MAX_SIDE).contains(&size) || size % 4 != 1 {
            return Err(Status::Internal);
        }
        let (modules, rest) = remaining
            .split_at_checked((size * size).div_ceil(8))
            .ok_or(Status::Internal)?;
        // Each valid QR side is odd, leaving seven unused low bits.
        if modules[modules.len() - 1] & 0x7f != 0 {
            return Err(Status::Internal);
        }
        *remaining = rest;
        Ok(Self { size, modules })
    }

    fn dark(&self, index: usize) -> bool {
        self.modules[index / 8] & (0x80 >> (index % 8)) != 0
    }
}

/// Keep the two native receive matrices paired with their own address.
pub fn receive(bytes: &[u8]) -> Result<Value> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Alternate<'a> {
        address: &'a str,
        frame_size: usize,
    }
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase", deny_unknown_fields)]
    struct Receive<'a> {
        ok: bool,
        kind: &'a str,
        network: &'a str,
        address: &'a str,
        frame_size: usize,
        quantum_safe: Alternate<'a>,
    }
    let (prefix, data) = bytes.split_first_chunk::<4>().ok_or(Status::Internal)?;
    let len = u32::from_be_bytes(*prefix) as usize;
    if !(1..=1024).contains(&len) {
        return Err(Status::Internal);
    }
    let (metadata, mut tail) = data.split_at_checked(len).ok_or(Status::Internal)?;
    let reply: Receive = serde_json::from_slice(metadata).map_err(|_| Status::Internal)?;
    if !reply.ok
        || reply.kind != "receiveAddress"
        || reply.network != "testnet"
        || !reply.address.starts_with("utest1")
        || reply.address.len() > 128
        || !(8..=128).contains(&reply.quantum_safe.address.len())
    {
        return Err(Status::BindingMismatch);
    }
    let orchard = Matrix::read(reply.frame_size, &mut tail)?;
    let alternate = Matrix::read(reply.quantum_safe.frame_size, &mut tail)?;
    if !tail.is_empty() {
        return Err(Status::Internal);
    }
    Ok(json!({
        "event":"address_ready",
        "address":reply.address, "side":orchard.size, "modules":STANDARD.encode(orchard.modules),
        "pq_address":reply.quantum_safe.address, "pq_side":alternate.size, "pq_modules":STANDARD.encode(alternate.modules)
    }))
}

impl Account {
    fn parse(bytes: &[u8]) -> Result<(Schedule, Vec<Matrix<'_>>)> {
        if bytes.len() > 96 * 1024 {
            return Err(Status::Internal);
        }
        let (prefix, data) = bytes.split_first_chunk::<4>().ok_or(Status::Internal)?;
        let length = u32::from_be_bytes(*prefix) as usize;
        if !(1..=1024).contains(&length) {
            return Err(Status::Internal);
        }
        let (metadata, mut tail) = data.split_at_checked(length).ok_or(Status::Internal)?;
        let account: Self = serde_json::from_slice(metadata).map_err(|_| Status::Internal)?;
        let (medium, coarse) = account.coarser_frame_sizes;
        let schedule = Schedule {
            frame_count: account.frame_sizes.len(),
            coarser_frame_counts: vec![medium.len(), coarse.len()],
            repair_frame_count: 0,
            account: true,
        };
        let frames = account
            .frame_sizes
            .into_iter()
            .chain(medium)
            .chain(coarse)
            .map(|size| Matrix::read(size, &mut tail))
            .collect::<Result<Vec<_>>>()?;
        if !tail.is_empty() {
            return Err(Status::Internal);
        }
        Ok((schedule, frames))
    }
}

impl rqrr::BitGrid for &Matrix<'_> {
    fn size(&self) -> usize {
        self.size
    }
    fn bit(&self, y: usize, x: usize) -> bool {
        self.dark(y * self.size + x)
    }
}
impl Matrix<'_> {
    fn frame(&self, slot: usize, render: Render) -> Result<Value> {
        let mut frame = json!({"event":"frame","slot":slot,"side":self.size});
        if matches!(render, Render::Modules) {
            frame["modules"] = Value::String(STANDARD.encode(self.modules));
        }
        if matches!(render, Render::Bytes | Render::Both) {
            let mut raw =
                Zeroizing::new(Vec::with_capacity(vizor_vault_protocol::MAX_QR_FRAME_BYTES));
            rqrr::Grid::new(self)
                .decode_to(&mut *raw)
                .map_err(|_| Status::Internal)?;
            if !vizor_vault_protocol::is_protocol_frame(&raw)
                || raw.len() > vizor_vault_protocol::MAX_QR_FRAME_BYTES
            {
                return Err(Status::Internal);
            }
            frame["frame"] = json!(raw.as_slice());
        }
        if matches!(render, Render::Png | Render::Both) {
            frame["png"] = Value::String(self.png().map_err(|_| Status::Internal)?);
        }
        Ok(frame)
    }

    fn png(&self) -> std::result::Result<String, png::EncodingError> {
        // Two pixels per module. Packed monochrome rows keep even the maximum
        // side plus both quiet zones within the one-line control budget.
        let width = (self.size + 8) * 2;
        let stride = width.div_ceil(8);
        let mut pixels = Zeroizing::new(vec![0xff; stride * width]);
        for i in 0..self.size * self.size {
            if self.dark(i) {
                let x = (4 + i % self.size) * 2;
                let y = (4 + i / self.size) * 2;
                for row in [y, y + 1] {
                    pixels[row * stride + x / 8] &= !(0xc0 >> (x % 8));
                }
            }
        }
        let mut bytes = Zeroizing::new(Vec::new());
        let mut encoder = png::Encoder::new(&mut *bytes, width as u32, width as u32);
        encoder.set_color(png::ColorType::Grayscale);
        encoder.set_depth(png::BitDepth::One);
        encoder.set_filter(png::FilterType::Up);
        encoder.set_compression(png::Compression::Best);
        let mut writer = encoder.write_header()?;
        writer.write_image_data(&pixels)?;
        writer.finish()?;
        Ok(STANDARD.encode(&*bytes))
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Schedule {
    frame_count: usize,
    coarser_frame_counts: Vec<usize>,
    repair_frame_count: usize,
    #[serde(skip)]
    account: bool,
}
impl Schedule {
    fn response(handle: &VaultRoundResponseHandle) -> Result<Self> {
        let shown = vault_round_redisplay(handle.clone(), crate::device::now_ms());
        // SAFETY: Move the unmodified mobile allocation into its sole owner.
        let data = unsafe { Buffer::take(shown.status, shown.metadata_json) }?;
        serde_json::from_slice(data.bytes()).map_err(|_| Status::Internal)
    }
    fn cycle(&self, density: usize) -> Result<(usize, usize)> {
        if density == 0 {
            return Ok((0, self.frame_count + self.repair_frame_count));
        }
        let count = *self
            .coarser_frame_counts
            .get(density - 1)
            .ok_or(Status::InvalidInput)?;
        if self.account {
            Ok((
                self.frame_count
                    + self.coarser_frame_counts[..density - 1]
                        .iter()
                        .sum::<usize>(),
                count,
            ))
        } else {
            Ok((self.frame_count + self.repair_frame_count, count * 2))
        }
    }
    fn slot(&self, density: usize, index: usize) -> Result<usize> {
        let (offset, count) = self.cycle(density)?;
        if index >= count {
            return Err(Status::InvalidInput);
        }
        Ok(offset + index)
    }
}

enum Source {
    Account(Buffer),
    Response(VaultRoundResponseHandle),
}
pub struct Player {
    source: Source,
    schedule: Schedule,
    density: usize,
    index: usize,
}
impl Player {
    pub fn account(data: Buffer, density: usize) -> Result<Self> {
        let (schedule, _) = Account::parse(data.bytes())?;
        schedule.cycle(density)?;
        Ok(Self {
            source: Source::Account(data),
            schedule,
            density,
            index: 0,
        })
    }
    pub fn response(handle: VaultRoundResponseHandle) -> Result<Self> {
        let schedule = Schedule::response(&handle)?;
        Ok(Self {
            source: Source::Response(handle),
            schedule,
            density: 0,
            index: 0,
        })
    }
    pub fn redisplay(&mut self) -> Result<Value> {
        let Source::Response(handle) = &self.source else {
            return Err(Status::InvalidHandle);
        };
        *self = Self::response(handle.clone())?;
        Ok(self.ready())
    }
    pub fn ready(&self) -> Value {
        let s = &self.schedule;
        let event = match self.source {
            Source::Account(_) => "account_ready",
            Source::Response(_) => "response_ready",
        };
        json!({"event":event,"frame_count":s.frame_count,"coarser":s.coarser_frame_counts,"repair":s.repair_frame_count})
    }
    pub fn next(
        &mut self,
        slot: Option<usize>,
        density: Option<usize>,
        render: Render,
    ) -> Result<Value> {
        let density = density.unwrap_or(self.density);
        let index = slot.unwrap_or(if density == self.density {
            self.index
        } else {
            0
        });
        let slot = self.schedule.slot(density, index)?;
        let frame = match &self.source {
            Source::Account(data) => Account::parse(data.bytes())?
                .1
                .get(slot)
                .ok_or(Status::Internal)?
                .frame(slot, render)?,
            Source::Response(handle) => {
                let r = vault_round_response_frame(handle.clone(), slot as u32);
                // SAFETY: Move the unmodified mobile allocation into its sole owner.
                let data = unsafe { Buffer::take(r.status, r.modules) }?;
                if r.index as usize != slot {
                    return Err(Status::Internal);
                }
                let mut remaining = data.bytes();
                let matrix = Matrix::read(r.side as usize, &mut remaining)?;
                if !remaining.is_empty() {
                    return Err(Status::Internal);
                }
                matrix.frame(slot, render)?
            }
        };
        self.density = density;
        self.index = (index + 1) % self.schedule.cycle(density)?.1;
        Ok(frame)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn packed_frame_checks_length_orientation_and_padding() {
        let mut bytes = [0u8; 56];
        bytes[0] = 0x81;
        bytes[55] = 0x80;
        let matrix = Matrix::read(21, &mut bytes.as_slice()).unwrap();
        assert!(matrix.dark(0) && !matrix.dark(1) && matrix.dark(7) && matrix.dark(440));
        assert!(Matrix::read(21, &mut &bytes[..55]).is_err());
        bytes[55] |= 1;
        assert!(Matrix::read(21, &mut bytes.as_slice()).is_err());
        assert!(Matrix::read(usize::MAX, &mut bytes.as_slice()).is_err());
    }

    #[test]
    fn account_packet_requires_complete_canonical_matrix_tail() {
        let json = serde_json::to_vec(&json!({
            "frameSizes": vec![21; 2],
            "coarserFrameSizes": [vec![21; 4], vec![21; 8]]
        }))
        .unwrap();
        let mut bytes = (json.len() as u32).to_be_bytes().to_vec();
        bytes.extend_from_slice(&json);
        bytes.resize(bytes.len() + 14 * 56, 0);
        let (schedule, frames) = Account::parse(&bytes).unwrap();
        assert_eq!(frames.len(), 14);
        assert_eq!(schedule.slot(2, 7).unwrap(), 13);
        let mut oversized = 1025_u32.to_be_bytes().to_vec();
        oversized.extend_from_slice(&json);
        oversized.resize(4 + 1025, b' ');
        oversized.extend_from_slice(&bytes[4 + json.len()..]);
        assert!(Account::parse(&oversized).is_err());
        assert!(Account::parse(&bytes[..3]).is_err());
        assert!(Account::parse(&bytes[..bytes.len() - 1]).is_err());
        bytes.push(0);
        assert!(Account::parse(&bytes).is_err());
        bytes.pop();
        *bytes.last_mut().unwrap() = 1;
        assert!(Account::parse(&bytes).is_err());
        bytes[..4].fill(255);
        assert!(Account::parse(&bytes).is_err());
    }

    #[test]
    fn maximum_grid_round_trips_without_resampling() {
        // A standalone test pattern, never a re-encoding of a mobile frame.
        let mut input = vec![255; 990];
        input[..4].copy_from_slice(&[8, 1, 16, 5]);
        let code =
            qrcode::QrCode::with_version(&input, qrcode::Version::Normal(25), qrcode::EcLevel::M)
                .unwrap();
        assert_eq!(code.width(), MAX_SIDE);
        let colors = code.into_colors();
        let mut modules = vec![0; colors.len().div_ceil(8)];
        for (index, color) in colors.iter().enumerate() {
            if *color == qrcode::Color::Dark {
                modules[index / 8] |= 0x80 >> (index % 8);
            }
        }
        let frame = Matrix::read(MAX_SIDE, &mut modules.as_slice())
            .unwrap()
            .frame(0, Render::Both)
            .unwrap();
        assert!(frame["frame"] == json!(&input));
        assert!(serde_json::to_vec(&frame).unwrap().len() + 64 < crate::LINE);
        let png = STANDARD.decode(frame["png"].as_str().unwrap()).unwrap();
        let mut reader = png::Decoder::new(png.as_slice()).read_info().unwrap();
        let width = (MAX_SIDE + 8) * 2;
        let mut pixels = vec![0; reader.output_buffer_size()];
        let info = reader.next_frame(&mut pixels).unwrap();
        assert_eq!((info.width, info.height), (width as u32, width as u32));
        for y in 0..width {
            for x in 0..width {
                let white = pixels[y * info.line_size + x / 8] & (0x80 >> (x % 8)) != 0;
                let inside = |v| (8..width - 8).contains(&v);
                assert_eq!(
                    white,
                    !inside(x)
                        || !inside(y)
                        || colors[(y / 2 - 4) * MAX_SIDE + x / 2 - 4] == qrcode::Color::Light
                );
            }
        }
    }
}
