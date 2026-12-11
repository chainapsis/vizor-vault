use super::{MAX_CONFIRMATION_ATTEMPTS, VaultError, WORD_COUNT, english_word};
use zeroize::Zeroizing;

pub const BACKUP_QUIZ_OPTIONS: usize = 5;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum BackupQuizOutcome {
    Started = 0,
    Advanced = 1,
    Retry = 2,
    Exhausted = 3,
    Complete = 4,
    Resumed = 5,
}

/// Available only for the exact Rust creation draft. All words stay native.
pub struct BackupQuizSnapshot {
    pub outcome: BackupQuizOutcome,
    pub index: u8,
    pub remaining: u8,
    pub generation: u64,
    pub options: Zeroizing<[u16; BACKUP_QUIZ_OPTIONS]>,
}

struct Challenge {
    index: u8,
    remaining: u8,
    correct: u8,
}

#[derive(Default)]
enum Phase {
    #[default]
    Words,
    Choosing(Challenge),
    Exhausted,
    Complete,
    Unavailable,
}

#[derive(Default)]
pub(super) struct BackupQuiz {
    phase: Phase,
    generation: u64,
    // One set per word position for this exact draft, including Show again.
    // Drawing new distractors would disclose the answer by set intersection.
    // Keep secret indices in a stable allocation: moving/taking the draft must
    // not leave an inline answer bank in its old owner slot. Each populated
    // entry is erased in this allocation before the box is released.
    choices: Box<[Option<Zeroizing<[u16; BACKUP_QUIZ_OPTIONS]>>; WORD_COUNT]>,
}

impl BackupQuiz {
    pub(super) fn begin(
        &mut self,
        words: &[u16; WORD_COUNT],
        mut draw: impl FnMut() -> Result<u16, VaultError>,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        if !matches!(self.phase, Phase::Words) {
            return Err(VaultError::InvalidConfirmation);
        }
        self.issue(
            words[0],
            0,
            MAX_CONFIRMATION_ATTEMPTS,
            BackupQuizOutcome::Started,
            &mut draw,
        )
    }

    pub(super) fn return_to_words(&mut self) -> Result<(), VaultError> {
        if !matches!(self.phase, Phase::Exhausted) {
            return Err(VaultError::InvalidConfirmation);
        }
        self.generation = self
            .generation
            .checked_add(1)
            .ok_or(VaultError::InvalidConfirmation)?;
        self.phase = Phase::Words;
        Ok(())
    }

    pub(super) fn verified(&self) -> bool {
        matches!(self.phase, Phase::Complete)
    }

    pub(super) fn choose(
        &mut self,
        words: &[u16; WORD_COUNT],
        generation: u64,
        position: u8,
        mut draw: impl FnMut() -> Result<u16, VaultError>,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        let Phase::Choosing(current) = &self.phase else {
            return Err(VaultError::InvalidConfirmation);
        };
        if generation != self.generation || usize::from(position) >= BACKUP_QUIZ_OPTIONS {
            return Err(VaultError::InvalidConfirmation);
        }
        let matched = position == current.correct;
        let index = current.index;
        let remaining = current.remaining;
        if matched && usize::from(index) + 1 == WORD_COUNT {
            return self.terminal(BackupQuizOutcome::Complete, index, remaining);
        }
        if !matched && remaining == 1 {
            return self.terminal(BackupQuizOutcome::Exhausted, index, 0);
        }
        if matched {
            self.issue(
                words[usize::from(index) + 1],
                index + 1,
                remaining,
                BackupQuizOutcome::Advanced,
                &mut draw,
            )
        } else {
            self.issue(
                words[usize::from(index)],
                index,
                remaining - 1,
                BackupQuizOutcome::Retry,
                &mut draw,
            )
        }
    }

    pub(super) fn resume(
        &mut self,
        words: &[u16; WORD_COUNT],
        generation: u64,
        mut draw: impl FnMut() -> Result<u16, VaultError>,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        let Phase::Choosing(current) = &self.phase else {
            return Err(VaultError::InvalidConfirmation);
        };
        if generation != self.generation {
            return Err(VaultError::InvalidConfirmation);
        }
        let (index, remaining) = (current.index, current.remaining);
        self.issue(
            words[usize::from(index)],
            index,
            remaining,
            BackupQuizOutcome::Resumed,
            &mut draw,
        )
    }

    fn issue(
        &mut self,
        word: u16,
        index: u8,
        remaining: u8,
        outcome: BackupQuizOutcome,
        draw: &mut impl FnMut() -> Result<u16, VaultError>,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        // Never accept the old choice after a random-source or generation failure.
        self.phase = Phase::Unavailable;
        let generation = self
            .generation
            .checked_add(1)
            .ok_or(VaultError::InvalidConfirmation)?;
        let cached = &mut self.choices[usize::from(index)];
        if cached.is_none() {
            *cached = Some(options(word, draw)?);
        }
        let mut options = Zeroizing::new(**cached.as_ref().expect("initialized position choices"));
        shuffle(&mut options, draw)?;
        let correct = options
            .iter()
            .position(|candidate| *candidate == word)
            .ok_or(VaultError::InvalidConfirmation)? as u8;
        let snapshot = BackupQuizSnapshot {
            outcome,
            index,
            remaining,
            generation,
            options: Zeroizing::new(*options),
        };
        self.generation = generation;
        self.phase = Phase::Choosing(Challenge {
            index,
            remaining,
            correct,
        });
        Ok(snapshot)
    }

    fn terminal(
        &mut self,
        outcome: BackupQuizOutcome,
        index: u8,
        remaining: u8,
    ) -> Result<BackupQuizSnapshot, VaultError> {
        self.phase = Phase::Unavailable;
        let generation = self
            .generation
            .checked_add(1)
            .ok_or(VaultError::InvalidConfirmation)?;
        self.generation = generation;
        self.phase = if outcome == BackupQuizOutcome::Complete {
            Phase::Complete
        } else {
            Phase::Exhausted
        };
        Ok(BackupQuizSnapshot {
            outcome,
            index,
            remaining,
            generation,
            options: Zeroizing::new([0; BACKUP_QUIZ_OPTIONS]),
        })
    }
}

fn options(
    word: u16,
    draw: &mut impl FnMut() -> Result<u16, VaultError>,
) -> Result<Zeroizing<[u16; BACKUP_QUIZ_OPTIONS]>, VaultError> {
    let initial = |index| english_word(index).map(|word| word.as_bytes()[0]);
    let mut initials = [false; 26];
    let first = initial(word).ok_or(VaultError::InvalidConfirmation)?;
    initials[usize::from(first - b'a')] = true;
    let mut options = Zeroizing::new([0; BACKUP_QUIZ_OPTIONS]);
    options[0] = word;
    let mut filled = 1;
    for _ in 0..512 {
        let sample = draw()? & 2047;
        let letter = initial(sample).expect("bounded English dictionary index");
        let used = &mut initials[usize::from(letter - b'a')];
        if !*used {
            options[filled] = sample;
            *used = true;
            filled += 1;
            if filled == BACKUP_QUIZ_OPTIONS {
                break;
            }
        }
    }
    if filled != BACKUP_QUIZ_OPTIONS {
        return Err(VaultError::EntropyUnavailable);
    }
    Ok(options)
}

fn shuffle(
    options: &mut [u16; BACKUP_QUIZ_OPTIONS],
    draw: &mut impl FnMut() -> Result<u16, VaultError>,
) -> Result<(), VaultError> {
    for end in (1..BACKUP_QUIZ_OPTIONS).rev() {
        let bound = (end + 1) as u32;
        let limit = (u32::from(u16::MAX) + 1) / bound * bound;
        let mut chosen = None;
        for _ in 0..16 {
            let sample = u32::from(draw()?);
            if sample < limit {
                chosen = Some((sample % bound) as usize);
                break;
            }
        }
        options.swap(end, chosen.ok_or(VaultError::EntropyUnavailable)?);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    const WORDS: [u16; WORD_COUNT] = [0; WORD_COUNT];

    fn draw() -> Result<u16, VaultError> {
        let mut bytes = [0; 2];
        getrandom::fill(&mut bytes).map_err(|_| VaultError::EntropyUnavailable)?;
        Ok(u16::from_be_bytes(bytes))
    }

    fn correct(snapshot: &BackupQuizSnapshot) -> u8 {
        snapshot
            .options
            .iter()
            .position(|option| *option == WORDS[usize::from(snapshot.index)])
            .unwrap() as u8
    }

    #[test]
    fn each_correct_word_is_required_and_replay_cannot_advance() {
        let mut q = BackupQuiz::default();
        let mut c = q.begin(&WORDS, draw).unwrap();
        for index in 0..WORD_COUNT {
            assert_eq!(usize::from(c.index), index);
            assert!(!q.verified());
            assert!(q.begin(&WORDS, draw).is_err());
            assert!(q.choose(&WORDS, c.generation, 5, draw).is_err());
            let previous = c.generation;
            c = q.choose(&WORDS, previous, correct(&c), draw).unwrap();
            assert!(q.choose(&WORDS, previous, 0, draw).is_err());
        }
        assert_eq!(c.outcome, BackupQuizOutcome::Complete);
        assert!(q.verified());
        assert!(q.return_to_words().is_err());
    }

    #[test]
    fn misses_carry_forward_and_exhaustion_requires_explicit_return() {
        let mut q = BackupQuiz::default();
        let start = q.begin(&WORDS, draw).unwrap();
        let mut c = q
            .choose(&WORDS, start.generation, (correct(&start) + 1) % 5, draw)
            .unwrap();
        assert_eq!(c.outcome, BackupQuizOutcome::Retry);
        assert_eq!(c.index, 0);
        assert_eq!(c.remaining, 2);
        let letters = c
            .options
            .iter()
            .map(|word| english_word(*word).unwrap().as_bytes()[0])
            .collect::<std::collections::BTreeSet<_>>();
        assert_eq!(letters.len(), 5);
        assert_eq!(
            c.options
                .iter()
                .filter(|word| start.options.contains(word))
                .count(),
            5
        );
        c = q.choose(&WORDS, c.generation, correct(&c), draw).unwrap();
        assert_eq!(c.index, 1);
        assert_eq!(c.remaining, 2);
        for left in [1, 0] {
            c = q
                .choose(&WORDS, c.generation, (correct(&c) + 1) % 5, draw)
                .unwrap();
            assert_eq!(c.remaining, left);
            assert_eq!(c.index, 1);
        }
        assert_eq!(c.outcome, BackupQuizOutcome::Exhausted);
        assert!(q.choose(&WORDS, c.generation, 0, draw).is_err());
        assert!(q.begin(&WORDS, draw).is_err());
        q.return_to_words().unwrap();
        let restarted = q.begin(&WORDS, draw).unwrap();
        assert_eq!((restarted.index, restarted.remaining), (0, 3));
        assert!(restarted.generation > c.generation);
        assert!(
            restarted
                .options
                .iter()
                .all(|word| start.options.contains(word))
        );
    }

    #[test]
    fn retry_and_resume_keep_the_same_choices_without_refunding_attempts() {
        let mut q = BackupQuiz::default();
        let first = q.begin(&WORDS, draw).unwrap();
        let retry = q
            .choose(&WORDS, first.generation, (correct(&first) + 1) % 5, draw)
            .unwrap();
        let expected = first
            .options
            .iter()
            .copied()
            .collect::<std::collections::BTreeSet<_>>();
        let mut current = retry;
        let mut answer_slots = std::collections::BTreeSet::new();
        for _ in 0..64 {
            assert_eq!(
                current
                    .options
                    .iter()
                    .copied()
                    .collect::<std::collections::BTreeSet<_>>(),
                expected
            );
            assert_eq!((current.index, current.remaining), (0, 2));
            answer_slots.insert(correct(&current));
            let old = current.generation;
            current = q.resume(&WORDS, old, draw).unwrap();
            assert_eq!(current.outcome, BackupQuizOutcome::Resumed);
            assert!(q.choose(&WORDS, old, 0, draw).is_err());
            assert!(q.resume(&WORDS, old, draw).is_err());
        }
        assert!(answer_slots.len() > 1);
        let next = q
            .choose(&WORDS, current.generation, correct(&current), draw)
            .unwrap();
        assert_eq!((next.index, next.remaining), (1, 2));
    }

    #[test]
    fn resume_cannot_restart_a_terminal_or_failed_challenge() {
        let mut q = BackupQuiz::default();
        let mut current = q.begin(&WORDS, draw).unwrap();
        for _ in 0..MAX_CONFIRMATION_ATTEMPTS {
            current = q
                .choose(
                    &WORDS,
                    current.generation,
                    (correct(&current) + 1) % 5,
                    draw,
                )
                .unwrap();
        }
        assert_eq!(current.outcome, BackupQuizOutcome::Exhausted);
        assert!(q.resume(&WORDS, current.generation, draw).is_err());
        q.return_to_words().unwrap();
        let current = q.begin(&WORDS, draw).unwrap();
        assert!(
            q.resume(&WORDS, current.generation, || Err(
                VaultError::EntropyUnavailable
            ))
            .is_err()
        );
        assert!(q.resume(&WORDS, current.generation, draw).is_err());
    }

    #[test]
    fn random_failure_does_not_leave_a_submittable_choice() {
        let mut q = BackupQuiz::default();
        let c = q.begin(&WORDS, draw).unwrap();
        assert!(matches!(
            q.choose(&WORDS, c.generation, correct(&c), || Err(
                VaultError::EntropyUnavailable
            )),
            Err(VaultError::EntropyUnavailable)
        ));
        assert!(!q.verified());
        assert!(q.choose(&WORDS, c.generation, correct(&c), draw).is_err());
        assert!(q.return_to_words().is_err());
    }
}
