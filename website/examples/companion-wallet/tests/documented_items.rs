//! Names every SDK item the guide mentions outside its samples, so that a
//! renamed or removed item breaks this build instead of misleading a reader.

use pczt::{
    roles::{
        redactor::{Redactor, orchard::OrchardRedactor},
        signer::Signer,
    },
    v3,
};
use vizor_vault_core::{
    signing_account::SigningAccountContext,
    signing_round_verification::{
        PreparedCustodyFreeRound, SigningRoundPrepareError as Prepare, SigningRoundReview,
        SigningRoundVerificationError as Verify,
    },
    spend::{SpendError, SpendReview, ValidatedSpend},
};
use vizor_vault_protocol::{
    AccountExport, MessageKind, frame_kind, reserved_pczt_prefix,
    signing_round::SigningRoundResponse,
};

#[test]
fn an_unrelated_code_is_unknown() {
    assert_eq!(frame_kind(b"https://example.com"), MessageKind::Unknown);
}

#[test]
fn documented_items_exist() {
    let _ = (
        PreparedCustodyFreeRound::review,
        SigningRoundReview::fee_above_standard,
        PreparedCustodyFreeRound::member_reviews,
        PreparedCustodyFreeRound::response_projection,
        PreparedCustodyFreeRound::verify_response,
        SigningRoundResponse::verify_binding,
        SigningAccountContext::verified_quantum_safe_key,
        SigningAccountContext::validate_member,
        ValidatedSpend::effect_hash,
        Signer::append_transparent_signature,
        Signer::apply_sapling_signature,
        v3::Pczt::apply_ironwood_signature,
    );
    let _ = |compact: pczt::Pczt| {
        let clear = |mut bundle: OrchardRedactor<'_>| {
            bundle.redact_action(0, |mut action| action.clear_spend_fvk());
        };
        Redactor::new(compact)
            .redact_orchard_with(clear)
            .redact_ironwood_with(clear)
            .finish()
    };
    let _ = |mut transaction: v3::Pczt| {
        let _ = transaction.sign_legacy_external([], |_, _| Ok::<_, ()>(vec![]));
        let _ = transaction.sign_bonsai(|_| Ok::<_, ()>(None));
    };
    assert_eq!(reserved_pczt_prefix(), "vv:");
    let _ = |account: &AccountExport, review: &SpendReview| {
        let _ = (&account.account_commitment, &account.seed_fingerprint);
        let _ = (review.effect_hash, review.shielded_sighash);
    };
    let _ = |error: SpendError| {
        [
            Prepare::ExpiryOutOfRange,
            Prepare::InvalidTransaction(error),
            Prepare::Validation,
            Prepare::Graph,
        ]
    };
    let _ = [
        Verify::Binding,
        Verify::Coordinates,
        Verify::Signature,
        Verify::Protocol,
        Verify::ResourceLimit,
    ];
}
