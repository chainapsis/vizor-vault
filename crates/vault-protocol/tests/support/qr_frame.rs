//! Independent frame construction for adversarial tests. Payloads are synthetic.
use vault_protocol::{UrMessageType, qr_frame_text};

pub fn checksum(bytes: &[u8]) -> u32 {
    crc::Crc::<u32>::new(&crc::CRC_32_ISO_HDLC).checksum(bytes)
}

pub fn sealed(mut bytes: Vec<u8>) -> String {
    let crc = checksum(&bytes);
    bytes.push(69);
    bytes.extend_from_slice(&crc.to_le_bytes());
    qr_frame_text(&bytes).unwrap()
}

pub fn fragment(
    family: UrMessageType,
    first: u32,
    count: u32,
    message_length: u32,
    checksum: u32,
    data: &[u8],
) -> String {
    fn write(out: &mut Vec<u8>, tag: u8, mut value: u32) {
        out.push(tag);
        while value > 127 {
            out.push(value as u8 | 128);
            value >>= 7;
        }
        out.push(value as u8);
    }
    let mut bytes = vec![8, 1, 16, family as u8];
    write(&mut bytes, 24, message_length);
    bytes.push(37);
    bytes.extend_from_slice(&checksum.to_le_bytes());
    write(&mut bytes, 40, count);
    write(&mut bytes, 48, first);
    write(&mut bytes, 58, data.len() as u32);
    bytes.extend_from_slice(data);
    sealed(bytes)
}
