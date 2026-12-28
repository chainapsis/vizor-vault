use super::*;
use crate::display::frame_bits;
use qrcode::{Color, QrCode, Version};

/// A fixed sequence, so that a failure names a repeatable input.
struct Sequence(u64);

impl Sequence {
    fn next(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut value = self.0;
        value = (value ^ (value >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        value = (value ^ (value >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        value ^ (value >> 31)
    }

    fn line(&mut self, side: usize) -> u128 {
        ((u128::from(self.next()) << 64) | u128::from(self.next())) & low(side)
    }
}

fn assert_same_symbol(bits: impl Fn() -> Bits, input: &str) {
    let expected = QrCode::with_bits(bits(), EcLevel::M).unwrap();
    let drawn = draw(bits()).unwrap();
    assert_eq!(drawn.side, expected.width(), "{input}");
    assert!(drawn.colors.0 == expected.into_colors(), "{input}");
}

#[test]
fn every_admitted_size_draws_the_symbol_qrcode_chooses() {
    let mut sequence = Sequence(1);
    let mut sides = std::collections::BTreeSet::new();
    let mut previous = 0;
    for version in 1..=25 {
        let version = Version::Normal(version);
        let bits = Bits::new(version);
        let overhead = if version.width() < 57 { 12 } else { 20 };
        let most = (bits.max_len(EcLevel::M).unwrap() - overhead) / 8;
        sides.insert(version.width());
        for length in [previous + 1, most] {
            let random: Vec<_> = (0..length).map(|_| sequence.next() as u8).collect();
            for (name, payload) in [
                ("random", random),
                ("light", vec![0; length]),
                ("dark", vec![0xff; length]),
                ("striped", vec![0x55; length]),
            ] {
                assert_eq!(frame_bits(&payload).unwrap().version(), version);
                assert_same_symbol(
                    || frame_bits(&payload).unwrap(),
                    &format!("{version:?} {length} bytes, {name}"),
                );
            }
        }
        previous = most;
    }
    assert_eq!(sides.last(), Some(&(MAX_SIDE as i16)));
}

#[test]
fn text_segments_draw_the_symbol_qrcode_chooses() {
    for address in [
        "t1VShHAhsQc5RVndQLyM1ZbQXzbNsMLdJNd".to_owned(),
        format!("u1{}", "q9x8gf2tvdw0s3jn54khce6mua7l".repeat(6)),
        "0123456789".repeat(12),
        "ALPHANUMERIC ".repeat(20),
    ] {
        assert_same_symbol(
            || qrcode::bits::encode_auto(address.as_bytes(), EcLevel::M).unwrap(),
            &address,
        );
    }
}

#[test]
fn a_symbol_wider_than_the_limit_is_refused() {
    for version in [26, 40] {
        let mut bits = Bits::new(Version::Normal(version));
        bits.push_byte_data(b"wide").unwrap();
        bits.push_terminator(EcLevel::M).unwrap();
        assert!(matches!(draw(bits), Err(StableError::TransportLimit)));
    }
}

/// The scores as `qrcode` 0.14.1 computes them, one module at a time.
mod by_module {
    pub(super) fn runs(line: &[bool]) -> u32 {
        line.chunk_by(|a, b| a == b)
            .filter(|run| run.len() >= 5)
            .map(|run| run.len() as u32 - 2)
            .sum()
    }

    pub(super) fn finders(line: &[bool]) -> u32 {
        const PATTERN: [bool; 7] = [true, false, true, true, true, false, true];
        let light = |range: std::ops::Range<isize>| {
            range
                .filter_map(|index| line.get(usize::try_from(index).ok()?))
                .all(|dark| !dark)
        };
        (0..line.len() - 6)
            .filter(|&start| line[start..start + 7] == PATTERN)
            .map(|start| start as isize)
            .filter(|&start| light(start - 4..start) || light(start + 7..start + 11))
            .count() as u32
            * 40
    }

    pub(super) fn blocks(row: &[bool], below: &[bool]) -> u32 {
        (0..row.len() - 1)
            .filter(|&x| row[x] == row[x + 1] && row[x] == below[x] && row[x] == below[x + 1])
            .count() as u32
            * 3
    }
}

fn modules(line: u128, side: usize) -> Vec<bool> {
    (0..side).map(|index| line >> index & 1 == 1).collect()
}

fn assert_line_scores(line: u128, side: usize) {
    let expected = modules(line, side);
    assert_eq!(
        run_score(line, side),
        by_module::runs(&expected),
        "{line:b}"
    );
    assert_eq!(
        finder_score(line, side),
        by_module::finders(&expected),
        "{line:b}"
    );
}

#[test]
fn line_scores_match_for_every_line_of_the_narrowest_symbol() {
    // The 18 middle modules take every value between fixed ends, which are light and dark.
    for line in 0..1u128 << 18 {
        assert_line_scores(line << 1, 21);
        assert_line_scores((line << 1) | 1 | (1 << 20), 21);
    }
}

#[test]
fn line_and_block_scores_match_at_every_width() {
    let mut sequence = Sequence(2);
    for side in (21..=MAX_SIDE).step_by(4) {
        for _ in 0..200 {
            let (a, b) = (sequence.line(side), sequence.line(side));
            // Uniform lines rarely hold long runs, and combining lines makes them common.
            for line in [a, a & b, a | b, 0, low(side)] {
                assert_line_scores(line, side);
                for below in [b, line, !line & low(side)] {
                    assert_eq!(
                        block_score(line, below, side),
                        by_module::blocks(&modules(line, side), &modules(below, side)),
                    );
                }
            }
        }
    }
}

#[test]
fn every_mask_scores_as_the_module_by_module_count() {
    let mut sequence = Sequence(3);
    let payload: Vec<_> = (0..700).map(|_| sequence.next() as u8).collect();
    let bits = frame_bits(&payload).unwrap();
    let (version, raw) = (bits.version(), bits.into_bytes());
    let (data, parity) = construct_codewords(&raw, version, EcLevel::M).unwrap();
    let mut unmasked = Canvas::new(version, EcLevel::M);
    unmasked.draw_all_functional_patterns();
    unmasked.draw_data(&data, &parity);
    let side = version.width() as usize;
    for mask in MASKS {
        let mut canvas = unmasked.clone();
        canvas.apply_mask(mask);
        let dark: Vec<_> = canvas
            .clone()
            .into_colors()
            .iter()
            .map(|color| *color == Color::Dark)
            .collect();
        let rows: Vec<Vec<_>> = dark.chunks(side).map(<[_]>::to_vec).collect();
        let columns = (0..side).map(|x| rows.iter().map(|row| row[x]).collect::<Vec<_>>());
        let lines: u32 = rows
            .iter()
            .cloned()
            .chain(columns)
            .map(|line| by_module::runs(&line) + by_module::finders(&line))
            .sum();
        let blocks: u32 = rows
            .windows(2)
            .map(|pair| by_module::blocks(&pair[0], &pair[1]))
            .sum();
        let ratio = dark.iter().filter(|dark| **dark).count() * 200 / dark.len();
        assert_eq!(
            Lines::read(&canvas, side).penalty(),
            lines - FINDER_PATTERNS + blocks + (ratio as i32 - 100).unsigned_abs(),
            "{mask:?}"
        );
    }
}
