//! Draws one QR symbol, scoring its eight masks on whole lines of modules.
//!
//! `qrcode` still places every pattern, codeword and mask. Its own mask choice reads one
//! module at a time and allocates inside the innermost loop, which was nearly all of the
//! cost of a frame. The score here gives what `Canvas::apply_best_mask` of the pinned
//! version gives, including where that departs from ISO/IEC 18004, so the chosen symbol
//! is the one `QrCode::with_bits` returns.

use super::{MAX_SIDE, QrColors};
use crate::StableError;
use qrcode::{
    EcLevel,
    bits::Bits,
    canvas::{Canvas, MaskPattern},
    ec::construct_codewords,
};
use zeroize::Zeroizing;

/// In the order `qrcode` tries them: the first of equal scores wins.
const MASKS: [MaskPattern; 8] = [
    MaskPattern::Checkerboard,
    MaskPattern::HorizontalLines,
    MaskPattern::VerticalLines,
    MaskPattern::DiagonalLines,
    MaskPattern::LargeCheckerboard,
    MaskPattern::Fields,
    MaskPattern::Diamonds,
    MaskPattern::Meadow,
];

// A line is one u128, and the finder score looks four modules past either end.
const _: () = assert!(MAX_SIDE + 4 <= u128::BITS as usize);

/// The finder score every symbol starts from: three rows and three columns of each of
/// its three finder patterns, 40 points each. `qrcode` leaves it out.
const FINDER_PATTERNS: u32 = 360;

pub(super) struct Symbol {
    pub(super) side: usize,
    pub(super) colors: QrColors,
}

pub(super) fn draw(bits: Bits) -> Result<Symbol, StableError> {
    let version = bits.version();
    let side = usize::try_from(version.width())
        .ok()
        .filter(|side| *side <= MAX_SIDE)
        .ok_or(StableError::TransportLimit)?;
    let raw = Zeroizing::new(bits.into_bytes());
    let (data, parity) = construct_codewords(&raw, version, EcLevel::M)
        .map(|(data, parity)| (Zeroizing::new(data), Zeroizing::new(parity)))
        .map_err(|_| StableError::TransportLimit)?;
    let mut unmasked = Canvas::new(version, EcLevel::M);
    unmasked.draw_all_functional_patterns();
    unmasked.draw_data(&data, &parity);

    let mut best: Option<(u32, Canvas)> = None;
    for mask in MASKS {
        let mut canvas = unmasked.clone();
        canvas.apply_mask(mask);
        let score = Lines::read(&canvas, side).penalty();
        if best.as_ref().is_none_or(|(lowest, _)| score < *lowest) {
            best = Some((score, canvas));
        }
    }
    let (_, canvas) = best.ok_or(StableError::InternalError)?;
    Ok(Symbol {
        side,
        colors: QrColors(canvas.into_colors()),
    })
}

/// A masked symbol as rows and columns. Bit `i` of a line is its module `i`, set if dark.
struct Lines {
    side: usize,
    rows: Zeroizing<[u128; MAX_SIDE]>,
    columns: Zeroizing<[u128; MAX_SIDE]>,
}

impl Lines {
    fn read(canvas: &Canvas, side: usize) -> Self {
        let mut lines = Self {
            side,
            rows: Zeroizing::new([0; MAX_SIDE]),
            columns: Zeroizing::new([0; MAX_SIDE]),
        };
        for y in 0..side {
            let mut row = 0;
            for x in 0..side {
                // A side is at most MAX_SIDE, far below i16::MAX.
                let dark = u128::from(canvas.get(x as i16, y as i16).is_dark());
                row |= dark << x;
                lines.columns[x] |= dark << y;
            }
            lines.rows[y] = row;
        }
        lines
    }

    fn penalty(&self) -> u32 {
        let rows = &self.rows[..self.side];
        let columns = &self.columns[..self.side];
        let lines = rows.iter().chain(columns);
        let (runs, finders) = lines.fold((0, 0), |(runs, finders), line| {
            (
                runs + run_score(*line, self.side),
                finders + finder_score(*line, self.side),
            )
        });
        let blocks: u32 = rows
            .windows(2)
            .map(|pair| block_score(pair[0], pair[1], self.side))
            .sum();
        let dark: u32 = rows.iter().map(|row| row.count_ones()).sum();
        let ratio = dark * 200 / (self.side * self.side) as u32;
        runs + blocks + (finders - FINDER_PATTERNS) + ratio.abs_diff(100)
    }
}

/// The low `count` bits.
const fn low(count: usize) -> u128 {
    (1 << count) - 1
}

/// Bit `i` is set if modules `i` and `i + 1` have the same color.
const fn same_as_next(line: u128, side: usize) -> u128 {
    !(line ^ (line >> 1)) & low(side - 1)
}

/// A run of `n >= 5` modules of one color scores `n - 2`.
const fn run_score(line: u128, side: usize) -> u32 {
    let same = same_as_next(line, side);
    // Bit i: modules i through i + 4 match. A run of n leaves n - 4 adjacent bits here.
    let fives = same & (same >> 1) & (same >> 2) & (same >> 3);
    let runs = fives & !(fives << 1);
    fives.count_ones() + 2 * runs.count_ones()
}

/// Every two by two block of one color scores 3.
const fn block_score(row: u128, below: u128, side: usize) -> u32 {
    let differs = row ^ below;
    3 * (same_as_next(row, side) & !differs & !(differs >> 1)).count_ones()
}

/// Every `#.###.#` scores 40 if the four modules before it, or the four after it, are
/// all light or outside the symbol.
const fn finder_score(line: u128, side: usize) -> u32 {
    let starts = line
        & !(line >> 1)
        & (line >> 2)
        & (line >> 3)
        & (line >> 4)
        & !(line >> 5)
        & (line >> 6)
        & low(side - 6);
    let dark_before = (line << 1) | (line << 2) | (line << 3) | (line << 4);
    let dark_after = (line >> 7) | (line >> 8) | (line >> 9) | (line >> 10);
    40 * (starts & !(dark_before & dark_after)).count_ones()
}

#[cfg(test)]
mod tests;
