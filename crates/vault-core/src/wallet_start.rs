//! Public birthday facts resolved once from the selected encrypted slot.
//! Meaning only: ZIP 316 / zcash/zips PR #1402, viewing-key birthday metadata.
//! https://zips.z.cash/zip-0316#viewing-key-birthday-height-metadata
//! No UFVK metadata encoding or external implementation is copied.

use crate::multi_wallet::{SetupOrigin, WalletStart};
mod table;
pub const LAST_TABLE_MONTH: u32 = 202_610;

/// The table is UTC month-start minus seven days, strict predecessor, with the
/// Sapling floor and a frozen last month. Storage/display months are never changed.
pub fn month_to_height(month: u32) -> Option<u32> {
    if !(201_810..=999_912).contains(&month) || !(1..=12).contains(&(month % 100)) {
        return None;
    }
    let month = month.min(LAST_TABLE_MONTH);
    table::MONTH_HEIGHTS
        .binary_search_by_key(&month, |(m, _)| *m)
        .ok()
        .map(|index| table::MONTH_HEIGHTS[index].1)
}

pub fn effective_height(
    origin: SetupOrigin,
    setup_month: Option<&str>,
    start: WalletStart,
) -> Option<u32> {
    start.validate_for(origin, setup_month).ok()?;
    match (origin, start) {
        (SetupOrigin::Created, WalletStart::None) => {
            let month = setup_month?;
            let value = month[..4].parse::<u32>().ok()? * 100 + month[5..].parse::<u32>().ok()?;
            month_to_height(value)
        }
        (SetupOrigin::Restored, WalletStart::Month(month)) => month_to_height(month),
        (SetupOrigin::Restored, WalletStart::Height(height)) => Some(height),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn october_and_november_2018_use_the_sapling_floor() {
        for (month, setup_month) in [(201_810, "2018-10"), (201_811, "2018-11")] {
            assert_eq!(month_to_height(month), Some(419_200));
            assert_eq!(
                effective_height(SetupOrigin::Created, Some(setup_month), WalletStart::None),
                Some(419_200)
            );
            assert_eq!(
                effective_height(
                    SetupOrigin::Restored,
                    Some("2026-11"),
                    WalletStart::Month(month)
                ),
                Some(419_200)
            );
        }
    }
    #[test]
    fn frozen_month_table_has_no_late_rounding_or_extrapolation() {
        assert_eq!(month_to_height(201812), Some(433200));
        assert_eq!(month_to_height(201901), Some(451200));
        assert_eq!(month_to_height(202001), Some(668200));
        assert_eq!(month_to_height(202205), Some(1643200));
        assert_eq!(month_to_height(202303), Some(1992200));
        assert_eq!(month_to_height(202610), Some(3493200));
        for month in [202611, 202612, 202701, 999912] {
            assert_eq!(month_to_height(month), Some(3493200));
        }
        for month in [0, 201809, 202600, 202613, 1000001] {
            assert_eq!(month_to_height(month), None);
        }
        assert!(
            table::MONTH_HEIGHTS
                .windows(2)
                .all(|w| w[0].0 < w[1].0 && w[0].1 <= w[1].1)
        );
    }
    #[test]
    fn independent_upgrade_date_anchors_do_not_round_to_later_blocks() {
        // Official dates/heights, independent of the sparse source CSV:
        // https://zips.z.cash/zip-0205#sapling-deployment ; https://z.cash/upgrade/sapling/
        // Sapling: 2018-10-29 02:15 UTC, 419200.
        // https://zips.z.cash/zip-0252 ; https://z.cash/upgrade/nu5/
        // NU5: 2022-05-31 17:50:05 UTC, 1687104.
        assert!(month_to_height(201810).unwrap() <= 419200);
        // The 2022-06 cutoff is 2022-05-25, only six days before NU5.
        assert!(month_to_height(202206).unwrap() <= 1687104);
    }
    #[test]
    fn stored_choice_controls_resolution_without_rewriting_months() {
        use SetupOrigin::{Created, Restored, Unknown};
        for (origin, month, start, height) in [
            (Created, Some("2022-05"), WalletStart::None, Some(1643200)),
            (Created, Some("2026-11"), WalletStart::None, Some(3493200)),
            (Created, Some("9999-12"), WalletStart::None, Some(3493200)),
            (Created, Some("2018-09"), WalletStart::None, None),
            (Created, None, WalletStart::None, None),
            (
                Restored,
                Some("2026-11"),
                WalletStart::Month(202205),
                Some(1643200),
            ),
            (
                Restored,
                Some("2026-11"),
                WalletStart::Height(419200),
                Some(419200),
            ),
            (
                Restored,
                None,
                WalletStart::Height(u32::MAX),
                Some(u32::MAX),
            ),
            (Restored, Some("2026-11"), WalletStart::None, None),
            (Unknown, None, WalletStart::None, None),
        ] {
            assert_eq!(effective_height(origin, month, start), height);
        }
        assert_eq!(
            effective_height(Created, Some("2026-11"), WalletStart::Month(202205)),
            None
        );
        assert_eq!(
            effective_height(Restored, Some("2026-11"), WalletStart::Month(202612)),
            None
        );
        assert_eq!(
            effective_height(Created, Some("bad"), WalletStart::None),
            None
        );
    }
}
