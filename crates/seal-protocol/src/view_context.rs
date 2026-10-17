use minicbor::{Decoder, Encoder, data::Type};
use sha2::{Digest as _, Sha256};

use crate::{
    AccountCapabilities, AccountCommitment, AccountExport, ActionSignature, Error,
    MAX_ACTION_SIGNATURES, Message, NetworkId, PROTOCOL_VERSION, PoolId, RequestDigest, RequestId,
    ReviewHash, SigningResponse, read_fixed, validate_pczt,
};

pub const ACCOUNT_PAIRING_ENVELOPE_KIND: u8 = 9;
pub const CONTEXT_SIGNING_REQUEST_KIND: u8 = 10;
pub const CONTEXT_SIGNING_RESPONSE_KIND: u8 = 11;
pub const MAX_ACCOUNT_PAIRING_ENVELOPE_BYTES: usize = 2 * 1024;
pub const SAPLING_DFVK_BYTES: usize = 128;

const REVIEW_CONTEXT_DOMAIN: &[u8] = b"zcash-offline-signer/review-context/v1";
const CONTEXT_REQUEST_DOMAIN: &[u8] = b"zcash-offline-signer/request-with-review-context/v1";

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct ReviewContextCommitment([u8; 32]);

impl ReviewContextCommitment {
    pub const fn new(bytes: [u8; 32]) -> Self {
        Self(bytes)
    }

    pub const fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ReviewContextCapabilities(u32);

impl ReviewContextCapabilities {
    pub const VERIFY_SAPLING_OUTPUTS_V1: u32 = 1;
    pub const KNOWN_MASK: u32 = Self::VERIFY_SAPLING_OUTPUTS_V1;

    pub fn new(bits: u32) -> Result<Self, Error> {
        if bits != Self::KNOWN_MASK {
            return Err(Error::UnsupportedReviewContextCapabilities(bits));
        }
        Ok(Self(bits))
    }

    pub const fn bits(self) -> u32 {
        self.0
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SaplingReviewContextV1 {
    pub base_account_commitment: AccountCommitment,
    pub canonical_sapling_dfvk: [u8; SAPLING_DFVK_BYTES],
    pub capabilities: ReviewContextCapabilities,
    pub review_context_commitment: ReviewContextCommitment,
}

impl SaplingReviewContextV1 {
    pub fn new(
        base_account_commitment: AccountCommitment,
        canonical_sapling_dfvk: [u8; SAPLING_DFVK_BYTES],
        capabilities: ReviewContextCapabilities,
    ) -> Result<Self, Error> {
        ReviewContextCapabilities::new(capabilities.bits())?;
        let review_context_commitment = compute_review_context_commitment(
            base_account_commitment,
            &canonical_sapling_dfvk,
            capabilities,
        )?;
        Ok(Self {
            base_account_commitment,
            canonical_sapling_dfvk,
            capabilities,
            review_context_commitment,
        })
    }

    pub(crate) fn validate(&self) -> Result<(), Error> {
        let rebuilt = Self::new(
            self.base_account_commitment,
            self.canonical_sapling_dfvk,
            self.capabilities,
        )?;
        if rebuilt.review_context_commitment != self.review_context_commitment {
            return Err(Error::ReviewContextCommitmentMismatch);
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AccountPairingEnvelopeV1 {
    pub base_account: AccountExport,
    pub review_context: Option<SaplingReviewContextV1>,
    /// Policy-enabled viewing data for this same shielded account. This is not
    /// a second account, address family choice or separate pairing QR.
    pub transparent_context: Option<AccountTransparentContextV1>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AccountTransparentContextV1 {
    pub transparent_account_pubkey: [u8; 65],
}

impl AccountTransparentContextV1 {
    pub fn new(transparent_account_pubkey: [u8; 65]) -> Result<Self, Error> {
        if !matches!(transparent_account_pubkey[32], 2 | 3) {
            return Err(Error::InvalidTransparentOperation(
                "transparent viewing context",
            ));
        }
        Ok(Self {
            transparent_account_pubkey,
        })
    }
}

impl AccountPairingEnvelopeV1 {
    pub fn new(
        base_account: AccountExport,
        review_context: Option<SaplingReviewContextV1>,
    ) -> Result<Self, Error> {
        if let Some(context) = &review_context {
            if base_account.capabilities.0 & AccountCapabilities::SIGN_SHARED_SPEND_V2 == 0 {
                return Err(Error::ReviewContextCapabilityMissing);
            }
            context.validate()?;
            if context.base_account_commitment != base_account.account_commitment {
                return Err(Error::ReviewContextAccountMismatch);
            }
        }
        Ok(Self {
            base_account,
            review_context,
            transparent_context: None,
        })
    }

    pub fn with_transparent_context(
        mut self,
        context: Option<AccountTransparentContextV1>,
    ) -> Result<Self, Error> {
        if let Some(context) = &context {
            if self.base_account.account_index != 0 {
                return Err(Error::InvalidTransparentOperation("account index"));
            }
            AccountTransparentContextV1::new(context.transparent_account_pubkey)?;
        }
        self.transparent_context = context;
        Ok(self)
    }

    pub fn operation_context_commitment(&self) -> Result<crate::OperationContextCommitment, Error> {
        crate::compute_operation_context_commitment(self)
    }

    pub(crate) fn validate(&self) -> Result<(), Error> {
        let rebuilt = Self::new(self.base_account.clone(), self.review_context.clone())?
            .with_transparent_context(self.transparent_context.clone())?;
        let base = Message::AccountExport(rebuilt.base_account).encode()?;
        let Message::AccountExport(_) = Message::decode(&base)? else {
            return Err(Error::CborShape);
        };
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ContextSigningRequest {
    pub request_id: RequestId,
    pub network: NetworkId,
    pub account_commitment: AccountCommitment,
    pub review_context_commitment: ReviewContextCommitment,
    pczt: Vec<u8>,
    pub request_digest: RequestDigest,
}

impl ContextSigningRequest {
    pub fn new(
        request_id: RequestId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        review_context_commitment: ReviewContextCommitment,
        pczt: Vec<u8>,
    ) -> Result<Self, Error> {
        validate_pczt(&pczt)?;
        let request_digest = compute_context_request_digest(
            request_id,
            network,
            account_commitment,
            review_context_commitment,
            &pczt,
        )?;
        Ok(Self {
            request_id,
            network,
            account_commitment,
            review_context_commitment,
            pczt,
            request_digest,
        })
    }

    pub fn pczt(&self) -> &[u8] {
        &self.pczt
    }

    pub fn into_pczt(self) -> Vec<u8> {
        self.pczt
    }

    pub(crate) fn validate(&self) -> Result<(), Error> {
        validate_pczt(&self.pczt)?;
        if compute_context_request_digest(
            self.request_id,
            self.network,
            self.account_commitment,
            self.review_context_commitment,
            &self.pczt,
        )? != self.request_digest
        {
            return Err(Error::RequestDigestMismatch);
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ContextSigningResponse {
    pub request_id: RequestId,
    pub account_commitment: AccountCommitment,
    pub review_context_commitment: ReviewContextCommitment,
    pub request_digest: RequestDigest,
    pub review_hash: ReviewHash,
    pub signatures: Vec<ActionSignature>,
}

impl ContextSigningResponse {
    pub fn new(
        request_id: RequestId,
        account_commitment: AccountCommitment,
        review_context_commitment: ReviewContextCommitment,
        request_digest: RequestDigest,
        review_hash: ReviewHash,
        signatures: Vec<ActionSignature>,
    ) -> Result<Self, Error> {
        let checked = SigningResponse::new(
            request_id,
            account_commitment,
            request_digest,
            review_hash,
            signatures,
        )?;
        Ok(Self {
            request_id,
            account_commitment,
            review_context_commitment,
            request_digest,
            review_hash,
            signatures: checked.signatures,
        })
    }

    pub fn verify_binding(
        &self,
        request: &ContextSigningRequest,
        review_hash: ReviewHash,
    ) -> Result<(), Error> {
        if self.request_id != request.request_id
            || self.account_commitment != request.account_commitment
            || self.review_context_commitment != request.review_context_commitment
            || self.request_digest != request.request_digest
        {
            return Err(Error::RequestBindingMismatch);
        }
        if self.review_hash != review_hash {
            return Err(Error::ReviewBindingMismatch);
        }
        Ok(())
    }

    pub fn verify_signature_locations(&self, expected: &[(PoolId, u32)]) -> Result<(), Error> {
        if self.signatures.len() != expected.len()
            || self
                .signatures
                .iter()
                .zip(expected)
                .any(|(actual, expected)| (actual.pool, actual.action_index) != *expected)
        {
            return Err(Error::SignatureSetMismatch);
        }
        Ok(())
    }

    pub(crate) fn validate(&self) -> Result<(), Error> {
        let rebuilt = Self::new(
            self.request_id,
            self.account_commitment,
            self.review_context_commitment,
            self.request_digest,
            self.review_hash,
            self.signatures.clone(),
        )?;
        if &rebuilt != self {
            return Err(Error::NonCanonicalActionOrder);
        }
        Ok(())
    }
}

pub fn compute_review_context_commitment(
    base_account_commitment: AccountCommitment,
    canonical_sapling_dfvk: &[u8; SAPLING_DFVK_BYTES],
    capabilities: ReviewContextCapabilities,
) -> Result<ReviewContextCommitment, Error> {
    ReviewContextCapabilities::new(capabilities.bits())?;
    let mut encoder = Encoder::new(Vec::new());
    encoder
        .array(4)
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .bytes(base_account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(canonical_sapling_dfvk)
        .map_err(|_| Error::CborEncode)?
        .u32(capabilities.bits())
        .map_err(|_| Error::CborEncode)?;
    Ok(ReviewContextCommitment(domain_hash(
        REVIEW_CONTEXT_DOMAIN,
        &encoder.into_writer(),
    )))
}

pub fn compute_context_request_digest(
    request_id: RequestId,
    network: NetworkId,
    account_commitment: AccountCommitment,
    review_context_commitment: ReviewContextCommitment,
    exact_pczt: &[u8],
) -> Result<RequestDigest, Error> {
    validate_pczt(exact_pczt)?;
    let mut encoder = Encoder::new(Vec::new());
    encoder
        .array(6)
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .bytes(request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u8(network as u8)
        .map_err(|_| Error::CborEncode)?
        .bytes(account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(review_context_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(exact_pczt)
        .map_err(|_| Error::CborEncode)?;
    Ok(RequestDigest(domain_hash(
        CONTEXT_REQUEST_DOMAIN,
        &encoder.into_writer(),
    )))
}

pub(crate) fn encode_pairing(
    encoder: &mut Encoder<Vec<u8>>,
    envelope: &AccountPairingEnvelopeV1,
) -> Result<(), Error> {
    let base = Message::AccountExport(envelope.base_account.clone()).encode()?;
    encoder
        .array(if envelope.transparent_context.is_some() {
            5
        } else {
            4
        })
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .u8(ACCOUNT_PAIRING_ENVELOPE_KIND)
        .map_err(|_| Error::CborEncode)?
        .bytes(&base)
        .map_err(|_| Error::CborEncode)?;
    match &envelope.review_context {
        Some(context) => {
            encoder
                .array(4)
                .map_err(|_| Error::CborEncode)?
                .bytes(context.base_account_commitment.as_bytes())
                .map_err(|_| Error::CborEncode)?
                .bytes(&context.canonical_sapling_dfvk)
                .map_err(|_| Error::CborEncode)?
                .u32(context.capabilities.bits())
                .map_err(|_| Error::CborEncode)?
                .bytes(context.review_context_commitment.as_bytes())
                .map_err(|_| Error::CborEncode)?;
        }
        None => {
            encoder.null().map_err(|_| Error::CborEncode)?;
        }
    }
    if let Some(context) = &envelope.transparent_context {
        encoder
            .array(2)
            .map_err(|_| Error::CborEncode)?
            .u8(1)
            .map_err(|_| Error::CborEncode)?
            .bytes(&context.transparent_account_pubkey)
            .map_err(|_| Error::CborEncode)?;
    }
    Ok(())
}

pub(crate) fn decode_pairing(
    decoder: &mut Decoder<'_>,
    has_transparent_context: bool,
) -> Result<AccountPairingEnvelopeV1, Error> {
    let base_bytes = decoder.bytes().map_err(|_| Error::CborDecode)?;
    let Message::AccountExport(base_account) = Message::decode(base_bytes)? else {
        return Err(Error::CborShape);
    };
    let review_context = if decoder.datatype().map_err(|_| Error::CborDecode)? == Type::Null {
        decoder.null().map_err(|_| Error::CborDecode)?;
        None
    } else {
        if decoder.array().map_err(|_| Error::CborDecode)? != Some(4) {
            return Err(Error::CborShape);
        }
        let base_account_commitment = AccountCommitment(read_fixed::<32>(decoder)?);
        let canonical_sapling_dfvk = read_fixed::<SAPLING_DFVK_BYTES>(decoder)?;
        let capabilities =
            ReviewContextCapabilities::new(decoder.u32().map_err(|_| Error::CborDecode)?)?;
        let claimed = ReviewContextCommitment(read_fixed::<32>(decoder)?);
        let context = SaplingReviewContextV1::new(
            base_account_commitment,
            canonical_sapling_dfvk,
            capabilities,
        )?;
        if context.review_context_commitment != claimed {
            return Err(Error::ReviewContextCommitmentMismatch);
        }
        Some(context)
    };
    let transparent_context = if has_transparent_context {
        if decoder.array().map_err(|_| Error::CborDecode)? != Some(2)
            || decoder.u8().map_err(|_| Error::CborDecode)? != 1
        {
            return Err(Error::CborShape);
        }
        Some(AccountTransparentContextV1::new(read_fixed::<65>(
            decoder,
        )?)?)
    } else {
        None
    };
    AccountPairingEnvelopeV1::new(base_account, review_context)?
        .with_transparent_context(transparent_context)
}

pub(crate) fn encode_request(
    encoder: &mut Encoder<Vec<u8>>,
    request: &ContextSigningRequest,
) -> Result<(), Error> {
    encoder
        .array(8)
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .u8(CONTEXT_SIGNING_REQUEST_KIND)
        .map_err(|_| Error::CborEncode)?
        .bytes(request.request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u8(request.network as u8)
        .map_err(|_| Error::CborEncode)?
        .bytes(request.account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(request.review_context_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(request.pczt())
        .map_err(|_| Error::CborEncode)?
        .bytes(request.request_digest.as_bytes())
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}

pub(crate) fn decode_request(decoder: &mut Decoder<'_>) -> Result<ContextSigningRequest, Error> {
    let request_id = RequestId(read_fixed::<32>(decoder)?);
    let network = NetworkId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?;
    let account_commitment = AccountCommitment(read_fixed::<32>(decoder)?);
    let review_context_commitment = ReviewContextCommitment(read_fixed::<32>(decoder)?);
    let pczt = decoder.bytes().map_err(|_| Error::CborDecode)?.to_vec();
    let claimed = RequestDigest(read_fixed::<32>(decoder)?);
    let request = ContextSigningRequest::new(
        request_id,
        network,
        account_commitment,
        review_context_commitment,
        pczt,
    )?;
    if request.request_digest != claimed {
        return Err(Error::RequestDigestMismatch);
    }
    Ok(request)
}

pub(crate) fn encode_response<W: minicbor::encode::Write>(
    encoder: &mut Encoder<W>,
    response: &ContextSigningResponse,
) -> Result<(), Error> {
    encoder
        .array(8)
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .u8(CONTEXT_SIGNING_RESPONSE_KIND)
        .map_err(|_| Error::CborEncode)?
        .bytes(response.request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(response.account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(response.review_context_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(response.request_digest.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(response.review_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .array(response.signatures.len() as u64)
        .map_err(|_| Error::CborEncode)?;
    for signature in &response.signatures {
        encoder
            .array(3)
            .map_err(|_| Error::CborEncode)?
            .u8(signature.pool as u8)
            .map_err(|_| Error::CborEncode)?
            .u32(signature.action_index)
            .map_err(|_| Error::CborEncode)?
            .bytes(&signature.signature)
            .map_err(|_| Error::CborEncode)?;
    }
    Ok(())
}

pub(crate) fn decode_response(decoder: &mut Decoder<'_>) -> Result<ContextSigningResponse, Error> {
    let request_id = RequestId(read_fixed::<32>(decoder)?);
    let account_commitment = AccountCommitment(read_fixed::<32>(decoder)?);
    let review_context_commitment = ReviewContextCommitment(read_fixed::<32>(decoder)?);
    let request_digest = RequestDigest(read_fixed::<32>(decoder)?);
    let review_hash = ReviewHash(read_fixed::<32>(decoder)?);
    let count = decoder
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)? as usize;
    if count == 0 || count > MAX_ACTION_SIGNATURES {
        return Err(Error::ActionSignatureCount(count));
    }
    let mut signatures = Vec::with_capacity(count);
    for _ in 0..count {
        if decoder.array().map_err(|_| Error::CborDecode)? != Some(3) {
            return Err(Error::CborShape);
        }
        signatures.push(ActionSignature {
            pool: PoolId::try_from(decoder.u8().map_err(|_| Error::CborDecode)?)?,
            action_index: decoder.u32().map_err(|_| Error::CborDecode)?,
            signature: read_fixed::<64>(decoder)?,
        });
    }
    ContextSigningResponse::new(
        request_id,
        account_commitment,
        review_context_commitment,
        request_digest,
        review_hash,
        signatures,
    )
}

fn domain_hash(domain: &[u8], canonical_cbor: &[u8]) -> [u8; 32] {
    let mut hasher = Sha256::new();
    hasher.update(domain);
    hasher.update([0]);
    hasher.update(canonical_cbor);
    hasher.finalize().into()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{AccountCapabilities, SeedFingerprint};

    fn account(network: NetworkId) -> AccountExport {
        AccountExport::new(
            network,
            0,
            SeedFingerprint::new([3; 32]),
            match network {
                NetworkId::Mainnet => "uview1test-canonical-placeholder",
                NetworkId::Testnet => "uviewtest1test-canonical-placeholder",
            }
            .to_owned(),
            AccountCapabilities::new(
                AccountCapabilities::LEGACY_ORDINARY_MASK
                    | AccountCapabilities::SIGN_SHARED_SPEND_V2,
            )
            .unwrap(),
        )
        .unwrap()
    }

    #[test]
    fn pairing_and_context_request_round_trip_on_both_networks() {
        for network in [NetworkId::Mainnet, NetworkId::Testnet] {
            let base = account(network);
            let context = SaplingReviewContextV1::new(
                base.account_commitment,
                [network as u8; SAPLING_DFVK_BYTES],
                ReviewContextCapabilities::new(
                    ReviewContextCapabilities::VERIFY_SAPLING_OUTPUTS_V1,
                )
                .unwrap(),
            )
            .unwrap();
            let envelope = Message::AccountPairingEnvelopeV1(Box::new(
                AccountPairingEnvelopeV1::new(base.clone(), Some(context.clone())).unwrap(),
            ));
            let encoded = envelope.encode().unwrap();
            assert!(encoded.len() <= MAX_ACCOUNT_PAIRING_ENVELOPE_BYTES);
            assert_eq!(Message::decode(&encoded).unwrap(), envelope);

            let request = ContextSigningRequest::new(
                RequestId::new([network as u8; 32]),
                network,
                base.account_commitment,
                context.review_context_commitment,
                vec![0xa5; 96],
            )
            .unwrap();
            let message = Message::ContextSigningRequest(request.clone());
            assert_eq!(
                Message::decode(&message.encode().unwrap()).unwrap(),
                message
            );

            let response = ContextSigningResponse::new(
                request.request_id,
                request.account_commitment,
                request.review_context_commitment,
                request.request_digest,
                ReviewHash::new([0x44; 32]),
                vec![ActionSignature {
                    pool: PoolId::Orchard,
                    action_index: 0,
                    signature: [0x55; 64],
                }],
            )
            .unwrap();
            response
                .verify_binding(&request, ReviewHash::new([0x44; 32]))
                .unwrap();
            response
                .verify_signature_locations(&[(PoolId::Orchard, 0)])
                .unwrap();
            let message = Message::ContextSigningResponse(response);
            assert_eq!(
                Message::decode(&message.encode().unwrap()).unwrap(),
                message
            );
        }
    }

    #[test]
    fn pairing_envelope_is_optional_but_context_is_bound_to_base_account() {
        let base = account(NetworkId::Testnet);
        let base_only = Message::AccountPairingEnvelopeV1(Box::new(
            AccountPairingEnvelopeV1::new(base.clone(), None).unwrap(),
        ));
        assert_eq!(
            Message::decode(&base_only.encode().unwrap()).unwrap(),
            base_only
        );

        let foreign = account(NetworkId::Mainnet);
        let context = SaplingReviewContextV1::new(
            foreign.account_commitment,
            [7; SAPLING_DFVK_BYTES],
            ReviewContextCapabilities::new(ReviewContextCapabilities::VERIFY_SAPLING_OUTPUTS_V1)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(
            AccountPairingEnvelopeV1::new(base, Some(context)),
            Err(Error::ReviewContextAccountMismatch)
        );

        let mut legacy = account(NetworkId::Testnet);
        legacy.capabilities =
            AccountCapabilities::new(AccountCapabilities::LEGACY_ORDINARY_MASK).unwrap();
        let legacy_context = SaplingReviewContextV1::new(
            legacy.account_commitment,
            [9; SAPLING_DFVK_BYTES],
            ReviewContextCapabilities::new(ReviewContextCapabilities::VERIFY_SAPLING_OUTPUTS_V1)
                .unwrap(),
        )
        .unwrap();
        assert_eq!(
            AccountPairingEnvelopeV1::new(legacy, Some(legacy_context)),
            Err(Error::ReviewContextCapabilityMissing)
        );
    }

    #[test]
    fn context_mutations_fail_closed() {
        let base = account(NetworkId::Testnet);
        let context = SaplingReviewContextV1::new(
            base.account_commitment,
            [8; SAPLING_DFVK_BYTES],
            ReviewContextCapabilities::new(ReviewContextCapabilities::VERIFY_SAPLING_OUTPUTS_V1)
                .unwrap(),
        )
        .unwrap();
        let mut replaced = context.clone();
        replaced.canonical_sapling_dfvk[0] ^= 1;
        assert_eq!(
            replaced.validate(),
            Err(Error::ReviewContextCommitmentMismatch)
        );

        let request = ContextSigningRequest::new(
            RequestId::new([1; 32]),
            NetworkId::Testnet,
            base.account_commitment,
            context.review_context_commitment,
            vec![2; 64],
        )
        .unwrap();
        let mut wrong_digest = request.clone();
        wrong_digest.review_context_commitment = ReviewContextCommitment::new([9; 32]);
        assert_eq!(wrong_digest.validate(), Err(Error::RequestDigestMismatch));

        let response = ContextSigningResponse::new(
            request.request_id,
            request.account_commitment,
            request.review_context_commitment,
            request.request_digest,
            ReviewHash::new([3; 32]),
            vec![ActionSignature {
                pool: PoolId::Ironwood,
                action_index: 1,
                signature: [4; 64],
            }],
        )
        .unwrap();
        assert_eq!(
            response.verify_signature_locations(&[(PoolId::Orchard, 1)]),
            Err(Error::SignatureSetMismatch)
        );
        let mut foreign_request = request;
        foreign_request.account_commitment = AccountCommitment::new([0xee; 32]);
        assert_eq!(
            response.verify_binding(&foreign_request, ReviewHash::new([3; 32])),
            Err(Error::RequestBindingMismatch)
        );
        assert_eq!(
            response.verify_binding(&foreign_request, ReviewHash::new([0xee; 32])),
            Err(Error::RequestBindingMismatch)
        );
        assert_eq!(
            response.verify_binding(
                &ContextSigningRequest::new(
                    response.request_id,
                    NetworkId::Testnet,
                    response.account_commitment,
                    response.review_context_commitment,
                    vec![2; 64],
                )
                .unwrap(),
                ReviewHash::new([0xee; 32]),
            ),
            Err(Error::ReviewBindingMismatch)
        );
    }

    #[test]
    fn pairing_wire_shape_and_hash_are_frozen() {
        let base = account(NetworkId::Testnet);
        let context = SaplingReviewContextV1::new(
            base.account_commitment,
            [0x5a; SAPLING_DFVK_BYTES],
            ReviewContextCapabilities::new(1).unwrap(),
        )
        .unwrap();
        let encoded = Message::AccountPairingEnvelopeV1(Box::new(
            AccountPairingEnvelopeV1::new(base, Some(context.clone())).unwrap(),
        ))
        .encode()
        .unwrap();
        assert_eq!(encoded.len(), 317);
        assert_eq!(
            <[u8; 32]>::from(Sha256::digest(&encoded)),
            [
                18, 68, 254, 30, 118, 220, 198, 77, 201, 252, 98, 170, 28, 27, 63, 220, 100, 15,
                70, 81, 147, 173, 48, 236, 230, 159, 248, 193, 96, 93, 51, 30,
            ]
        );
        assert_eq!(
            context.review_context_commitment.as_bytes(),
            &[
                151, 183, 62, 69, 232, 118, 57, 221, 166, 34, 156, 205, 36, 35, 228, 182, 55, 95,
                15, 201, 24, 175, 85, 56, 36, 166, 238, 158, 94, 64, 129, 171,
            ]
        );

        let request = ContextSigningRequest::new(
            RequestId::new([0x11; 32]),
            NetworkId::Testnet,
            account(NetworkId::Testnet).account_commitment,
            context.review_context_commitment,
            vec![0xa5; 96],
        )
        .unwrap();
        let request_bytes = Message::ContextSigningRequest(request.clone())
            .encode()
            .unwrap();
        assert_eq!(
            request.request_digest.as_bytes(),
            &[
                118, 116, 122, 208, 180, 35, 213, 95, 57, 163, 113, 180, 91, 129, 50, 86, 199, 103,
                40, 159, 181, 238, 37, 86, 127, 240, 66, 22, 158, 25, 179, 238,
            ]
        );
        assert_eq!(
            <[u8; 32]>::from(Sha256::digest(&request_bytes)),
            [
                212, 91, 193, 18, 192, 95, 234, 47, 184, 129, 31, 102, 123, 219, 213, 235, 13, 197,
                207, 218, 9, 99, 174, 182, 11, 248, 135, 70, 228, 139, 7, 118,
            ]
        );
        let response = ContextSigningResponse::new(
            request.request_id,
            request.account_commitment,
            request.review_context_commitment,
            request.request_digest,
            ReviewHash::new([0x22; 32]),
            vec![ActionSignature {
                pool: PoolId::Orchard,
                action_index: 0,
                signature: [0x33; 64],
            }],
        )
        .unwrap();
        let response_bytes = Message::ContextSigningResponse(response).encode().unwrap();
        assert_eq!(
            <[u8; 32]>::from(Sha256::digest(&response_bytes)),
            [
                225, 194, 225, 246, 226, 207, 62, 164, 109, 112, 3, 237, 104, 164, 155, 181, 206,
                81, 147, 228, 248, 227, 228, 13, 174, 108, 42, 16, 59, 248, 248, 238,
            ]
        );

        let mut wrong_shape = encoded.clone();
        wrong_shape[0] = 0x86;
        assert_eq!(Message::decode(&wrong_shape), Err(Error::CborShape));
        let mut trailing = encoded;
        trailing.push(0);
        assert_eq!(Message::decode(&trailing), Err(Error::TrailingCbor));
    }
}
