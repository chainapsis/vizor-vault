//! Independent minimal field writer for synthetic wire tests.
pub fn varint(mut value: u64) -> Vec<u8> {
    let mut encoded = Vec::new();
    while value > 127 {
        encoded.push(value as u8 | 128);
        value >>= 7;
    }
    encoded.push(value as u8);
    encoded
}
pub fn field(out: &mut Vec<u8>, id: u8, value: &[u8]) {
    out.extend(varint(u64::from(id) * 8 + 2));
    out.extend(varint(value.len() as u64));
    out.extend(value);
}
