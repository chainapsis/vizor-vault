//! Off-circuit adapter for voting-circuits 0.12.2 (MIT OR Apache-2.0).
//!
//! Pinned source: delegation/builder.rs:246-413, delegation/circuit.rs:205-253,
//! gadgets/van_integrity.rs:61-80. See docs/GOVERNANCE.md for provenance and limits.
//! No circuits, proof generation, randomness or chain-state work is performed.

use orchard::{
    Address, Note, NoteVersion,
    constants::{L_ORCHARD_BASE, fixed_bases::NOTE_COMMITMENT_PERSONALIZATION},
    keys::{Diversifier, FullViewingKey, Scope},
    spec::NonIdentityPallasPoint,
    value::NoteValue,
};
use pasta_curves::{
    arithmetic::{CurveAffine, CurveExt},
    group::{
        Curve, GroupEncoding,
        ff::{Field, PrimeField, PrimeFieldBits},
    },
    pallas,
};
use poseidon::{ConstantLength, Hash, P128Pow5T3};

use super::{GovernanceContext, GovernanceError, NOTE_SLOTS, field, randomness};

pub const BALLOT_DIVISOR: u64 = 12_500_000;
const MAX_PROPOSAL_AUTHORITY: u64 = (1 << 51) - 1;
const PADDING_PERSONALIZATION: &str = "shielded-vote/padding-v1";

/// Locally reconstructed facts, not evidence of chain membership or eligibility.
#[derive(Clone, PartialEq, Eq)]
pub struct GovernanceBindings {
    pub raw_value_zat: u64,
    pub ballots: u64,
    pub delegated_value_zat: u64,
    pub commitments: [[u8; 32]; NOTE_SLOTS],
    pub nullifiers: [[u8; 32]; NOTE_SLOTS],
    pub van: [u8; 32],
    pub rho: [u8; 32],
}

pub(super) fn derive(
    context: &GovernanceContext,
    fvk: &FullViewingKey,
    hotkey: &[u8; 43],
) -> Result<GovernanceBindings, GovernanceError> {
    context.validate()?;
    let hotkey = Option::<Address>::from(Address::from_raw_address_bytes(hotkey))
        .ok_or(GovernanceError::Point)?;
    let mut raw_value_zat = 0u64;
    let mut commitments = [[0; 32]; NOTE_SLOTS];
    let mut nullifiers = [[0; 32]; NOTE_SLOTS];
    for (i, opening) in context.real_notes.iter().enumerate() {
        let scope = match opening.scope {
            0 => Scope::External,
            1 => Scope::Internal,
            _ => return Err(GovernanceError::NoteLayout),
        };
        let address = fvk.address(Diversifier::from_bytes(opening.diversifier), scope);
        let (rho, rseed) = randomness(opening.rho, opening.rseed)?;
        let note = Option::<Note>::from(Note::from_parts(
            address,
            NoteValue::from_raw(opening.value_zat),
            rho,
            rseed,
            NoteVersion::V3,
        ))
        .ok_or(GovernanceError::Commitment)?;
        commitments[i] = orchard::note::ExtractedNoteCommitment::from(note.commitment()).to_bytes();
        nullifiers[i] = note.nullifier(fvk).to_bytes();
        raw_value_zat = raw_value_zat
            .checked_add(opening.value_zat)
            .ok_or(GovernanceError::Value)?;
    }
    for (i, opening) in context.padding.iter().enumerate() {
        let slot = context.real_notes.len() + i;
        let (cmx, nf) = padding(fvk, slot, opening.rho, opening.rseed)?;
        commitments[slot] = cmx;
        nullifiers[slot] = nf;
    }
    let ballots = raw_value_zat / BALLOT_DIVISOR;
    if ballots == 0 {
        return Err(GovernanceError::Value);
    }
    let delegated_value_zat = ballots
        .checked_mul(BALLOT_DIVISOR)
        .ok_or(GovernanceError::Value)?;
    let round = field(context.round_id)?;
    let van_core = Hash::<_, P128Pow5T3, ConstantLength<6>, 3, 2>::init().hash([
        pallas::Base::ZERO,
        x(&hotkey.g_d())?,
        x(&hotkey.pk_d().inner())?,
        pallas::Base::from(ballots),
        round,
        pallas::Base::from(MAX_PROPOSAL_AUTHORITY),
    ]);
    let van = hash2(van_core, field(context.van_blinding)?);
    let rho = Hash::<_, P128Pow5T3, ConstantLength<7>, 3, 2>::init().hash([
        field(commitments[0])?,
        field(commitments[1])?,
        field(commitments[2])?,
        field(commitments[3])?,
        field(commitments[4])?,
        van,
        round,
    ]);
    Ok(GovernanceBindings {
        raw_value_zat,
        ballots,
        delegated_value_zat,
        commitments,
        nullifiers,
        van: van.to_repr(),
        rho: rho.to_repr(),
    })
}

fn hash2(a: pallas::Base, b: pallas::Base) -> pallas::Base {
    Hash::<_, P128Pow5T3, ConstantLength<2>, 3, 2>::init().hash([a, b])
}

fn x(point: &pallas::Point) -> Result<pallas::Base, GovernanceError> {
    point
        .to_affine()
        .coordinates()
        .into_option()
        .map(|c| *c.x())
        .ok_or(GovernanceError::Point)
}

fn byte_bits(bytes: [u8; 32]) -> impl Iterator<Item = bool> {
    bytes
        .into_iter()
        .flat_map(|byte| (0..8).map(move |bit| byte & (1 << bit) != 0))
}

fn padding(
    fvk: &FullViewingKey,
    slot: usize,
    rho: [u8; 32],
    rseed: [u8; 32],
) -> Result<([u8; 32], [u8; 32]), GovernanceError> {
    if !(1..NOTE_SLOTS).contains(&slot) {
        return Err(GovernanceError::NoteLayout);
    }
    // The public raw IVK encoding is dk || ivk. Reuse Orchard's own derivation
    // instead of duplicating CommitIvk and its bottom handling.
    let ivk_bytes = fvk.to_ivk(Scope::External).to_bytes();
    let ivk_bytes = ivk_bytes[32..]
        .try_into()
        .map_err(|_| GovernanceError::Field)?;
    let ivk = Option::<pallas::Scalar>::from(pallas::Scalar::from_repr(ivk_bytes))
        .filter(|v| !bool::from(v.is_zero()))
        .ok_or(GovernanceError::Field)?;
    let slot = u32::try_from(slot).map_err(|_| GovernanceError::NoteLayout)?;
    let gd_point = pallas::Point::hash_to_curve(PADDING_PERSONALIZATION)(&slot.to_le_bytes());
    let gd = Option::<NonIdentityPallasPoint>::from(NonIdentityPallasPoint::from_bytes(
        &gd_point.to_bytes(),
    ))
    .ok_or(GovernanceError::Point)?;
    let pk_point = gd_point * ivk;
    let pk = Option::<NonIdentityPallasPoint>::from(NonIdentityPallasPoint::from_bytes(
        &pk_point.to_bytes(),
    ))
    .ok_or(GovernanceError::Point)?;
    let (rho, rseed) = randomness(rho, rseed)?;
    let psi = rseed.psi(&rho);
    let rcm = rseed.rcm_v3(&rho, &gd, &pk, 0, &psi).inner();
    let domain = sinsemilla::CommitDomain::new(NOTE_COMMITMENT_PERSONALIZATION);
    let cm = domain
        .commit(
            byte_bits(gd_point.to_bytes())
                .chain(byte_bits(pk_point.to_bytes()))
                .chain((0..64).map(|_| false))
                .chain(
                    rho.into_inner()
                        .to_le_bits()
                        .iter()
                        .by_vals()
                        .take(L_ORCHARD_BASE),
                )
                .chain(psi.to_le_bits().iter().by_vals().take(L_ORCHARD_BASE)),
            &rcm,
        )
        .into_option()
        .ok_or(GovernanceError::Commitment)?;
    let cmx = x(&cm)?;
    let prf = hash2(fvk.nk().inner(), rho.into_inner());
    let scalar = Option::<pallas::Scalar>::from(pallas::Scalar::from_repr((prf + psi).to_repr()))
        .ok_or(GovernanceError::Field)?;
    let k = pallas::Point::hash_to_curve("z.cash:Orchard")(b"K");
    let nf = x(&(k * scalar + cm))?;
    Ok((cmx.to_repr(), nf.to_repr()))
}

#[cfg(test)]
mod tests {
    use super::*;
    use orchard::keys::SpendingKey;
    use pasta_curves::group::Group;

    #[test]
    fn governance_padding_rejects_invalid_slots_and_identity_without_panicking() {
        // Public synthetic test key; never stored or used for signing.
        let sk = Option::<SpendingKey>::from(SpendingKey::from_bytes([0x42; 32])).unwrap();
        let fvk = FullViewingKey::from(&sk);
        for slot in [0, NOTE_SLOTS, usize::MAX] {
            assert_eq!(
                padding(&fvk, slot, [0; 32], [0; 32]),
                Err(GovernanceError::NoteLayout)
            );
        }
        assert_eq!(x(&pallas::Point::identity()), Err(GovernanceError::Point));
        assert_eq!(
            padding(&fvk, 1, [0xff; 32], [0; 32]),
            Err(GovernanceError::Field)
        );
    }
}
