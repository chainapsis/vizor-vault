//! Byte edits for synthetic PQ PCZT tests at the protocol and mobile boundaries.

pub fn varint(value: impl Into<u64>) -> Vec<u8> {
    let mut value = value.into();
    let mut bytes = Vec::new();
    while value >= 0x80 {
        bytes.push(value as u8 | 0x80);
        value >>= 7;
    }
    bytes.push(value as u8);
    bytes
}

/// Where `pattern` occurs in `bytes`, which must be exactly once.
pub fn find(bytes: &[u8], pattern: &[u8]) -> usize {
    let mut at = bytes
        .windows(pattern.len())
        .enumerate()
        .filter(|(_, window)| *window == pattern)
        .map(|(position, _)| position);
    let position = at.next().expect("pattern present");
    assert_eq!(at.next(), None, "pattern is unique");
    position
}

pub fn replace_once(bytes: &[u8], from: &[u8], to: &[u8]) -> Vec<u8> {
    let at = find(bytes, from);
    [&bytes[..at], to, &bytes[at + from.len()..]].concat()
}
