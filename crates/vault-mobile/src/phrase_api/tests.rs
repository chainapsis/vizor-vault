use super::*;
use vault_store::native_vault::VaultDraft;

fn payload() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Mainnet).unwrap();

    draft
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap()
}

fn foreign_payload() -> Zeroizing<[u8; PAYLOAD_BYTES]> {
    let mut words = Zeroizing::new([0u16; WORD_COUNT]);
    words[23] = 102;
    let draft = VaultDraft::restore_for_network(words.as_slice(), NetworkId::Testnet).unwrap();

    draft
        .complete_restore()
        .unwrap()
        .protected_payload()
        .unwrap()
}

#[test]
fn confirmed_public_vault_reveals_exact_words_once_without_retaining_them() {
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let token = owner.phrase_begin(now).unwrap();
    owner.phrase_claim(&token, now).unwrap();
    let result = owner
        .phrase_commit(&token, compute(payload().as_slice()), now)
        .unwrap();
    assert_eq!(result.len(), 48);
    assert!(result[..46].iter().all(|byte| *byte == 0));
    assert_eq!(&result[46..], &[0, 102]);
    assert!(
        result
            .chunks_exact(2)
            .all(|word| u16::from_be_bytes([word[0], word[1]]) < 2048)
    );
    assert_eq!(
        owner.phrase_claim(&token, now),
        Err(VaultNativeStatus::Pending)
    );
    assert!(
        matches!(&owner.state, SessionState::Phrase(phrase) if phrase.stage == PhraseStage::Revealed && phrase.opened_at == now)
    );
    owner.cancel_handle(&token.bytes, now).unwrap();
    assert_eq!(
        owner.phrase_claim(&token, now),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert_eq!(std::mem::size_of::<VaultPhraseBeginResult>(), 36);
    assert_eq!(std::mem::align_of::<VaultPhraseBeginResult>(), 4);
    assert_eq!(std::mem::offset_of!(VaultPhraseBeginResult, handle), 4);
}

#[test]
fn foreign_custody_record_is_rejected_before_phrase_derivation() {
    assert_eq!(
        compute(foreign_payload().as_slice()).err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    assert!(compute(payload().as_slice()).is_ok());
}

#[test]
fn original_action_deadline_applies_before_reveal_but_revealed_owner_is_untimed() {
    for at_claim in [true, false] {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner.phrase_begin(now).unwrap();
        if at_claim {
            assert_eq!(
                owner.phrase_claim(&token, now + SESSION_TIMEOUT),
                Err(VaultNativeStatus::Expired)
            );
        } else {
            owner
                .phrase_claim(&token, now + SESSION_TIMEOUT - Duration::from_millis(1))
                .unwrap();
            assert_eq!(
                owner
                    .phrase_commit(&token, compute(payload().as_slice()), now + SESSION_TIMEOUT)
                    .err(),
                Some(VaultNativeStatus::Expired)
            );
        }
        assert!(matches!(owner.state, SessionState::Idle));
    }
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let token = owner.phrase_begin(now).unwrap();
    let last = now + SESSION_TIMEOUT - Duration::from_millis(1);
    owner.phrase_claim(&token, last).unwrap();
    owner
        .phrase_commit(&token, compute(payload().as_slice()), last)
        .unwrap();
    assert!(!owner.is_expired(now + SESSION_TIMEOUT));
    assert_eq!(owner.active_handle(), Some(&token.bytes));
    owner
        .cancel_handle(&token.bytes, now + SESSION_TIMEOUT)
        .unwrap();
}

#[test]
fn wrong_or_duplicate_claim_and_late_completion_preserve_replacement() {
    for expired in [false, true] {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let old = owner.phrase_begin(now).unwrap();
        assert_eq!(
            owner.phrase_claim(&VaultNativeToken { bytes: [0; 32] }, now),
            Err(VaultNativeStatus::InvalidHandle)
        );
        owner.phrase_claim(&old, now).unwrap();
        assert_eq!(
            owner.phrase_claim(&old, now),
            Err(VaultNativeStatus::Pending)
        );
        let computed = compute(payload().as_slice());
        let later = if expired { now + SESSION_TIMEOUT } else { now };
        if !expired {
            owner.cancel_handle(&old.bytes, later).unwrap();
        }
        let replacement = owner.phrase_begin(later).unwrap();
        assert_eq!(
            owner.phrase_commit(&old, computed, later).err(),
            Some(VaultNativeStatus::InvalidHandle)
        );
        assert_eq!(owner.active_handle(), Some(&replacement.bytes));
        assert!(owner.cancel_handle(&old.bytes, later).is_err());
        assert_eq!(owner.active_handle(), Some(&replacement.bytes));
    }
}

#[test]
fn stale_phrase_operations_cannot_expire_a_replacement_owner() {
    let now = Instant::now();

    let mut claim_owner = SessionOwner::default();
    let old = claim_owner.phrase_begin(now).unwrap();
    claim_owner.cancel_handle(&old.bytes, now).unwrap();
    let replacement = claim_owner.phrase_begin(now).unwrap();
    assert_eq!(
        claim_owner.phrase_claim(&old, now + SESSION_TIMEOUT),
        Err(VaultNativeStatus::InvalidHandle)
    );
    assert_eq!(claim_owner.active_handle(), Some(&replacement.bytes));
    assert_eq!(
        claim_owner.phrase_claim(&replacement, now + SESSION_TIMEOUT),
        Err(VaultNativeStatus::Expired)
    );

    let mut commit_owner = SessionOwner::default();
    let old = commit_owner.phrase_begin(now).unwrap();
    commit_owner.phrase_claim(&old, now).unwrap();
    commit_owner.cancel_handle(&old.bytes, now).unwrap();
    let replacement = commit_owner.phrase_begin(now).unwrap();
    assert_eq!(
        commit_owner
            .phrase_commit(&old, compute(payload().as_slice()), now + SESSION_TIMEOUT,)
            .err(),
        Some(VaultNativeStatus::InvalidHandle)
    );
    assert_eq!(commit_owner.active_handle(), Some(&replacement.bytes));
    assert_eq!(
        commit_owner.phrase_claim(&replacement, now + SESSION_TIMEOUT),
        Err(VaultNativeStatus::Expired)
    );

    let mut cancel_owner = SessionOwner::default();
    let old = cancel_owner.phrase_begin(now).unwrap();
    cancel_owner.cancel_handle(&old.bytes, now).unwrap();
    let replacement = cancel_owner.phrase_begin(now).unwrap();
    assert!(matches!(
        cancel_owner.cancel_handle(&old.bytes, now + SESSION_TIMEOUT),
        Err(StableError::InvalidHandle)
    ));
    assert_eq!(cancel_owner.active_handle(), Some(&replacement.bytes));
    assert!(matches!(
        cancel_owner.cancel_handle(&replacement.bytes, now + SESSION_TIMEOUT),
        Err(StableError::SessionExpired)
    ));
    assert_eq!(cancel_owner.active_handle(), None);
}

#[test]
fn ownerless_phrase_begin_reaps_only_an_expired_action_owner() {
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let expired = owner.phrase_begin(now).unwrap();
    let replacement = owner.phrase_begin(now + SESSION_TIMEOUT).unwrap();
    assert_ne!(replacement.bytes, expired.bytes);
    assert_eq!(owner.active_handle(), Some(&replacement.bytes));
}

#[test]
fn corrupted_record_and_derivation_error_are_terminal() {
    let mut corrupted = payload();
    corrupted[48] ^= 1;
    assert_eq!(
        compute(corrupted.as_slice()).err(),
        Some(VaultNativeStatus::InvalidInput)
    );
    for error in [VaultNativeStatus::InvalidInput, VaultNativeStatus::Internal] {
        let now = Instant::now();
        let mut owner = SessionOwner::default();
        let token = owner.phrase_begin(now).unwrap();
        owner.phrase_claim(&token, now).unwrap();
        assert_eq!(
            owner.phrase_commit(&token, Err(error), now).err(),
            Some(error)
        );
        assert!(matches!(owner.state, SessionState::Idle));
        assert_eq!(
            owner.phrase_claim(&token, now),
            Err(VaultNativeStatus::InvalidHandle)
        );
    }
}

#[test]
fn failed_delivery_retires_only_successful_exact_ownership() {
    let handle = VaultNativeToken { bytes: [7; 32] };
    for success in [false, true] {
        for panicked in [false, true] {
            let mut cancelled = false;
            let delivered: Result<(), _> = deliver_phrase_packet(
                if success {
                    VaultNativeStatus::Ok
                } else {
                    VaultNativeStatus::InvalidHandle
                },
                &handle,
                &[0; 48],
                |_, _| {
                    if panicked {
                        panic!("synthetic delivery failure");
                    }
                    Err(VaultNativeStatus::Unavailable)
                },
                |exact| {
                    assert_eq!(exact.bytes, handle.bytes);
                    cancelled = true;
                    VaultNativeStatus::Ok
                },
            );
            assert_eq!(cancelled, success);
            assert_eq!(
                delivered,
                Err(if panicked {
                    VaultNativeStatus::Internal
                } else {
                    VaultNativeStatus::Unavailable
                })
            );
        }
    }
    for cleaned in [
        VaultNativeStatus::Ok,
        VaultNativeStatus::InvalidHandle,
        VaultNativeStatus::Expired,
        VaultNativeStatus::Pending,
        VaultNativeStatus::Internal,
    ] {
        let delivered: Result<(), _> = deliver_phrase_packet(
            VaultNativeStatus::Ok,
            &handle,
            &[0; 48],
            |_, _| Err(VaultNativeStatus::Unavailable),
            |_| cleaned,
        );
        assert_eq!(
            delivered,
            Err(
                if matches!(
                    cleaned,
                    VaultNativeStatus::Ok
                        | VaultNativeStatus::InvalidHandle
                        | VaultNativeStatus::Expired
                ) {
                    VaultNativeStatus::Unavailable
                } else {
                    VaultNativeStatus::Internal
                }
            )
        );
    }
    let delivered: Result<(), _> = deliver_phrase_packet(
        VaultNativeStatus::Ok,
        &handle,
        &[0; 48],
        |_, _| Err(VaultNativeStatus::Unavailable),
        |_| panic!("synthetic cleanup failure"),
    );
    assert_eq!(delivered, Err(VaultNativeStatus::Internal));
}

#[test]
fn failed_delivery_of_old_words_cannot_cancel_a_replacement() {
    let now = Instant::now();
    let mut owner = SessionOwner::default();
    let old = owner.phrase_begin(now).unwrap();
    owner.phrase_claim(&old, now).unwrap();
    let words = owner
        .phrase_commit(&old, compute(payload().as_slice()), now)
        .unwrap();
    owner.cancel_handle(&old.bytes, now).unwrap();
    let replacement = owner.phrase_begin(now).unwrap();
    let delivered: Result<(), _> = deliver_phrase_packet(
        VaultNativeStatus::Ok,
        &old,
        words.as_slice(),
        |_, _| Err(VaultNativeStatus::Unavailable),
        |exact| {
            if owner.cancel_handle(&exact.bytes, now).is_err() {
                VaultNativeStatus::InvalidHandle
            } else {
                VaultNativeStatus::Ok
            }
        },
    );
    assert_eq!(delivered, Err(VaultNativeStatus::Unavailable));
    assert_eq!(owner.active_handle(), Some(&replacement.bytes));
}
