//! Checked-in Protobuf message definitions for `proto/vault_qr.proto`.
//!
//! Maintained without runtime `protoc` so CI and air-gapped builds have zero
//! external codegen dependencies. Every scalar/fixed32 field uses `Option<T>`
//! (proto3 explicit presence) so zero values and `0x00000000` CRC-32 checksums
//! are always emitted on the wire and missing fields fail closed.

use zeroize::Zeroize;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, ::prost::Enumeration)]
#[repr(i32)]
pub enum MessageType {
    Unknown = 0,
    Account = 1,
    SignRequest = 2,
    SignResponse = 3,
}

#[derive(Clone, PartialEq, Eq, ::prost::Message)]
pub struct QrFrame {
    #[prost(uint32, optional, tag = "1")]
    pub version: Option<u32>,
    #[prost(enumeration = "MessageType", optional, tag = "2")]
    pub r#type: Option<i32>,
    #[prost(uint32, optional, tag = "3")]
    pub sequence: Option<u32>,
    #[prost(uint32, optional, tag = "4")]
    pub sequence_count: Option<u32>,
    #[prost(uint32, optional, tag = "5")]
    pub message_length: Option<u32>,
    #[prost(fixed32, optional, tag = "6")]
    pub message_checksum: Option<u32>,
    #[prost(bytes = "vec", optional, tag = "7")]
    pub payload: Option<Vec<u8>>,
    #[prost(fixed32, optional, tag = "8")]
    pub frame_checksum: Option<u32>,
}

impl QrFrame {
    pub fn zeroize_sensitive(&mut self) {
        if let Some(payload) = &mut self.payload {
            #[cfg(test)]
            let non_empty = !payload.is_empty();
            payload.as_mut_slice().zeroize();
            #[cfg(test)]
            if non_empty {
                let cleared = payload.iter().all(|&b| b == 0);
                crate::binary_qr::record_qr_frame_drop_cleanup(cleared);
            }
            payload.clear();
        }
    }
}

impl Drop for QrFrame {
    fn drop(&mut self) {
        self.zeroize_sensitive();
    }
}

#[derive(Clone, PartialEq, Eq, ::prost::Message)]
pub struct AccountExport {
    #[prost(uint32, optional, tag = "2")]
    pub network: Option<u32>,
    #[prost(uint32, optional, tag = "3")]
    pub account_index: Option<u32>,
    #[prost(bytes = "vec", optional, tag = "4")]
    pub seed_fingerprint: Option<Vec<u8>>,
    #[prost(string, optional, tag = "5")]
    pub canonical_ufvk: Option<String>,
    #[prost(bytes = "vec", optional, tag = "6")]
    pub account_commitment: Option<Vec<u8>>,
    #[prost(string, optional, tag = "21")]
    pub display_name: Option<String>,
    #[prost(message, optional, tag = "23")]
    pub pq_keys: Option<PqKeys>,
    #[prost(bytes = "vec", optional, tag = "24")]
    pub pq_binding_signature: Option<Vec<u8>>,
}

impl AccountExport {
    pub fn zeroize_sensitive(&mut self) {
        if let Some(v) = &mut self.seed_fingerprint {
            v.zeroize();
        }
        if let Some(v) = &mut self.canonical_ufvk {
            v.zeroize();
        }
        if let Some(v) = &mut self.account_commitment {
            v.zeroize();
        }
        if let Some(v) = &mut self.display_name {
            v.zeroize();
        }
        if let Some(keys) = &mut self.pq_keys {
            keys.zeroize_sensitive();
        }
        if let Some(v) = &mut self.pq_binding_signature {
            v.zeroize();
        }
    }
}

impl Drop for AccountExport {
    fn drop(&mut self) {
        self.zeroize_sensitive();
    }
}

#[derive(Clone, PartialEq, Eq, ::prost::Message)]
pub struct PqKeys {
    #[prost(uint32, optional, tag = "1")]
    pub scheme: Option<u32>,
    #[prost(uint32, optional, tag = "2")]
    pub profile: Option<u32>,
    #[prost(uint32, optional, tag = "3")]
    pub start_index: Option<u32>,
    #[prost(bytes = "vec", repeated, tag = "4")]
    pub public_keys: Vec<Vec<u8>>,
}

impl PqKeys {
    pub fn zeroize_sensitive(&mut self) {
        for key in &mut self.public_keys {
            key.zeroize();
        }
    }
}

impl Drop for PqKeys {
    fn drop(&mut self) {
        self.zeroize_sensitive();
    }
}

#[derive(Clone, PartialEq, Eq, ::prost::Message)]
pub struct SigningRequest {
    #[prost(bytes = "vec", optional, tag = "2")]
    pub operation_id: Option<Vec<u8>>,
    #[prost(uint32, optional, tag = "3")]
    pub network: Option<u32>,
    #[prost(bytes = "vec", optional, tag = "4")]
    pub account_commitment: Option<Vec<u8>>,
    #[prost(message, repeated, tag = "9")]
    pub children: Vec<Transaction>,
}

impl SigningRequest {
    pub fn zeroize_sensitive(&mut self) {
        if let Some(v) = &mut self.operation_id {
            v.zeroize();
        }
        if let Some(v) = &mut self.account_commitment {
            v.zeroize();
        }
        for child in &mut self.children {
            child.zeroize_sensitive();
        }
    }
}

impl Drop for SigningRequest {
    fn drop(&mut self) {
        self.zeroize_sensitive();
    }
}

#[derive(Clone, PartialEq, Eq, ::prost::Message)]
pub struct Transaction {
    #[prost(uint32, optional, tag = "1")]
    pub ordinal: Option<u32>,
    #[prost(bytes = "vec", optional, tag = "2")]
    pub request_id: Option<Vec<u8>>,
    #[prost(bytes = "vec", optional, tag = "3")]
    pub pczt: Option<Vec<u8>>,
    #[prost(bytes = "vec", optional, tag = "4")]
    pub request_digest: Option<Vec<u8>>,
}

impl Transaction {
    pub fn zeroize_sensitive(&mut self) {
        if let Some(v) = &mut self.request_id {
            v.zeroize();
        }
        if let Some(v) = &mut self.pczt {
            v.zeroize();
        }
        if let Some(v) = &mut self.request_digest {
            v.zeroize();
        }
    }
}

impl Drop for Transaction {
    fn drop(&mut self) {
        self.zeroize_sensitive();
    }
}

#[derive(Clone, PartialEq, Eq, ::prost::Message)]
pub struct SigningResponse {
    #[prost(bytes = "vec", optional, tag = "2")]
    pub operation_id: Option<Vec<u8>>,
    #[prost(uint32, optional, tag = "3")]
    pub network: Option<u32>,
    #[prost(bytes = "vec", optional, tag = "4")]
    pub account_commitment: Option<Vec<u8>>,
    #[prost(bytes = "vec", optional, tag = "7")]
    pub round_digest: Option<Vec<u8>>,
    #[prost(bytes = "vec", optional, tag = "8")]
    pub aggregate_review_hash: Option<Vec<u8>>,
    #[prost(message, repeated, tag = "10")]
    pub children: Vec<Member>,
    #[prost(message, repeated, tag = "11")]
    pub sapling_proof_keys: Vec<ProofKey>,
}

impl SigningResponse {
    pub fn zeroize_sensitive(&mut self) {
        if let Some(v) = &mut self.operation_id {
            v.zeroize();
        }
        if let Some(v) = &mut self.account_commitment {
            v.zeroize();
        }
        if let Some(v) = &mut self.round_digest {
            v.zeroize();
        }
        if let Some(v) = &mut self.aggregate_review_hash {
            v.zeroize();
        }
        for child in &mut self.children {
            child.zeroize_sensitive();
        }
        for key in &mut self.sapling_proof_keys {
            key.zeroize_sensitive();
        }
    }
}

impl Drop for SigningResponse {
    fn drop(&mut self) {
        self.zeroize_sensitive();
    }
}

#[derive(Clone, PartialEq, Eq, ::prost::Message)]
pub struct Member {
    #[prost(message, repeated, tag = "1")]
    pub signatures: Vec<Signature>,
}

impl Member {
    pub fn zeroize_sensitive(&mut self) {
        for sig in &mut self.signatures {
            sig.zeroize_sensitive();
        }
    }
}

impl Drop for Member {
    fn drop(&mut self) {
        self.zeroize_sensitive();
    }
}

#[derive(Clone, PartialEq, Eq, ::prost::Message)]
pub struct Signature {
    #[prost(uint32, optional, tag = "1")]
    pub pool: Option<u32>,
    #[prost(uint32, optional, tag = "2")]
    pub action: Option<u32>,
    #[prost(bytes = "vec", optional, tag = "3")]
    pub signature: Option<Vec<u8>>,
}

impl Signature {
    pub fn zeroize_sensitive(&mut self) {
        if let Some(v) = &mut self.signature {
            v.zeroize();
        }
    }
}

impl Drop for Signature {
    fn drop(&mut self) {
        self.zeroize_sensitive();
    }
}

#[derive(Clone, PartialEq, Eq, ::prost::Message)]
pub struct ProofKey {
    #[prost(uint32, optional, tag = "1")]
    pub scope: Option<u32>,
    #[prost(bytes = "vec", optional, tag = "2")]
    pub key: Option<Vec<u8>>,
}

impl ProofKey {
    pub fn zeroize_sensitive(&mut self) {
        if let Some(v) = &mut self.key {
            v.zeroize();
        }
    }
}

impl Drop for ProofKey {
    fn drop(&mut self) {
        self.zeroize_sensitive();
    }
}
