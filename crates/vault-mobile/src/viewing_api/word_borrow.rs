//! Process-wide recovery word and quiz display borrow.
//!
//! Native owns the mutable display packet and wipes every copy of it. This
//! module decides whether a borrow exists at all, which exact ticket revision
//! and quiz round may read it, that one borrow is consumed only once, and that
//! the next borrow opens only after native reported the actual erasure of the
//! previous one. Native reports what it observed; the cause ranking and the
//! cleanup verdict are decided here. There is one borrow per process, so a
//! second display cannot open while another one is open, erasing, or failed
//! to confirm its erasure.

/// Borrow kinds. `round` is zero for the forty-eight byte recovery words and
/// one-based for the five quiz choices.
pub const SETUP_BORROW_KIND_WORDS: u32 = 1;
pub const SETUP_BORROW_KIND_QUIZ: u32 = 2;
pub const SETUP_BORROW_KIND_PHRASE: u32 = 3;

/// Native-reported reasons a protected display ended. Higher ranked causes win
/// over lower ones; equal ranks keep the first cause that was recorded.
pub const SETUP_CAUSE_NONE: u32 = 0;
pub const SETUP_CAUSE_CANCELLED: u32 = 1;
pub const SETUP_CAUSE_INTERRUPTED: u32 = 2;
pub const SETUP_CAUSE_UNAVAILABLE: u32 = 3;
pub const SETUP_CAUSE_EXPIRED: u32 = 4;
pub const SETUP_CAUSE_CAPTURE: u32 = 5;
pub const SETUP_CAUSE_EXPOSURE: u32 = 6;

pub(super) const CAUSES: [u32; 7] = [
    SETUP_CAUSE_NONE,
    SETUP_CAUSE_CANCELLED,
    SETUP_CAUSE_INTERRUPTED,
    SETUP_CAUSE_UNAVAILABLE,
    SETUP_CAUSE_EXPIRED,
    SETUP_CAUSE_CAPTURE,
    SETUP_CAUSE_EXPOSURE,
];

pub(super) fn valid_cause(cause: u32) -> bool {
    CAUSES.contains(&cause)
}

/// Rank for the winning cause. Exposure outranks a capture, a capture outranks
/// expiry, and expiry outranks an interruption, cancellation or unavailability.
pub(super) fn cause_rank(cause: u32) -> u8 {
    match cause {
        SETUP_CAUSE_EXPOSURE => 4,
        SETUP_CAUSE_CAPTURE => 3,
        SETUP_CAUSE_EXPIRED => 2,
        SETUP_CAUSE_CANCELLED | SETUP_CAUSE_INTERRUPTED | SETUP_CAUSE_UNAVAILABLE => 1,
        _ => 0,
    }
}

/// Keeps the stronger cause; equal ranks keep the first one reported.
pub(super) fn stronger_cause(current: u32, next: u32) -> u32 {
    if cause_rank(next) > cause_rank(current) {
        next
    } else {
        current
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum BorrowRefusal {
    /// Another borrow is still open or has not reported its erasure.
    Busy,
    /// A previous erasure was reported uncertain; the fence stays latched.
    Fenced,
    /// The exact ticket, revision, generation or phase does not match.
    Stale,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Phase {
    /// The action is issued; native has not yet reported that it consumed the
    /// indices and wrote its packet.
    Reading,
    /// Native consumed the indices once and shows the packet.
    Open,
    /// The display is closing; native still owes its actual erasure report.
    Erasing,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Borrow {
    ticket: u64,
    revision: u32,
    kind: u32,
    round: u32,
    generation: u64,
    phase: Phase,
    /// Strongest reason reported while this borrow was closing.
    cause: u32,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(super) struct BorrowView {
    pub(super) ticket: u64,
    pub(super) kind: u32,
    pub(super) round: u32,
    pub(super) revision: u32,
}

/// What native reported when it finished erasing one borrow.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) struct EraseReport {
    pub(super) kind: u32,
    pub(super) round: u32,
    pub(super) cause: u32,
    pub(super) clean: bool,
}

#[derive(Default)]
pub(super) struct WordBorrows {
    current: Option<Borrow>,
    generation: u64,
    /// Sticky after an uncertain erasure report: no later borrow may open.
    fenced: bool,
}

impl WordBorrows {
    pub(super) fn view(&self) -> Option<BorrowView> {
        self.current.map(|borrow| BorrowView {
            ticket: borrow.ticket,
            kind: borrow.kind,
            round: borrow.round,
            revision: borrow.revision,
        })
    }

    /// The borrow state for one exact owner ticket. Another flow's open
    /// phrase borrow is not this ticket's borrow.
    pub(super) fn view_for(&self, ticket: u64) -> Option<BorrowView> {
        self.view().filter(|view| view.ticket == ticket)
    }

    pub(super) fn is_fenced(&self) -> bool {
        self.fenced
    }

    /// Opens the one process borrow at an exact ticket revision. A previous
    /// borrow that has not reported its actual erasure keeps this refused.
    pub(super) fn open(
        &mut self,
        ticket: u64,
        revision: u32,
        kind: u32,
        round: u32,
    ) -> Result<u64, BorrowRefusal> {
        if self.fenced {
            return Err(BorrowRefusal::Fenced);
        }
        if self.current.is_some() {
            return Err(BorrowRefusal::Busy);
        }
        let generation = self.generation.checked_add(1).ok_or(BorrowRefusal::Busy)?;
        self.generation = generation;
        self.current = Some(Borrow {
            ticket,
            revision,
            kind,
            round,
            generation,
            phase: Phase::Reading,
            cause: SETUP_CAUSE_NONE,
        });
        Ok(generation)
    }

    /// Native consumed the one-shot indices for this borrow. A second attempt
    /// for the same borrow, or any attempt with another revision/generation,
    /// is refused and changes nothing.
    pub(super) fn consume(
        &mut self,
        ticket: u64,
        revision: u32,
        generation: u64,
    ) -> Result<(), BorrowRefusal> {
        let Some(borrow) = self.current.as_mut() else {
            return Err(BorrowRefusal::Stale);
        };
        if borrow.ticket != ticket
            || borrow.revision != revision
            || borrow.generation != generation
            || borrow.phase != Phase::Reading
        {
            return Err(BorrowRefusal::Stale);
        }
        borrow.phase = Phase::Open;
        Ok(())
    }

    /// The borrow for this exact ticket/revision is open with this kind.
    pub(super) fn open_at(&self, ticket: u64, revision: u32, kind: u32) -> bool {
        self.current.is_some_and(|borrow| {
            borrow.ticket == ticket
                && borrow.revision == revision
                && borrow.kind == kind
                && borrow.phase == Phase::Open
        })
    }

    /// The borrow for this exact ticket/revision is open and displays words.
    pub(super) fn open_words_at(&self, ticket: u64, revision: u32) -> bool {
        self.open_at(ticket, revision, SETUP_BORROW_KIND_WORDS)
    }

    /// Starts closing the current borrow and records the cause that ended it.
    /// A borrow can enter erasing once; a later cause only strengthens the
    /// recorded one for the eventual report.
    pub(super) fn begin_erase(&mut self, ticket: u64, cause: u32) -> bool {
        let Some(borrow) = self.current.as_mut() else {
            return false;
        };
        if borrow.ticket != ticket {
            return false;
        }
        borrow.phase = Phase::Erasing;
        borrow.cause = stronger_cause(borrow.cause, cause);
        true
    }

    /// Releases a borrow whose owning ticket ended without a native erasure
    /// report. This is the bounded end for a dead owner; it never fences the
    /// next flow.
    pub(super) fn release_owner_gone(&mut self, ticket: u64) -> Option<EraseReport> {
        let borrow = self.current?;
        if borrow.ticket != ticket {
            return None;
        }
        self.current = None;
        let cause = if borrow.cause == SETUP_CAUSE_NONE {
            SETUP_CAUSE_INTERRUPTED
        } else {
            borrow.cause
        };
        Some(EraseReport {
            kind: borrow.kind,
            round: borrow.round,
            cause,
            clean: true,
        })
    }

    /// Settles a late native erase report for an orphaned borrow. Native
    /// reports the SECRET_ERASE action revision, which is newer than the
    /// borrow's opening revision, so the ticket is the exact identity.
    pub(super) fn report_erase_orphan(
        &mut self,
        ticket: u64,
        cause: u32,
        clean: bool,
    ) -> Option<EraseReport> {
        let borrow = self.current?;
        if borrow.ticket != ticket {
            return None;
        }
        let cause = stronger_cause(borrow.cause, cause);
        if !clean {
            self.fenced = true;
        }
        self.current = None;
        Some(EraseReport {
            kind: borrow.kind,
            round: borrow.round,
            cause,
            clean,
        })
    }

    /// Native reported what erasing actually did. Only the exact active borrow
    /// closes it; an unknown or repeated report changes nothing. An unclean
    /// report latches the process fence, so no later borrow can open.
    pub(super) fn report_erase(
        &mut self,
        ticket: u64,
        revision: u32,
        cause: u32,
        clean: bool,
    ) -> Result<EraseReport, BorrowRefusal> {
        let Some(borrow) = self.current else {
            return Err(BorrowRefusal::Stale);
        };
        if borrow.ticket != ticket || borrow.revision != revision {
            return Err(BorrowRefusal::Stale);
        }
        let cause = stronger_cause(borrow.cause, cause);
        if !clean {
            self.fenced = true;
        }
        self.current = None;
        Ok(EraseReport {
            kind: borrow.kind,
            round: borrow.round,
            cause,
            clean,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_borrow_is_consumed_once_and_needs_a_clean_erasure_before_the_next() {
        let mut borrows = WordBorrows::default();
        let generation = borrows
            .open(7, 3, SETUP_BORROW_KIND_WORDS, 0)
            .expect("first borrow");
        assert_eq!(
            borrows.open(7, 3, SETUP_BORROW_KIND_QUIZ, 1),
            Err(BorrowRefusal::Busy)
        );
        assert_eq!(borrows.consume(7, 3, generation), Ok(()));
        assert_eq!(
            borrows.consume(7, 3, generation),
            Err(BorrowRefusal::Stale),
            "a consumed borrow cannot be consumed twice"
        );
        assert!(borrows.open_words_at(7, 3));
        assert!(borrows.begin_erase(7, SETUP_CAUSE_INTERRUPTED));
        assert!(
            borrows.open(7, 4, SETUP_BORROW_KIND_WORDS, 0).is_err(),
            "no next borrow before the erasure fact"
        );
        let report = borrows
            .report_erase(7, 3, SETUP_CAUSE_INTERRUPTED, true)
            .expect("erasure report");
        assert!(report.clean);
        assert!(!borrows.is_fenced());
        let next = borrows
            .open(7, 4, SETUP_BORROW_KIND_QUIZ, 2)
            .expect("clean cleanup opens the next borrow");
        assert!(next > generation);
    }

    #[test]
    fn stale_revision_or_generation_cannot_consume_or_erase_a_borrow() {
        let mut borrows = WordBorrows::default();
        let generation = borrows.open(9, 5, SETUP_BORROW_KIND_WORDS, 0).unwrap();
        assert_eq!(borrows.consume(9, 4, generation), Err(BorrowRefusal::Stale));
        assert_eq!(
            borrows.consume(9, 5, generation + 1),
            Err(BorrowRefusal::Stale)
        );
        assert_eq!(
            borrows.consume(10, 5, generation),
            Err(BorrowRefusal::Stale)
        );
        assert_eq!(borrows.consume(9, 5, generation), Ok(()));
        assert!(borrows.begin_erase(9, SETUP_CAUSE_EXPIRED));
        assert_eq!(
            borrows.report_erase(9, 4, SETUP_CAUSE_EXPIRED, true),
            Err(BorrowRefusal::Stale)
        );
        assert!(
            borrows.open(9, 6, SETUP_BORROW_KIND_WORDS, 0).is_err(),
            "a stale report does not settle the borrow"
        );
        assert!(
            borrows
                .report_erase(9, 5, SETUP_CAUSE_EXPIRED, true)
                .is_ok()
        );
    }

    #[test]
    fn cause_ranking_prefers_exposure_then_capture_then_expiry_and_keeps_first_equal() {
        assert!(cause_rank(SETUP_CAUSE_EXPOSURE) > cause_rank(SETUP_CAUSE_CAPTURE));
        assert!(cause_rank(SETUP_CAUSE_CAPTURE) > cause_rank(SETUP_CAUSE_EXPIRED));
        assert!(cause_rank(SETUP_CAUSE_EXPIRED) > cause_rank(SETUP_CAUSE_INTERRUPTED));
        assert_eq!(
            cause_rank(SETUP_CAUSE_INTERRUPTED),
            cause_rank(SETUP_CAUSE_CANCELLED)
        );
        assert_eq!(
            stronger_cause(SETUP_CAUSE_CANCELLED, SETUP_CAUSE_EXPOSURE),
            SETUP_CAUSE_EXPOSURE
        );
        assert_eq!(
            stronger_cause(SETUP_CAUSE_CAPTURE, SETUP_CAUSE_EXPOSURE),
            SETUP_CAUSE_EXPOSURE
        );
        assert_eq!(
            stronger_cause(SETUP_CAUSE_EXPOSURE, SETUP_CAUSE_CAPTURE),
            SETUP_CAUSE_EXPOSURE
        );
        assert_eq!(
            stronger_cause(SETUP_CAUSE_CANCELLED, SETUP_CAUSE_INTERRUPTED),
            SETUP_CAUSE_CANCELLED,
            "equal rank keeps the first cause"
        );
        assert_eq!(
            stronger_cause(SETUP_CAUSE_NONE, SETUP_CAUSE_EXPIRED),
            SETUP_CAUSE_EXPIRED
        );
    }

    #[test]
    fn orphan_report_matches_the_ticket_not_the_newer_action_revision() {
        let mut borrows = WordBorrows::default();
        let generation = borrows
            .open(21, 4, SETUP_BORROW_KIND_PHRASE, 0)
            .unwrap();
        borrows.consume(21, 4, generation).unwrap();
        assert!(borrows
            .report_erase(21, 5, SETUP_CAUSE_INTERRUPTED, true)
            .is_err());
        assert!(borrows.view_for(21).is_some());
        let report = borrows
            .report_erase_orphan(21, SETUP_CAUSE_INTERRUPTED, false)
            .expect("late orphan report");
        assert!(!report.clean);
        assert!(borrows.is_fenced());
        assert!(borrows.view().is_none());
    }

    #[test]
    fn phrase_kind_has_a_per_ticket_view_and_open_at_and_owner_gone_release() {
        let mut borrows = WordBorrows::default();
        let generation = borrows
            .open(11, 2, SETUP_BORROW_KIND_PHRASE, 0)
            .expect("phrase borrow");
        assert!(!borrows.open_at(11, 2, SETUP_BORROW_KIND_PHRASE));
        borrows.consume(11, 2, generation).unwrap();
        assert!(borrows.open_at(11, 2, SETUP_BORROW_KIND_PHRASE));
        assert!(!borrows.open_at(11, 2, SETUP_BORROW_KIND_WORDS));
        assert_eq!(
            borrows.view_for(11).expect("exact ticket view").kind,
            SETUP_BORROW_KIND_PHRASE
        );
        assert!(borrows.view_for(12).is_none());
        assert_eq!(borrows.view().expect("any borrow").ticket, 11);
        let released = borrows.release_owner_gone(11).expect("owner gone release");
        assert!(released.clean);
        assert!(borrows.view().is_none());
        assert!(!borrows.is_fenced());
        assert!(borrows.release_owner_gone(11).is_none());
        let next = borrows.open(12, 1, SETUP_BORROW_KIND_WORDS, 0).unwrap();
        borrows.consume(12, 1, next).unwrap();
        assert!(borrows.open_words_at(12, 1));
    }

    #[test]
    fn uncertain_erasure_latches_the_fence_and_keeps_the_cause() {
        let mut borrows = WordBorrows::default();
        let generation = borrows.open(4, 2, SETUP_BORROW_KIND_QUIZ, 3).unwrap();
        borrows.consume(4, 2, generation).unwrap();
        assert!(borrows.begin_erase(4, SETUP_CAUSE_CAPTURE));
        let report = borrows
            .report_erase(4, 2, SETUP_CAUSE_EXPOSURE, false)
            .unwrap();
        assert_eq!(report.cause, SETUP_CAUSE_EXPOSURE);
        assert!(!report.clean);
        assert!(borrows.is_fenced());
        assert!(borrows.is_fenced());
        assert_eq!(
            borrows.open(4, 3, SETUP_BORROW_KIND_WORDS, 0),
            Err(BorrowRefusal::Fenced)
        );
        assert!(
            borrows.open(4, 3, SETUP_BORROW_KIND_WORDS, 0).is_err(),
            "the fence stays latched"
        );
    }
}
