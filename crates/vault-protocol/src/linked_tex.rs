use minicbor::{Decoder, Encoder};
use sha2::{Digest as _, Sha256};
use zcash_address::{ConversionError, TryFromAddress, ZcashAddress};
use zcash_protocol::consensus::NetworkType;
use zeroize::{Zeroize, Zeroizing};

use crate::{
    AccountCommitment, EffectHash, Error, MAX_LINKED_TEX_TOTAL_PCZT_BYTES, MAX_MONEY_ZAT,
    MAX_PCZT_BYTES, MAX_TEX_ADDRESS_BYTES, NetworkId, PROTOCOL_VERSION, RequestDigest, RequestId,
    ReviewHash, SigningResponse, compute_request_digest,
    sensitive::{CountingWriter, SensitiveWriter},
};

const TEX_CONTEXT_DOMAIN: &[u8] = b"zcash-offline-signer/tex-account/v1";
const LINKED_TEX_DOMAIN: &[u8] = b"zcash-offline-signer/linked-tex/request/v1";
pub const LINKED_TEX_SIGHASH_ALL: u8 = 1;

macro_rules! digest_type {
    ($name:ident) => {
        #[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
        pub struct $name(pub [u8; 32]);
        impl $name {
            pub const fn new(bytes: [u8; 32]) -> Self {
                Self(bytes)
            }
            pub const fn as_bytes(&self) -> &[u8; 32] {
                &self.0
            }
        }
    };
}

digest_type!(TexContextCommitment);
digest_type!(LinkedTexDigest);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct TexCapabilities(pub u32);

impl TexCapabilities {
    pub const SIGN_LINKED_TEX: u32 = 1;
    pub const KNOWN_MASK: u32 = Self::SIGN_LINKED_TEX;

    pub fn new(bits: u32) -> Result<Self, Error> {
        if bits == 0 {
            return Err(Error::UnsupportedTexCapabilities(bits));
        }
        Ok(Self(bits))
    }

    pub const fn known_bits(self) -> u32 {
        self.0 & Self::KNOWN_MASK
    }

    /// Unknown bits cannot satisfy a known-feature requirement.
    pub const fn supports(self, required: u32) -> bool {
        self.known_bits() & required == required
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TexAccountExtension {
    pub network: NetworkId,
    pub account_index: u32,
    pub ordinary_account_commitment: AccountCommitment,
    pub transparent_account_pubkey: [u8; 65],
    pub capabilities: TexCapabilities,
    pub tex_context_commitment: TexContextCommitment,
}

impl TexAccountExtension {
    pub fn new(
        network: NetworkId,
        account_index: u32,
        ordinary_account_commitment: AccountCommitment,
        transparent_account_pubkey: [u8; 65],
        capabilities: TexCapabilities,
    ) -> Result<Self, Error> {
        if account_index != 0 {
            return Err(Error::InvalidTexAccountIndex(account_index));
        }
        TexCapabilities::new(capabilities.0)?;
        validate_account_pubkey(&transparent_account_pubkey)?;
        let tex_context_commitment = compute_tex_context_commitment(
            network,
            account_index,
            ordinary_account_commitment,
            &transparent_account_pubkey,
            capabilities,
        )?;
        Ok(Self {
            network,
            account_index,
            ordinary_account_commitment,
            transparent_account_pubkey,
            capabilities,
            tex_context_commitment,
        })
    }

    pub(crate) fn validate(&self) -> Result<(), Error> {
        let rebuilt = Self::new(
            self.network,
            self.account_index,
            self.ordinary_account_commitment,
            self.transparent_account_pubkey,
            self.capabilities,
        )?;
        if rebuilt.tex_context_commitment != self.tex_context_commitment {
            return Err(Error::TexContextCommitmentMismatch);
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LinkedTexFundingRequest {
    pub request_id: RequestId,
    pczt: Zeroizing<Vec<u8>>,
    pub request_digest: RequestDigest,
    pub review_hash: ReviewHash,
    pub effect_hash: EffectHash,
    pub ephemeral_index: u32,
    pub ephemeral_pubkey: [u8; 33],
    pub ephemeral_output_index: u32,
    pub ephemeral_value_zat: u64,
    pub fee_zat: u64,
    pub shielded_change_zat: u64,
}

impl LinkedTexFundingRequest {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        request_id: RequestId,
        network: NetworkId,
        account: AccountCommitment,
        pczt: Vec<u8>,
        review_hash: ReviewHash,
        effect_hash: EffectHash,
        ephemeral_index: u32,
        ephemeral_pubkey: [u8; 33],
        ephemeral_output_index: u32,
        ephemeral_value_zat: u64,
        fee_zat: u64,
        shielded_change_zat: u64,
    ) -> Result<Self, Error> {
        let mut pczt = Zeroizing::new(pczt);
        let request_digest = match (|| {
            validate_pczt(&pczt)?;
            validate_money(&[ephemeral_value_zat, fee_zat, shielded_change_zat])?;
            compute_request_digest(request_id, network, account, &pczt)
        })() {
            Ok(digest) => digest,
            Err(error) => {
                pczt.zeroize();
                #[cfg(test)]
                crate::record_pczt_constructor_cleanup(pczt.is_empty());
                return Err(error);
            }
        };
        Ok(Self {
            request_id,
            pczt,
            request_digest,
            review_hash,
            effect_hash,
            ephemeral_index,
            ephemeral_pubkey,
            ephemeral_output_index,
            ephemeral_value_zat,
            fee_zat,
            shielded_change_zat,
        })
    }
    pub fn pczt(&self) -> &[u8] {
        &self.pczt
    }

    #[cfg(test)]
    pub(crate) fn into_pczt_for_test(self) -> Zeroizing<Vec<u8>> {
        self.pczt
    }

    fn validate(&self, network: NetworkId, account: AccountCommitment) -> Result<(), Error> {
        let rebuilt = Self::new(
            self.request_id,
            network,
            account,
            self.pczt.as_slice().to_vec(),
            self.review_hash,
            self.effect_hash,
            self.ephemeral_index,
            self.ephemeral_pubkey,
            self.ephemeral_output_index,
            self.ephemeral_value_zat,
            self.fee_zat,
            self.shielded_change_zat,
        )?;
        if &rebuilt != self {
            return Err(Error::RequestDigestMismatch);
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LinkedTexPaymentRequest {
    pub request_id: RequestId,
    pczt: Zeroizing<Vec<u8>>,
    pub request_digest: RequestDigest,
    pub review_hash: ReviewHash,
    pub effect_hash: EffectHash,
    pub parent_effect_txid: [u8; 32],
    pub parent_output_index: u32,
    pub input_value_zat: u64,
    pub recipient_value_zat: u64,
    pub fee_zat: u64,
}

impl LinkedTexPaymentRequest {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        request_id: RequestId,
        network: NetworkId,
        account: AccountCommitment,
        pczt: Vec<u8>,
        review_hash: ReviewHash,
        effect_hash: EffectHash,
        parent_effect_txid: [u8; 32],
        parent_output_index: u32,
        input_value_zat: u64,
        recipient_value_zat: u64,
        fee_zat: u64,
    ) -> Result<Self, Error> {
        let mut pczt = Zeroizing::new(pczt);
        let request_digest = match (|| {
            validate_pczt(&pczt)?;
            validate_money(&[input_value_zat, recipient_value_zat, fee_zat])?;
            if recipient_value_zat == 0
                || recipient_value_zat.checked_add(fee_zat) != Some(input_value_zat)
            {
                return Err(Error::LinkedTexAmountMismatch);
            }
            compute_request_digest(request_id, network, account, &pczt)
        })() {
            Ok(digest) => digest,
            Err(error) => {
                pczt.zeroize();
                #[cfg(test)]
                crate::record_pczt_constructor_cleanup(pczt.is_empty());
                return Err(error);
            }
        };
        Ok(Self {
            request_id,
            pczt,
            request_digest,
            review_hash,
            effect_hash,
            parent_effect_txid,
            parent_output_index,
            input_value_zat,
            recipient_value_zat,
            fee_zat,
        })
    }
    pub fn pczt(&self) -> &[u8] {
        &self.pczt
    }

    #[cfg(test)]
    pub(crate) fn into_pczt_for_test(self) -> Zeroizing<Vec<u8>> {
        self.pczt
    }

    fn validate(&self, network: NetworkId, account: AccountCommitment) -> Result<(), Error> {
        let rebuilt = Self::new(
            self.request_id,
            network,
            account,
            self.pczt.as_slice().to_vec(),
            self.review_hash,
            self.effect_hash,
            self.parent_effect_txid,
            self.parent_output_index,
            self.input_value_zat,
            self.recipient_value_zat,
            self.fee_zat,
        )?;
        if &rebuilt != self {
            return Err(Error::RequestDigestMismatch);
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LinkedTexRequest {
    pub request_id: RequestId,
    pub network: NetworkId,
    pub account_commitment: AccountCommitment,
    pub tex_context_commitment: TexContextCommitment,
    pub expiry_height: u32,
    pub original_tex_address: String,
    pub recipient_p2pkh_hash: [u8; 20],
    pub funding: LinkedTexFundingRequest,
    pub payment: LinkedTexPaymentRequest,
    pub total_recipient_zat: u64,
    pub total_fee_zat: u64,
    pub total_debit_zat: u64,
    pub linked_digest: LinkedTexDigest,
}

impl LinkedTexRequest {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        request_id: RequestId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        tex_context_commitment: TexContextCommitment,
        expiry_height: u32,
        original_tex_address: String,
        recipient_p2pkh_hash: [u8; 20],
        funding: LinkedTexFundingRequest,
        payment: LinkedTexPaymentRequest,
    ) -> Result<Self, Error> {
        validate_tex_address(network, &original_tex_address)?;
        funding.validate(network, account_commitment)?;
        payment.validate(network, account_commitment)?;
        if funding.request_id == payment.request_id {
            return Err(Error::LinkedTexBindingMismatch);
        }
        let bytes = funding
            .pczt
            .len()
            .checked_add(payment.pczt.len())
            .ok_or(Error::LinkedTexPcztBytes(usize::MAX))?;
        if bytes > MAX_LINKED_TEX_TOTAL_PCZT_BYTES {
            return Err(Error::LinkedTexPcztBytes(bytes));
        }
        if funding.ephemeral_value_zat != payment.input_value_zat
            || funding.ephemeral_output_index != payment.parent_output_index
        {
            return Err(Error::LinkedTexBindingMismatch);
        }
        let total_recipient_zat = payment.recipient_value_zat;
        let total_fee_zat = funding
            .fee_zat
            .checked_add(payment.fee_zat)
            .filter(|v| *v <= MAX_MONEY_ZAT)
            .ok_or(Error::LinkedTexAmountMismatch)?;
        let total_debit_zat = total_recipient_zat
            .checked_add(total_fee_zat)
            .filter(|v| *v <= MAX_MONEY_ZAT)
            .ok_or(Error::LinkedTexAmountMismatch)?;
        let linked_digest = compute_linked_digest(
            request_id,
            network,
            account_commitment,
            tex_context_commitment,
            expiry_height,
            &original_tex_address,
            &recipient_p2pkh_hash,
            &funding,
            &payment,
            total_recipient_zat,
            total_fee_zat,
            total_debit_zat,
        )?;
        Ok(Self {
            request_id,
            network,
            account_commitment,
            tex_context_commitment,
            expiry_height,
            original_tex_address,
            recipient_p2pkh_hash,
            funding,
            payment,
            total_recipient_zat,
            total_fee_zat,
            total_debit_zat,
            linked_digest,
        })
    }

    pub(crate) fn validate(&self) -> Result<(), Error> {
        let rebuilt = Self::new(
            self.request_id,
            self.network,
            self.account_commitment,
            self.tex_context_commitment,
            self.expiry_height,
            self.original_tex_address.clone(),
            self.recipient_p2pkh_hash,
            self.funding.clone(),
            self.payment.clone(),
        )?;
        if rebuilt != *self {
            return Err(Error::LinkedTexDigestMismatch);
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransparentDerSignature(Vec<u8>);

impl Drop for TransparentDerSignature {
    fn drop(&mut self) {
        self.0.zeroize();
        #[cfg(test)]
        crate::record_der_signature_drop(self.0.is_empty());
    }
}

impl TransparentDerSignature {
    pub fn new(bytes: Vec<u8>) -> Result<Self, Error> {
        let mut bytes = Zeroizing::new(bytes);
        if !(8..=73).contains(&bytes.len()) || bytes.first() != Some(&0x30) {
            bytes.zeroize();
            #[cfg(test)]
            crate::record_der_signature_constructor_cleanup(bytes.is_empty());
            return Err(Error::InvalidTransparentSignature);
        }
        Ok(Self(std::mem::take(&mut *bytes)))
    }
    pub fn as_bytes(&self) -> &[u8] {
        &self.0
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LinkedTexPaymentResponse {
    pub request_id: RequestId,
    pub request_digest: RequestDigest,
    pub review_hash: ReviewHash,
    pub effect_hash: EffectHash,
    pub input_index: u32,
    pub sighash_type: u8,
    pub signature: TransparentDerSignature,
}

impl LinkedTexPaymentResponse {
    pub fn new(request: &LinkedTexPaymentRequest, signature: Vec<u8>) -> Result<Self, Error> {
        Ok(Self {
            request_id: request.request_id,
            request_digest: request.request_digest,
            review_hash: request.review_hash,
            effect_hash: request.effect_hash,
            input_index: 0,
            sighash_type: LINKED_TEX_SIGHASH_ALL,
            signature: TransparentDerSignature::new(signature)?,
        })
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct LinkedTexResponse {
    pub request_id: RequestId,
    pub account_commitment: AccountCommitment,
    pub tex_context_commitment: TexContextCommitment,
    pub linked_digest: LinkedTexDigest,
    pub funding: SigningResponse,
    pub payment: LinkedTexPaymentResponse,
}

impl LinkedTexResponse {
    pub fn new(
        request: &LinkedTexRequest,
        funding: SigningResponse,
        payment: LinkedTexPaymentResponse,
    ) -> Result<Self, Error> {
        let value = Self {
            request_id: request.request_id,
            account_commitment: request.account_commitment,
            tex_context_commitment: request.tex_context_commitment,
            linked_digest: request.linked_digest,
            funding,
            payment,
        };
        value.verify_binding(request)?;
        Ok(value)
    }
    pub fn verify_binding(&self, request: &LinkedTexRequest) -> Result<(), Error> {
        if self.request_id != request.request_id
            || self.account_commitment != request.account_commitment
            || self.tex_context_commitment != request.tex_context_commitment
            || self.linked_digest != request.linked_digest
            || self.funding.request_id != request.funding.request_id
            || self.funding.account_commitment != request.account_commitment
            || self.funding.request_digest != request.funding.request_digest
            || self.funding.review_hash != request.funding.review_hash
            || self.payment.request_id != request.payment.request_id
            || self.payment.request_digest != request.payment.request_digest
            || self.payment.review_hash != request.payment.review_hash
            || self.payment.effect_hash != request.payment.effect_hash
            || self.payment.input_index != 0
            || self.payment.sighash_type != LINKED_TEX_SIGHASH_ALL
        {
            return Err(Error::LinkedTexBindingMismatch);
        }
        Ok(())
    }
    pub(crate) fn validate(&self) -> Result<(), Error> {
        let rebuilt_funding = SigningResponse::new(
            self.funding.request_id,
            self.funding.account_commitment,
            self.funding.request_digest,
            self.funding.review_hash,
            self.funding.signatures.clone(),
        )?;
        if rebuilt_funding != self.funding {
            return Err(Error::LinkedTexBindingMismatch);
        }
        if self.payment.input_index != 0 || self.payment.sighash_type != LINKED_TEX_SIGHASH_ALL {
            return Err(Error::InvalidTransparentSignature);
        }
        TransparentDerSignature::new(self.payment.signature.0.clone())?;
        Ok(())
    }
}

pub(crate) fn encode_account_extension<W: minicbor::encode::Write>(
    e: &mut Encoder<W>,
    v: &TexAccountExtension,
) -> Result<(), Error> {
    e.array(8)
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .u8(6)
        .map_err(|_| Error::CborEncode)?
        .u8(v.network as u8)
        .map_err(|_| Error::CborEncode)?
        .u32(v.account_index)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.ordinary_account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(&v.transparent_account_pubkey)
        .map_err(|_| Error::CborEncode)?
        .u32(v.capabilities.0)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.tex_context_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}

pub(crate) fn decode_account_extension(d: &mut Decoder<'_>) -> Result<TexAccountExtension, Error> {
    let network = NetworkId::try_from(d.u8().map_err(|_| Error::CborDecode)?)?;
    let account_index = d.u32().map_err(|_| Error::CborDecode)?;
    let account = AccountCommitment(read_fixed(d)?);
    let pubkey = read_fixed(d)?;
    let caps = TexCapabilities::new(d.u32().map_err(|_| Error::CborDecode)?)?;
    let claimed = TexContextCommitment(read_fixed(d)?);
    let value = TexAccountExtension::new(network, account_index, account, pubkey, caps)?;
    if value.tex_context_commitment != claimed {
        return Err(Error::TexContextCommitmentMismatch);
    }
    Ok(value)
}

pub(crate) fn encode_request<W: minicbor::encode::Write>(
    e: &mut Encoder<W>,
    v: &LinkedTexRequest,
) -> Result<(), Error> {
    e.array(14)
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .u8(7)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u8(v.network as u8)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.tex_context_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u32(v.expiry_height)
        .map_err(|_| Error::CborEncode)?
        .str(&v.original_tex_address)
        .map_err(|_| Error::CborEncode)?
        .bytes(&v.recipient_p2pkh_hash)
        .map_err(|_| Error::CborEncode)?;
    encode_funding(e, &v.funding)?;
    encode_payment(e, &v.payment)?;
    e.u64(v.total_recipient_zat)
        .map_err(|_| Error::CborEncode)?
        .u64(v.total_fee_zat)
        .map_err(|_| Error::CborEncode)?
        .u64(v.total_debit_zat)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.linked_digest.as_bytes())
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}

pub(crate) fn decode_request(d: &mut Decoder<'_>) -> Result<LinkedTexRequest, Error> {
    let id = RequestId(read_fixed(d)?);
    let network = NetworkId::try_from(d.u8().map_err(|_| Error::CborDecode)?)?;
    let account = AccountCommitment(read_fixed(d)?);
    let context = TexContextCommitment(read_fixed(d)?);
    let expiry = d.u32().map_err(|_| Error::CborDecode)?;
    let tex = d.str().map_err(|_| Error::CborDecode)?.to_owned();
    let hash = read_fixed(d)?;
    let funding = decode_funding(d, network, account)?;
    let payment = decode_payment(d, network, account)?;
    let recipient = d.u64().map_err(|_| Error::CborDecode)?;
    let fee = d.u64().map_err(|_| Error::CborDecode)?;
    let debit = d.u64().map_err(|_| Error::CborDecode)?;
    let digest = LinkedTexDigest(read_fixed(d)?);
    let value = LinkedTexRequest::new(
        id, network, account, context, expiry, tex, hash, funding, payment,
    )?;
    if (
        value.total_recipient_zat,
        value.total_fee_zat,
        value.total_debit_zat,
    ) != (recipient, fee, debit)
    {
        return Err(Error::LinkedTexAmountMismatch);
    }
    if value.linked_digest != digest {
        return Err(Error::LinkedTexDigestMismatch);
    }
    Ok(value)
}

pub(crate) fn encode_response<W: minicbor::encode::Write>(
    e: &mut Encoder<W>,
    v: &LinkedTexResponse,
) -> Result<(), Error> {
    e.array(8)
        .map_err(|_| Error::CborEncode)?
        .u8(PROTOCOL_VERSION)
        .map_err(|_| Error::CborEncode)?
        .u8(8)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.tex_context_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.linked_digest.as_bytes())
        .map_err(|_| Error::CborEncode)?;
    encode_signing_response(e, &v.funding)?;
    encode_payment_response(e, &v.payment)?;
    Ok(())
}

pub(crate) fn decode_response(d: &mut Decoder<'_>) -> Result<LinkedTexResponse, Error> {
    Ok(LinkedTexResponse {
        request_id: RequestId(read_fixed(d)?),
        account_commitment: AccountCommitment(read_fixed(d)?),
        tex_context_commitment: TexContextCommitment(read_fixed(d)?),
        linked_digest: LinkedTexDigest(read_fixed(d)?),
        funding: decode_signing_response(d)?,
        payment: decode_payment_response(d)?,
    })
}

fn encode_funding<W: minicbor::encode::Write>(
    e: &mut Encoder<W>,
    v: &LinkedTexFundingRequest,
) -> Result<(), Error> {
    e.array(11)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(&v.pczt)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.request_digest.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.review_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.effect_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u32(v.ephemeral_index)
        .map_err(|_| Error::CborEncode)?
        .bytes(&v.ephemeral_pubkey)
        .map_err(|_| Error::CborEncode)?
        .u32(v.ephemeral_output_index)
        .map_err(|_| Error::CborEncode)?
        .u64(v.ephemeral_value_zat)
        .map_err(|_| Error::CborEncode)?
        .u64(v.fee_zat)
        .map_err(|_| Error::CborEncode)?
        .u64(v.shielded_change_zat)
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}
fn decode_funding(
    d: &mut Decoder<'_>,
    n: NetworkId,
    a: AccountCommitment,
) -> Result<LinkedTexFundingRequest, Error> {
    if d.array().map_err(|_| Error::CborDecode)? != Some(11) {
        return Err(Error::CborShape);
    }
    let id = RequestId(read_fixed(d)?);
    let pczt = d.bytes().map_err(|_| Error::CborDecode)?;
    let claimed = RequestDigest(read_fixed(d)?);
    let r = ReviewHash(read_fixed(d)?);
    let effect = EffectHash(read_fixed(d)?);
    let index = d.u32().map_err(|_| Error::CborDecode)?;
    let pk = read_fixed(d)?;
    let oi = d.u32().map_err(|_| Error::CborDecode)?;
    let value = d.u64().map_err(|_| Error::CborDecode)?;
    let fee = d.u64().map_err(|_| Error::CborDecode)?;
    let change = d.u64().map_err(|_| Error::CborDecode)?;
    let v = LinkedTexFundingRequest::new(
        id,
        n,
        a,
        pczt.to_vec(),
        r,
        effect,
        index,
        pk,
        oi,
        value,
        fee,
        change,
    )?;
    if v.request_digest != claimed {
        return Err(Error::RequestDigestMismatch);
    }
    Ok(v)
}
fn encode_payment<W: minicbor::encode::Write>(
    e: &mut Encoder<W>,
    v: &LinkedTexPaymentRequest,
) -> Result<(), Error> {
    e.array(10)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(&v.pczt)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.request_digest.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.review_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.effect_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(&v.parent_effect_txid)
        .map_err(|_| Error::CborEncode)?
        .u32(v.parent_output_index)
        .map_err(|_| Error::CborEncode)?
        .u64(v.input_value_zat)
        .map_err(|_| Error::CborEncode)?
        .u64(v.recipient_value_zat)
        .map_err(|_| Error::CborEncode)?
        .u64(v.fee_zat)
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}
fn decode_payment(
    d: &mut Decoder<'_>,
    n: NetworkId,
    a: AccountCommitment,
) -> Result<LinkedTexPaymentRequest, Error> {
    if d.array().map_err(|_| Error::CborDecode)? != Some(10) {
        return Err(Error::CborShape);
    }
    let id = RequestId(read_fixed(d)?);
    let pczt = d.bytes().map_err(|_| Error::CborDecode)?;
    let claimed = RequestDigest(read_fixed(d)?);
    let r = ReviewHash(read_fixed(d)?);
    let effect = EffectHash(read_fixed(d)?);
    let txid = read_fixed(d)?;
    let oi = d.u32().map_err(|_| Error::CborDecode)?;
    let input = d.u64().map_err(|_| Error::CborDecode)?;
    let recipient = d.u64().map_err(|_| Error::CborDecode)?;
    let fee = d.u64().map_err(|_| Error::CborDecode)?;
    let v = LinkedTexPaymentRequest::new(
        id,
        n,
        a,
        pczt.to_vec(),
        r,
        effect,
        txid,
        oi,
        input,
        recipient,
        fee,
    )?;
    if v.request_digest != claimed {
        return Err(Error::RequestDigestMismatch);
    }
    Ok(v)
}
fn encode_signing_response<W: minicbor::encode::Write>(
    e: &mut Encoder<W>,
    v: &SigningResponse,
) -> Result<(), Error> {
    e.array(5)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.request_digest.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.review_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.account_commitment.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .array(v.signatures.len() as u64)
        .map_err(|_| Error::CborEncode)?;
    for s in &v.signatures {
        e.array(3)
            .map_err(|_| Error::CborEncode)?
            .u8(s.pool as u8)
            .map_err(|_| Error::CborEncode)?
            .u32(s.action_index)
            .map_err(|_| Error::CborEncode)?
            .bytes(&s.signature)
            .map_err(|_| Error::CborEncode)?;
    }
    Ok(())
}
fn decode_signing_response(d: &mut Decoder<'_>) -> Result<SigningResponse, Error> {
    if d.array().map_err(|_| Error::CborDecode)? != Some(5) {
        return Err(Error::CborShape);
    }
    let id = RequestId(read_fixed(d)?);
    let digest = RequestDigest(read_fixed(d)?);
    let review = ReviewHash(read_fixed(d)?);
    let account = AccountCommitment(read_fixed(d)?);
    let count = usize::try_from(
        d.array()
            .map_err(|_| Error::CborDecode)?
            .ok_or(Error::IndefiniteCbor)?,
    )
    .map_err(|_| Error::ActionSignatureCount(usize::MAX))?;
    if count == 0 || count > crate::MAX_ACTION_SIGNATURES {
        return Err(Error::ActionSignatureCount(count));
    }
    let mut sigs = Vec::with_capacity(count);
    for _ in 0..count {
        if d.array().map_err(|_| Error::CborDecode)? != Some(3) {
            return Err(Error::CborShape);
        }
        sigs.push(crate::ActionSignature {
            pool: crate::PoolId::try_from(d.u8().map_err(|_| Error::CborDecode)?)?,
            action_index: d.u32().map_err(|_| Error::CborDecode)?,
            signature: read_fixed(d)?,
        });
    }
    SigningResponse::new(id, account, digest, review, sigs)
}
fn encode_payment_response<W: minicbor::encode::Write>(
    e: &mut Encoder<W>,
    v: &LinkedTexPaymentResponse,
) -> Result<(), Error> {
    e.array(7)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.request_id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.request_digest.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.review_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(v.effect_hash.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u32(v.input_index)
        .map_err(|_| Error::CborEncode)?
        .u8(v.sighash_type)
        .map_err(|_| Error::CborEncode)?
        .bytes(v.signature.as_bytes())
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}
fn decode_payment_response(d: &mut Decoder<'_>) -> Result<LinkedTexPaymentResponse, Error> {
    if d.array().map_err(|_| Error::CborDecode)? != Some(7) {
        return Err(Error::CborShape);
    }
    let v = LinkedTexPaymentResponse {
        request_id: RequestId(read_fixed(d)?),
        request_digest: RequestDigest(read_fixed(d)?),
        review_hash: ReviewHash(read_fixed(d)?),
        effect_hash: EffectHash(read_fixed(d)?),
        input_index: d.u32().map_err(|_| Error::CborDecode)?,
        sighash_type: d.u8().map_err(|_| Error::CborDecode)?,
        signature: TransparentDerSignature::new(
            d.bytes().map_err(|_| Error::CborDecode)?.to_vec(),
        )?,
    };
    if v.input_index != 0 || v.sighash_type != LINKED_TEX_SIGHASH_ALL {
        return Err(Error::InvalidTransparentSignature);
    }
    Ok(v)
}

fn compute_tex_context_commitment(
    network: NetworkId,
    index: u32,
    account: AccountCommitment,
    pubkey: &[u8; 65],
    caps: TexCapabilities,
) -> Result<TexContextCommitment, Error> {
    let mut e = Encoder::new(Vec::new());
    e.array(5)
        .map_err(|_| Error::CborEncode)?
        .u8(network as u8)
        .map_err(|_| Error::CborEncode)?
        .u32(index)
        .map_err(|_| Error::CborEncode)?
        .bytes(account.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(pubkey)
        .map_err(|_| Error::CborEncode)?
        .u32(caps.0)
        .map_err(|_| Error::CborEncode)?;
    Ok(TexContextCommitment(domain_hash(
        TEX_CONTEXT_DOMAIN,
        &e.into_writer(),
    )))
}
#[allow(clippy::too_many_arguments)]
fn compute_linked_digest(
    id: RequestId,
    n: NetworkId,
    a: AccountCommitment,
    c: TexContextCommitment,
    expiry: u32,
    tex: &str,
    hash: &[u8; 20],
    funding: &LinkedTexFundingRequest,
    payment: &LinkedTexPaymentRequest,
    recipient: u64,
    fee: u64,
    debit: u64,
) -> Result<LinkedTexDigest, Error> {
    let mut counter = Encoder::new(CountingWriter::default());
    encode_linked_digest_preimage(
        &mut counter,
        id,
        n,
        a,
        c,
        expiry,
        tex,
        hash,
        funding,
        payment,
        recipient,
        fee,
        debit,
    )?;
    let measured = counter.into_writer().len();
    let mut encoder = Encoder::new(SensitiveWriter::with_capacity(measured));
    encode_linked_digest_preimage(
        &mut encoder,
        id,
        n,
        a,
        c,
        expiry,
        tex,
        hash,
        funding,
        payment,
        recipient,
        fee,
        debit,
    )?;
    let preimage = encoder
        .into_writer()
        .finish()
        .map_err(|_| Error::CborEncode)?;
    Ok(LinkedTexDigest(domain_hash(LINKED_TEX_DOMAIN, &preimage)))
}

#[allow(clippy::too_many_arguments)]
fn encode_linked_digest_preimage<W: minicbor::encode::Write>(
    e: &mut Encoder<W>,
    id: RequestId,
    n: NetworkId,
    a: AccountCommitment,
    c: TexContextCommitment,
    expiry: u32,
    tex: &str,
    hash: &[u8; 20],
    funding: &LinkedTexFundingRequest,
    payment: &LinkedTexPaymentRequest,
    recipient: u64,
    fee: u64,
    debit: u64,
) -> Result<(), Error> {
    e.array(12)
        .map_err(|_| Error::CborEncode)?
        .bytes(id.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u8(n as u8)
        .map_err(|_| Error::CborEncode)?
        .bytes(a.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .bytes(c.as_bytes())
        .map_err(|_| Error::CborEncode)?
        .u32(expiry)
        .map_err(|_| Error::CborEncode)?
        .str(tex)
        .map_err(|_| Error::CborEncode)?
        .bytes(hash)
        .map_err(|_| Error::CborEncode)?;
    encode_funding(e, funding)?;
    encode_payment(e, payment)?;
    e.u64(recipient)
        .map_err(|_| Error::CborEncode)?
        .u64(fee)
        .map_err(|_| Error::CborEncode)?
        .u64(debit)
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}
fn domain_hash(domain: &[u8], bytes: &[u8]) -> [u8; 32] {
    let mut h = Sha256::new();
    h.update(domain);
    h.update([0]);
    h.update(bytes);
    h.finalize().into()
}
fn validate_account_pubkey(bytes: &[u8; 65]) -> Result<(), Error> {
    if bytes[..32].iter().all(|b| *b == 0) || !matches!(bytes[32], 2 | 3) {
        Err(Error::InvalidTexAccountPubKey)
    } else {
        Ok(())
    }
}
struct TexAddress;

impl TryFromAddress for TexAddress {
    type Error = core::convert::Infallible;

    fn try_from_tex(
        _network: NetworkType,
        _data: [u8; 20],
    ) -> Result<Self, ConversionError<Self::Error>> {
        Ok(Self)
    }
}

fn validate_tex_address(network: NetworkId, value: &str) -> Result<(), Error> {
    if value.is_empty() || value.len() > MAX_TEX_ADDRESS_BYTES || !value.is_ascii() {
        return Err(Error::InvalidTexAddress);
    }
    let expected_network = match network {
        NetworkId::Mainnet => NetworkType::Main,
        NetworkId::Testnet => NetworkType::Test,
    };
    let parsed = ZcashAddress::try_from_encoded(value).map_err(|_| Error::InvalidTexAddress)?;
    if parsed.encode() != value
        || parsed
            .convert_if_network::<TexAddress>(expected_network)
            .is_err()
    {
        return Err(Error::InvalidTexAddress);
    }
    Ok(())
}
fn validate_pczt(value: &[u8]) -> Result<(), Error> {
    if value.is_empty() {
        Err(Error::EmptyPczt)
    } else if value.len() > MAX_PCZT_BYTES {
        Err(Error::PcztTooLarge(value.len()))
    } else {
        Ok(())
    }
}
fn validate_money(values: &[u64]) -> Result<(), Error> {
    if values.iter().any(|v| *v > MAX_MONEY_ZAT) {
        Err(Error::LinkedTexAmountMismatch)
    } else {
        Ok(())
    }
}
fn read_fixed<const N: usize>(d: &mut Decoder<'_>) -> Result<[u8; N], Error> {
    d.bytes()
        .map_err(|_| Error::CborDecode)?
        .try_into()
        .map_err(|_| Error::InvalidFixedLength { expected: N })
}
