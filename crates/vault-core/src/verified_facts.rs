//! Native-only facts captured by the complete spend validator.
//!
//! These values do not grant graph, signing, persistence, or transport authority.
//! They preserve associations that were established while validating the exact
//! PCZT so a later native graph validator does not need to reparse or correlate
//! review arrays supplied by a host.

use crate::spend_v2::{OutputRoleV2, ReviewPoolV2};
use crate::transparent_inputs::{ReviewedTransparentInput, ReviewedTransparentOutput};

/// One owned shielded input that requires this signer.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedShieldedInputFactV2 {
    pub(crate) pool: ReviewPoolV2,
    pub(crate) action_index: u32,
    pub(crate) value_zat: u64,
    pub(crate) recipient: [u8; 43],
    pub(crate) nullifier: [u8; 32],
    pub(crate) note_commitment: [u8; 32],
}

impl VerifiedShieldedInputFactV2 {
    pub fn pool(&self) -> ReviewPoolV2 {
        self.pool
    }

    pub fn action_index(&self) -> u32 {
        self.action_index
    }

    pub fn value_zat(&self) -> u64 {
        self.value_zat
    }

    pub fn recipient(&self) -> &[u8; 43] {
        &self.recipient
    }

    pub fn nullifier(&self) -> &[u8; 32] {
        &self.nullifier
    }

    pub fn note_commitment(&self) -> &[u8; 32] {
        &self.note_commitment
    }
}

/// One commitment-verified shielded output.
///
/// Positive outputs always carry the receiver and ownership role established by
/// the validator. A verified zero-value padding output remains a dependency
/// candidate but has no value-bearing receiver or role association.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedShieldedOutputFactV2 {
    pub(crate) pool: ReviewPoolV2,
    pub(crate) action_index: u32,
    pub(crate) value_zat: u64,
    pub(crate) receiver: Option<[u8; 43]>,
    pub(crate) role: Option<OutputRoleV2>,
    pub(crate) note_commitment: [u8; 32],
}

impl VerifiedShieldedOutputFactV2 {
    pub fn pool(&self) -> ReviewPoolV2 {
        self.pool
    }

    pub fn action_index(&self) -> u32 {
        self.action_index
    }

    pub fn value_zat(&self) -> u64 {
        self.value_zat
    }

    pub fn receiver(&self) -> Option<&[u8; 43]> {
        self.receiver.as_ref()
    }

    pub fn role(&self) -> Option<OutputRoleV2> {
        self.role
    }

    pub fn note_commitment(&self) -> &[u8; 32] {
        &self.note_commitment
    }
}

/// Immutable transaction facts emitted by the existing complete validator.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VerifiedSpendFactsV2 {
    pub(crate) effect_hash: [u8; 32],
    pub(crate) shielded_sighash: [u8; 32],
    pub(crate) shielded_inputs: Vec<VerifiedShieldedInputFactV2>,
    pub(crate) shielded_outputs: Vec<VerifiedShieldedOutputFactV2>,
    pub(crate) transparent_inputs: Vec<ReviewedTransparentInput>,
    pub(crate) transparent_outputs: Vec<ReviewedTransparentOutput>,
}

impl VerifiedSpendFactsV2 {
    pub fn effect_hash(&self) -> &[u8; 32] {
        &self.effect_hash
    }

    pub fn shielded_sighash(&self) -> &[u8; 32] {
        &self.shielded_sighash
    }

    pub fn shielded_inputs(&self) -> &[VerifiedShieldedInputFactV2] {
        &self.shielded_inputs
    }

    pub fn shielded_outputs(&self) -> &[VerifiedShieldedOutputFactV2] {
        &self.shielded_outputs
    }

    pub fn transparent_inputs(&self) -> &[ReviewedTransparentInput] {
        &self.transparent_inputs
    }

    pub fn transparent_outputs(&self) -> &[ReviewedTransparentOutput] {
        &self.transparent_outputs
    }
}
