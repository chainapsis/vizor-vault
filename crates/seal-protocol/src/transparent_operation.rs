//! Bounded account context and one- or two-transaction signing operations.

use minicbor::{Decoder, Encoder, data::Type};
use sha2::{Digest, Sha256};

use crate::{
    AccountCommitment, AccountPairingEnvelopeV1, Error, MAX_ACCOUNT_PAIRING_ENVELOPE_BYTES,
    MAX_ACTION_SIGNATURES, MAX_PCZT_BYTES, Message, NetworkId, PROTOCOL_VERSION, RequestId,
    ReviewHash, SigningResponse, read_fixed, validate_pczt,
};

pub const TRANSPARENT_OPERATION_ACCOUNT_KIND: u8 = 14;
pub const TRANSPARENT_OPERATION_REQUEST_KIND: u8 = 15;
pub const TRANSPARENT_OPERATION_RESPONSE_KIND: u8 = 16;
pub const MAX_OPERATION_TRANSACTIONS: usize = 2;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct OperationContextCommitment(pub [u8; 32]);

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct OperationDigest(pub [u8; 32]);

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransparentOperationAccount {
    pub pairing: AccountPairingEnvelopeV1,
    pub transparent_account_pubkey: [u8; 65],
    pub context_commitment: OperationContextCommitment,
}

impl TransparentOperationAccount {
    pub fn new(
        pairing: AccountPairingEnvelopeV1,
        transparent_account_pubkey: [u8; 65],
    ) -> Result<Self, Error> {
        if pairing.base_account.account_index != 0 {
            return Err(invalid("account index"));
        }
        let base = Message::AccountPairingEnvelopeV1(Box::new(pairing.clone())).encode()?;
        // AccountPubKey serialization is chain code followed by compressed key.
        if !matches!(transparent_account_pubkey[32], 2 | 3) {
            return Err(invalid("transparent account key"));
        }
        let mut hash = Sha256::new();
        hash.update(b"zcash-offline-signer/transparent-operation-account/v1\0");
        hash.update((base.len() as u32).to_be_bytes());
        hash.update(&base);
        hash.update(transparent_account_pubkey);
        Ok(Self {
            pairing,
            transparent_account_pubkey,
            context_commitment: OperationContextCommitment(hash.finalize().into()),
        })
    }

    pub(crate) fn validate(&self) -> Result<(), Error> {
        if Self::new(self.pairing.clone(), self.transparent_account_pubkey)? != *self {
            return Err(invalid("account context commitment"));
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct OperationTransaction {
    pub request_id: RequestId,
    pczt: Vec<u8>,
}

impl OperationTransaction {
    pub fn new(request_id: RequestId, pczt: Vec<u8>) -> Result<Self, Error> {
        validate_pczt(&pczt)?;
        Ok(Self { request_id, pczt })
    }

    pub fn pczt(&self) -> &[u8] {
        &self.pczt
    }
}

/// An exact parent-output / child-input reference, never an ownership assertion.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct OperationEdge {
    pub parent_output_index: u32,
    pub child_input_index: u32,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransparentOperationRequest {
    pub operation_id: RequestId,
    pub network: NetworkId,
    pub account_commitment: AccountCommitment,
    pub context_commitment: OperationContextCommitment,
    pub transactions: Vec<OperationTransaction>,
    pub edge: Option<OperationEdge>,
    /// An optional source restriction. It cannot replace the actual output script.
    pub tex_recipient: Option<String>,
    pub operation_digest: OperationDigest,
}

impl TransparentOperationRequest {
    pub fn new(
        operation_id: RequestId,
        network: NetworkId,
        account_commitment: AccountCommitment,
        context_commitment: OperationContextCommitment,
        transactions: Vec<OperationTransaction>,
        edge: Option<OperationEdge>,
        tex_recipient: Option<String>,
    ) -> Result<Self, Error> {
        if !(1..=MAX_OPERATION_TRANSACTIONS).contains(&transactions.len())
            || (transactions.len() == 2) != edge.is_some()
        {
            return Err(invalid("transaction count or edge"));
        }
        let mut bytes = 0usize;
        for (index, item) in transactions.iter().enumerate() {
            validate_pczt(item.pczt())?;
            bytes = bytes
                .checked_add(item.pczt.len())
                .ok_or(invalid("PCZT bytes"))?;
            if transactions[..index]
                .iter()
                .any(|other| other.request_id == item.request_id)
            {
                return Err(invalid("duplicate transaction identity"));
            }
        }
        if bytes > MAX_PCZT_BYTES {
            return Err(invalid("combined PCZT bytes"));
        }
        // Only a bounded source string at the codec layer. The semantic owner
        // verifies the network, checksum and exact P2PKH script independently.
        if let Some(address) = &tex_recipient
            && (address.len() > 128
                || !address.is_ascii()
                || !(address.starts_with("tex1") || address.starts_with("textest1")))
        {
            return Err(invalid("TEX recipient"));
        }
        let mut value = Self {
            operation_id,
            network,
            account_commitment,
            context_commitment,
            transactions,
            edge,
            tex_recipient,
            operation_digest: OperationDigest([0; 32]),
        };
        let mut encoder = Encoder::new(Vec::new());
        encode_request_body(&mut encoder, &value)?;
        let mut hash = Sha256::new();
        hash.update(b"zcash-offline-signer/transparent-operation-request/v1\0");
        hash.update(encoder.into_writer());
        value.operation_digest = OperationDigest(hash.finalize().into());
        Ok(value)
    }

    pub(crate) fn validate(&self) -> Result<(), Error> {
        if Self::new(
            self.operation_id,
            self.network,
            self.account_commitment,
            self.context_commitment,
            self.transactions.clone(),
            self.edge,
            self.tex_recipient.clone(),
        )? != *self
        {
            return Err(invalid("request digest"));
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TransparentOperationResponse {
    pub operation_id: RequestId,
    pub account_commitment: AccountCommitment,
    pub context_commitment: OperationContextCommitment,
    pub operation_digest: OperationDigest,
    pub review_hash: ReviewHash,
    /// Ordered complete responses; no independently deliverable partial group.
    pub transactions: Vec<SigningResponse>,
}

impl TransparentOperationResponse {
    pub fn new(
        operation_id: RequestId,
        account_commitment: AccountCommitment,
        context_commitment: OperationContextCommitment,
        operation_digest: OperationDigest,
        review_hash: ReviewHash,
        transactions: Vec<SigningResponse>,
    ) -> Result<Self, Error> {
        let value = Self {
            operation_id,
            account_commitment,
            context_commitment,
            operation_digest,
            review_hash,
            transactions,
        };
        value.validate()?;
        Ok(value)
    }

    pub(crate) fn validate(&self) -> Result<(), Error> {
        if !(1..=MAX_OPERATION_TRANSACTIONS).contains(&self.transactions.len())
            || self
                .transactions
                .iter()
                .map(|item| item.signatures.len())
                .sum::<usize>()
                > MAX_ACTION_SIGNATURES
        {
            return Err(invalid("response count"));
        }
        for (index, item) in self.transactions.iter().enumerate() {
            Message::SigningResponse(item.clone()).encode()?;
            if item.account_commitment != self.account_commitment
                || self.transactions[..index]
                    .iter()
                    .any(|other| other.request_id == item.request_id)
            {
                return Err(invalid("response identity"));
            }
        }
        Ok(())
    }
}

fn invalid(reason: &'static str) -> Error {
    Error::InvalidTransparentOperation(reason)
}

type CborError = minicbor::encode::Error<std::convert::Infallible>;

pub(crate) fn encode_account(
    e: &mut Encoder<Vec<u8>>,
    value: &TransparentOperationAccount,
) -> Result<(), Error> {
    let base = Message::AccountPairingEnvelopeV1(Box::new(value.pairing.clone())).encode()?;
    (|| -> Result<(), CborError> {
        e.array(5)?
            .u8(PROTOCOL_VERSION)?
            .u8(TRANSPARENT_OPERATION_ACCOUNT_KIND)?
            .bytes(&base)?
            .bytes(&value.transparent_account_pubkey)?
            .bytes(&value.context_commitment.0)?;
        Ok(())
    })()
    .map_err(|_| Error::CborEncode)
}

fn encode_request_body(
    e: &mut Encoder<Vec<u8>>,
    value: &TransparentOperationRequest,
) -> Result<(), Error> {
    (|| -> Result<(), CborError> {
        e.bytes(value.operation_id.as_bytes())?
            .u8(value.network as u8)?
            .bytes(value.account_commitment.as_bytes())?
            .bytes(&value.context_commitment.0)?;
        e.array(value.transactions.len() as u64)?;
        for item in &value.transactions {
            e.array(2)?
                .bytes(item.request_id.as_bytes())?
                .bytes(&item.pczt)?;
        }
        match value.edge {
            Some(edge) => {
                e.array(2)?
                    .u32(edge.parent_output_index)?
                    .u32(edge.child_input_index)?;
            }
            None => {
                e.null()?;
            }
        }
        match &value.tex_recipient {
            Some(address) => {
                e.str(address)?;
            }
            None => {
                e.null()?;
            }
        }
        Ok(())
    })()
    .map_err(|_| Error::CborEncode)
}

pub(crate) fn encode_request(
    e: &mut Encoder<Vec<u8>>,
    value: &TransparentOperationRequest,
) -> Result<(), Error> {
    e.array(10)
        .and_then(|e| e.u8(PROTOCOL_VERSION))
        .and_then(|e| e.u8(TRANSPARENT_OPERATION_REQUEST_KIND))
        .map_err(|_| Error::CborEncode)?;
    encode_request_body(e, value)?;
    e.bytes(&value.operation_digest.0)
        .map_err(|_| Error::CborEncode)?;
    Ok(())
}

pub(crate) fn encode_response(
    e: &mut Encoder<Vec<u8>>,
    value: &TransparentOperationResponse,
) -> Result<(), Error> {
    e.array(8)
        .and_then(|e| e.u8(PROTOCOL_VERSION))
        .and_then(|e| e.u8(TRANSPARENT_OPERATION_RESPONSE_KIND))
        .and_then(|e| e.bytes(value.operation_id.as_bytes()))
        .and_then(|e| e.bytes(value.account_commitment.as_bytes()))
        .and_then(|e| e.bytes(&value.context_commitment.0))
        .and_then(|e| e.bytes(&value.operation_digest.0))
        .and_then(|e| e.bytes(value.review_hash.as_bytes()))
        .and_then(|e| e.array(value.transactions.len() as u64))
        .map_err(|_| Error::CborEncode)?;
    for item in &value.transactions {
        e.bytes(&Message::SigningResponse(item.clone()).encode()?)
            .map_err(|_| Error::CborEncode)?;
    }
    Ok(())
}

pub(crate) fn decode_account(d: &mut Decoder<'_>) -> Result<TransparentOperationAccount, Error> {
    let bytes = d.bytes().map_err(|_| Error::CborDecode)?;
    if bytes.len() > MAX_ACCOUNT_PAIRING_ENVELOPE_BYTES {
        return Err(invalid("paired account bytes"));
    }
    let Message::AccountPairingEnvelopeV1(base) = Message::decode(bytes)? else {
        return Err(invalid("paired account kind"));
    };
    let key = read_fixed::<65>(d)?;
    let claimed = read_fixed::<32>(d)?;
    let value = TransparentOperationAccount::new(*base, key)?;
    if value.context_commitment.0 != claimed {
        return Err(invalid("account context commitment"));
    }
    Ok(value)
}

pub(crate) fn decode_request(d: &mut Decoder<'_>) -> Result<TransparentOperationRequest, Error> {
    let id = RequestId(read_fixed::<32>(d)?);
    let network = NetworkId::try_from(d.u8().map_err(|_| Error::CborDecode)?)?;
    let account = AccountCommitment(read_fixed::<32>(d)?);
    let context = OperationContextCommitment(read_fixed::<32>(d)?);
    let count = d
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)?;
    if !(1..=MAX_OPERATION_TRANSACTIONS as u64).contains(&count) {
        return Err(invalid("transaction count"));
    }
    let mut transactions = Vec::with_capacity(count as usize);
    let mut bytes = 0usize;
    for _ in 0..count {
        if d.array().map_err(|_| Error::CborDecode)? != Some(2) {
            return Err(Error::CborShape);
        }
        let item_id = RequestId(read_fixed::<32>(d)?);
        let pczt = d.bytes().map_err(|_| Error::CborDecode)?;
        bytes = bytes.checked_add(pczt.len()).ok_or(invalid("PCZT bytes"))?;
        if bytes > MAX_PCZT_BYTES {
            return Err(invalid("combined PCZT bytes"));
        }
        validate_pczt(pczt)?;
        transactions.push(OperationTransaction::new(item_id, pczt.to_vec())?);
    }
    let edge = if d.datatype().map_err(|_| Error::CborDecode)? == Type::Null {
        d.null().map_err(|_| Error::CborDecode)?;
        None
    } else {
        if d.array().map_err(|_| Error::CborDecode)? != Some(2) {
            return Err(Error::CborShape);
        }
        Some(OperationEdge {
            parent_output_index: d.u32().map_err(|_| Error::CborDecode)?,
            child_input_index: d.u32().map_err(|_| Error::CborDecode)?,
        })
    };
    let tex = if d.datatype().map_err(|_| Error::CborDecode)? == Type::Null {
        d.null().map_err(|_| Error::CborDecode)?;
        None
    } else {
        let address = d.str().map_err(|_| Error::CborDecode)?;
        if address.len() > 128 {
            return Err(invalid("TEX recipient"));
        }
        Some(address.to_owned())
    };
    let claimed = read_fixed::<32>(d)?;
    let value =
        TransparentOperationRequest::new(id, network, account, context, transactions, edge, tex)?;
    if value.operation_digest.0 != claimed {
        return Err(invalid("request digest"));
    }
    Ok(value)
}

pub(crate) fn decode_response(d: &mut Decoder<'_>) -> Result<TransparentOperationResponse, Error> {
    let id = RequestId(read_fixed::<32>(d)?);
    let account = AccountCommitment(read_fixed::<32>(d)?);
    let context = OperationContextCommitment(read_fixed::<32>(d)?);
    let digest = OperationDigest(read_fixed::<32>(d)?);
    let review_hash = ReviewHash(read_fixed::<32>(d)?);
    let count = d
        .array()
        .map_err(|_| Error::CborDecode)?
        .ok_or(Error::IndefiniteCbor)?;
    if !(1..=MAX_OPERATION_TRANSACTIONS as u64).contains(&count) {
        return Err(invalid("response count"));
    }
    let mut transactions = Vec::with_capacity(count as usize);
    for _ in 0..count {
        let bytes = d.bytes().map_err(|_| Error::CborDecode)?;
        if bytes.len() > 8 * 1024 {
            return Err(invalid("item response bytes"));
        }
        let Message::SigningResponse(item) = Message::decode(bytes)? else {
            return Err(invalid("item response kind"));
        };
        transactions.push(item);
    }
    TransparentOperationResponse::new(id, account, context, digest, review_hash, transactions)
}
