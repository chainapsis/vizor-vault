//! Names every item in the book's API reference, so that a renamed or removed
//! item breaks this build instead of misleading a reader.

#![allow(unused_imports)]

use vault_core::{
    AccountContext, SupportedConsensusBranch,
    address_check::{
        AddressVerdict, recognize_address, verify_address, verify_address_with_prepared_pq,
    },
    signing_account::SigningAccountContext,
    signing_round_verification::{
        PreparedCustodyFreeRound, SigningRoundLimits, SigningRoundPrepareError,
        SigningRoundVerificationError, VerifiedCustodyFreeRound, prepare_request,
    },
    spend::{SpendPolicy, SpendReview, SpendScope},
};
use vault_protocol::{
    AccountCommitment, AccountExport, ActionSignature, Error, Message, MessageKind, NetworkId,
    PoolId, QrFrameEncoder, QrReassembler, RequestId, ScopedSaplingProofKey, SeedFingerprint,
    SigningRequest, frame_kind,
    logical_manifest::LogicalOperationId,
    pq_keys::AccountPqKeys,
    signing_limits,
    signing_round::{
        SigningRoundRequest, SigningRoundRequestChild, SigningRoundRequestReassembler,
        SigningRoundResponse, SigningRoundResponseReassembler,
    },
};

#[test]
fn documented_methods_exist() {
    let _ = (
        Message::decode_for_kind,
        Message::encode,
        Message::encode_sensitive,
        AccountPqKeys::binding_digest,
        AccountPqKeys::binding_signature,
        SigningRequest::new,
        SigningRoundRequestChild::new,
        SigningRoundRequest::new,
        SigningRoundRequest::encode,
        SigningRoundRequest::decode,
    );
    let _ = (
        SigningRoundResponse::children,
        SigningRoundResponse::sapling_proof_keys,
        SigningRoundResponse::encode_sensitive,
        SigningRoundResponse::verify_binding,
        QrFrameEncoder::for_signing_round_request,
        QrFrameEncoder::fragment_count,
        QrFrameEncoder::frame_with_sequence,
        QrFrameEncoder::packing,
        QrFrameEncoder::with_packing,
        QrReassembler::new_for,
        QrReassembler::new_untimed_for,
        SigningRoundResponseReassembler::for_pending_untimed,
    );
    let _ = (
        SigningAccountContext::from_account_export,
        SigningAccountContext::account_context,
        SigningAccountContext::validate_member,
        AccountContext::orchard_receive_address,
        AccountContext::transparent_account_pubkey,
        SigningRoundLimits::for_signing_request,
        PreparedCustodyFreeRound::review,
        PreparedCustodyFreeRound::requires_bonsai,
        PreparedCustodyFreeRound::response_projection,
        PreparedCustodyFreeRound::verify_response,
        SupportedConsensusBranch::from_pczt,
        SpendPolicy::provisional_exact,
    );
    assert_eq!(MessageKind::Account as u32, 1);
    assert_eq!(MessageKind::RoundRequest as u32, 4);
    assert_eq!(MessageKind::RoundResponse as u32, 5);
}
