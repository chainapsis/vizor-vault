//! The counts that Vault's payment limits bound, and a conservative size of
//! the compact signer PCZT that carries them.
//!
//! Vault checks every payment member of a round with
//! [`SpendPolicy::check_shape`]: shielded sends, shielding, migration,
//! Sapling-funded sends, TEX steps and version 7 Quantum-Safe payments. A
//! producer that builds signing requests plans them with
//! [`CompactSignerView::fit_one_request`] and the same policy before it shows
//! one. That applies the shape check, the version 7 limits and the round's
//! limits to the members' counts and compact view bounds, so the producer
//! never offers a request Vault will refuse for its size.

use super::{SpendError, SpendPolicy};
use vault_protocol::signing_limits;

/// How a member's review lists its items.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ReviewItemRule {
    /// Version 5 and 6: an input and an output per Orchard or Ironwood
    /// action, one item per other spend, output and input.
    #[default]
    Ordinary,
    /// Version 7: as ordinary, and each Ironwood output of nonzero value is
    /// listed again with its recipient.
    Version7 { valued_ironwood_outputs: usize },
}

/// The action and item counts of one payment PCZT, as Vault counts them.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct SpendShape {
    /// Orchard actions, padding included.
    pub orchard_actions: usize,
    /// Ironwood actions, padding included.
    pub ironwood_actions: usize,
    pub sapling_spends: usize,
    pub sapling_outputs: usize,
    /// Ordinary transparent inputs.
    pub transparent_inputs: usize,
    /// Ordinary transparent outputs.
    pub transparent_outputs: usize,
    /// Version 7 Quantum-Safe coins spent.
    pub quantum_safe_inputs: usize,
    /// Version 7 Quantum-Safe outputs.
    pub quantum_safe_outputs: usize,
    /// ZIP 317 transparent logical actions: the larger of the inputs and the
    /// serialized outputs divided by the standard P2PKH output size. With
    /// Quantum-Safe inputs, the larger of those inputs and all transparent
    /// and Quantum-Safe outputs.
    pub transparent_actions: usize,
    /// Signatures Vault would make: real Orchard, Ironwood and Sapling spends,
    /// transparent inputs and Quantum-Safe coins.
    pub required_signatures: usize,
    pub review_items: ReviewItemRule,
}

impl SpendShape {
    /// ZIP 317 logical actions: Sapling counts the larger of its spends and
    /// outputs.
    pub fn total_actions(&self) -> Option<usize> {
        self.orchard_actions
            .checked_add(self.ironwood_actions)?
            .checked_add(self.sapling_spends.max(self.sapling_outputs))?
            .checked_add(self.transparent_actions)
    }

    /// Review items: each Orchard or Ironwood action contributes an input and
    /// an output item, every other spend, output and input one, and a
    /// version 7 review its valued Ironwood outputs again.
    pub fn review_items(&self) -> Option<usize> {
        let again = match self.review_items {
            ReviewItemRule::Ordinary => 0,
            ReviewItemRule::Version7 {
                valued_ironwood_outputs,
            } => valued_ironwood_outputs,
        };
        self.orchard_actions
            .checked_mul(2)?
            .checked_add(self.ironwood_actions.checked_mul(2)?)?
            .checked_add(self.sapling_spends)?
            .checked_add(self.sapling_outputs)?
            .checked_add(self.transparent_inputs)?
            .checked_add(self.transparent_outputs)?
            .checked_add(self.quantum_safe_inputs)?
            .checked_add(self.quantum_safe_outputs)?
            .checked_add(again)
    }

    /// No fewer than the facts Vault keeps for this member in a round: an input
    /// and an output per Orchard or Ironwood action, and one per other spend,
    /// input and output. A version 7 review's repeated items are not facts.
    fn facts(&self) -> Option<usize> {
        SpendShape {
            review_items: ReviewItemRule::Ordinary,
            ..*self
        }
        .review_items()
    }
}

impl SpendPolicy {
    /// Refuses a shape over this policy's action, signature or review item
    /// limits, in Vault's refusal order. Byte limits are separate: see
    /// [`CompactSignerView`].
    pub fn check_shape(&self, shape: &SpendShape) -> Result<(), SpendError> {
        if [
            shape.orchard_actions,
            shape.ironwood_actions,
            shape.sapling_spends,
            shape.sapling_outputs,
        ]
        .into_iter()
        .any(|count| count > self.max_actions_per_pool)
        {
            return Err(SpendError::ResourceActions);
        }
        if shape
            .total_actions()
            .is_none_or(|total| total > self.max_total_actions)
        {
            return Err(SpendError::ResourceActions);
        }
        if shape.required_signatures > self.max_required_signatures {
            return Err(SpendError::ResourceSignatures);
        }
        if shape
            .review_items()
            .is_none_or(|items| items > self.max_review_items)
        {
            return Err(SpendError::ResourceReviewItems);
        }
        Ok(())
    }
}

/// A payment PCZT as the producer sends it to Vault: the pinned SDK's compact
/// signer view (`SignerView::Compact`) of a version 5 or 6 transaction, or a
/// version 7 ZIP 374 PCZT.
///
/// Each Orchard or Ironwood action carries one output. An output that pays
/// an address keeps its note plaintext; padding and the outputs of
/// spend-only actions keep their full ciphertext and cost more.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct CompactSignerView {
    /// Orchard and Ironwood actions of a version 5 or 6 member together,
    /// padding included.
    pub actions: usize,
    /// Ironwood actions of a version 7 member, padding included. Its PCZT
    /// has no compact form.
    pub version_7_actions: usize,
    /// Actions whose output pays an address: recipients and change.
    pub paying_outputs: usize,
    /// UTF-8 bytes of the user addresses attached to outputs of every pool.
    /// A coin-funded member attaches none to its Quantum-Safe and Ironwood
    /// outputs.
    pub user_address_bytes: usize,
    /// Paying outputs whose memo is not the empty memo.
    pub memos: usize,
    /// Sapling spends and outputs, padding included.
    pub sapling_spends: usize,
    pub sapling_outputs: usize,
    /// Ordinary transparent inputs, each with its key derivation.
    pub transparent_inputs: usize,
    /// Quantum-Safe coins spent, each with its key origin.
    pub quantum_safe_inputs: usize,
    /// Transparent and Quantum-Safe outputs, each with any key derivation or
    /// origin.
    pub transparent_outputs: usize,
}

// A key index of an account export takes one byte of a key path.
const _: () = assert!(vault_protocol::pq_keys::MAX_PQ_KEYS <= 128);

impl CompactSignerView {
    /// Fixed fields and the bundle headers.
    const BASE_BYTES: usize = 1_024;
    /// An action that pays an address, with a dummy or a real spend. The
    /// fixtures measure 614 bytes at most.
    const PAYING_ACTION_BYTES: usize = 640;
    /// An action whose output keeps its ciphertext, with a real or dummy
    /// spend. The fixtures measure 1,129 bytes at most.
    const OTHER_ACTION_BYTES: usize = 1_160;
    /// An Ironwood action of an Ironwood-funded version 7 member keeps its
    /// whole spend, with the witness and viewing key, and its ciphertexts.
    /// The fields Vault's preflight reads take 2,482 bytes at most, without a
    /// user address.
    const VERSION_7_ACTION_BYTES: usize = 2_496;
    /// A full memo plaintext and its length.
    const MEMO_BYTES: usize = 512 + 3;
    /// A Sapling spend keeps its witness. The fixtures measure 1,278 bytes.
    const SAPLING_SPEND_BYTES: usize = 1_312;
    /// A Sapling output keeps its ciphertexts.
    const SAPLING_OUTPUT_BYTES: usize = 1_024;
    /// A transparent input, its previous output and key derivation. The
    /// fixtures measure 159 bytes at most.
    const TRANSPARENT_INPUT_BYTES: usize = 192;
    // The limit of a PCZT that spends Quantum-Safe coins leaves no room for
    // rounded sizes, so these three add the widest form of each field that
    // Vault's preflight reads, as the pinned SDK writes it. An amount takes
    // up to 8 bytes, the SDK omits a final sequence, and the account and the
    // key index take a byte each: an account export has at most
    // `MAX_PQ_KEYS` keys.
    /// The global fields (39), the bundle and collection heads (8), the
    /// Ironwood bundle's own fields (79), and the eighth amount byte of the
    /// three coins that can need one within the money supply.
    const COIN_BASE_BYTES: usize = 39 + 8 + 79 + 3;
    /// A Quantum-Safe coin and its key origin: 193 fixed bytes, 5 of key
    /// path, 1 for the omitted sequence, 3 of output index and 7 of amount.
    /// An index of 2^21 or more needs a transaction over 18 MB.
    const QUANTUM_SAFE_INPUT_BYTES: usize = 193 + 5 + 1 + 3 + 7;
    /// An Ironwood action that shields Quantum-Safe coins: 2,273 fixed bytes
    /// with its dummy spend, 5 of witness position and 8 of amount.
    const SHIELDING_ACTION_BYTES: usize = 2_273 + 5 + 8;
    /// A transparent or Quantum-Safe output and its key derivation or
    /// origin, without its user address. The fixtures measure 117 bytes at
    /// most.
    const TRANSPARENT_OUTPUT_BYTES: usize = 128;

    /// An upper bound of the PCZT's serialized length, or `None` for an
    /// inconsistent shape. The vault-test-host round fixtures hold this bound
    /// for every kind of member they build.
    pub fn upper_bound_bytes(&self) -> Option<usize> {
        let other = self.actions.checked_sub(self.paying_outputs)?;
        if self.memos > self.paying_outputs {
            return None;
        }
        // Only a version 7 member spends Quantum-Safe coins, and its
        // Ironwood actions shield them.
        let (base, version_7_action) = if self.quantum_safe_inputs > 0 {
            (Self::COIN_BASE_BYTES, Self::SHIELDING_ACTION_BYTES)
        } else {
            (Self::BASE_BYTES, Self::VERSION_7_ACTION_BYTES)
        };
        [
            (self.paying_outputs, Self::PAYING_ACTION_BYTES),
            (other, Self::OTHER_ACTION_BYTES),
            (self.version_7_actions, version_7_action),
            (self.memos, Self::MEMO_BYTES),
            (self.sapling_spends, Self::SAPLING_SPEND_BYTES),
            (self.sapling_outputs, Self::SAPLING_OUTPUT_BYTES),
            (self.transparent_inputs, Self::TRANSPARENT_INPUT_BYTES),
            (self.quantum_safe_inputs, Self::QUANTUM_SAFE_INPUT_BYTES),
            (self.transparent_outputs, Self::TRANSPARENT_OUTPUT_BYTES),
            (self.user_address_bytes, 1),
        ]
        .into_iter()
        .try_fold(base, |total, (count, bytes)| {
            total.checked_add(count.checked_mul(bytes)?)
        })
    }

    /// Whether a signer PCZT of this shape stays within Vault's limit for one
    /// PCZT.
    pub fn fits_signer_pczt(&self) -> bool {
        self.upper_bound_bytes()
            .is_some_and(|bytes| bytes <= vault_protocol::MAX_PCZT_BYTES)
    }

    /// Whether these transactions, each its shape and compact view, fit one
    /// signing request under `policy`, reviewed and approved once.
    ///
    /// Each member passes [`SpendPolicy::check_shape`], a version 7 member
    /// the version 7 structure too, and its PCZT stays within the policy's
    /// PCZT limit. The round has no more than the member limit, its aggregate
    /// facts, signatures and Quantum-Safe inputs within their limits, its
    /// PCZTs together within the request's PCZT budget, and the round
    /// request's framing around them within the envelope.
    ///
    /// Counts do not show a review's bytes or which inputs a member links to
    /// another's outputs, so the review byte budgets and the intermediate
    /// limit are not planned here.
    pub fn fit_one_request(
        policy: &SpendPolicy,
        children: &[(SpendShape, CompactSignerView)],
    ) -> bool {
        if policy.validate().is_err()
            || children.is_empty()
            || children.len() > vault_protocol::MAX_SIGNING_ROUND_MEMBERS
        {
            return false;
        }
        let Some(bounds) = children
            .iter()
            .map(|(shape, view)| {
                view.upper_bound_bytes().filter(|&bytes| {
                    bytes <= policy.max_signer_pczt_bytes
                        && policy.check_shape(shape).is_ok()
                        && fits_version_7(shape, view, bytes)
                })
            })
            .collect::<Option<Vec<_>>>()
        else {
            return false;
        };
        let total = |count: fn(&SpendShape) -> Option<usize>, limit: usize| {
            children
                .iter()
                .try_fold(0usize, |sum, (shape, _)| sum.checked_add(count(shape)?))
                .is_some_and(|sum| sum <= limit)
        };
        if !total(SpendShape::facts, signing_limits::FACTS)
            || !total(
                |shape| Some(shape.required_signatures),
                vault_protocol::MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES,
            )
            || !total(
                |shape| Some(shape.quantum_safe_inputs),
                signing_limits::MAX_PQ_INPUTS,
            )
        {
            return false;
        }
        // A longer PCZT never takes a shorter length head, so the bounds'
        // framing covers the built request's.
        bounds
            .iter()
            .try_fold(0usize, |total, &bytes| total.checked_add(bytes))
            .filter(|&total| total <= vault_protocol::MAX_SIGNING_TOTAL_PCZT_BYTES)
            .and_then(|total| {
                total.checked_add(vault_protocol::signing_round_request_framing(&bounds))
            })
            .is_some_and(|envelope| envelope <= vault_protocol::MAX_SIGNING_ENVELOPE_BYTES)
    }
}

/// Whether a version 7 member of this shape, whose compact view is `view` and
/// its bound `bound` bytes, has the structure Vault's preflight requires
/// before it parses the member. Earlier versions pass.
fn fits_version_7(shape: &SpendShape, view: &CompactSignerView, bound: usize) -> bool {
    let ReviewItemRule::Version7 { .. } = shape.review_items else {
        return true;
    };
    // A view without the version 7 actions or the coins would bound the PCZT
    // too low.
    if shape.orchard_actions > 0
        || shape.sapling_spends > 0
        || shape.sapling_outputs > 0
        || view.version_7_actions != shape.ironwood_actions
        || view.quantum_safe_inputs != shape.quantum_safe_inputs
    {
        return false;
    }
    let Some(outputs) = shape
        .transparent_outputs
        .checked_add(shape.quantum_safe_outputs)
    else {
        return false;
    };
    if shape.transparent_inputs == 0 && shape.quantum_safe_inputs == 0 {
        // Ironwood notes pay Quantum-Safe outputs only.
        return shape.ironwood_actions > 0
            && shape.transparent_outputs == 0
            && (1..=signing_limits::MAX_PQ_OUTPUTS).contains(&outputs);
    }
    // Coins of one kind. Only Quantum-Safe coins may also be shielded, in
    // one padded Ironwood bundle that counts with the outputs.
    let coins = if shape.quantum_safe_inputs == 0 {
        shape.transparent_inputs <= signing_limits::MAX_PQ_TRANSPARENT_INPUTS
            && shape.ironwood_actions == 0
            // Ordinary coins move to Quantum-Safe outputs, except in the one
            // payment step of a TEX payment.
            && (shape.quantum_safe_outputs > 0
                || (shape.transparent_inputs, shape.transparent_outputs) == (1, 1))
    } else {
        shape.transparent_inputs == 0
            && shape.quantum_safe_inputs <= signing_limits::MAX_PQ_INPUTS
            && [0, crate::bonsai::SHIELDING_ACTIONS].contains(&shape.ironwood_actions)
    };
    coins
        && bound <= signing_limits::MAX_PQ_PCZT_BYTES
        && outputs
            .checked_add(shape.ironwood_actions)
            .is_some_and(|outputs| (1..=signing_limits::MAX_PQ_OUTPUTS).contains(&outputs))
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_protocol::NetworkId;

    fn policy() -> SpendPolicy {
        SpendPolicy::provisional(NetworkId::Testnet)
    }

    /// Whether these views fit one request, with no signatures.
    fn fits(views: &[CompactSignerView]) -> bool {
        let children: Vec<_> = views
            .iter()
            .map(|view| (SpendShape::default(), *view))
            .collect();
        CompactSignerView::fit_one_request(&policy(), &children)
    }

    /// Whether one member of this shape and view forms a request.
    fn plans(shape: SpendShape, view: CompactSignerView) -> bool {
        CompactSignerView::fit_one_request(&policy(), &[(shape, view)])
    }

    /// 50 recipients and four change outputs from one Ironwood note.
    fn shape() -> SpendShape {
        SpendShape {
            ironwood_actions: 54,
            required_signatures: 1,
            ..SpendShape::default()
        }
    }

    #[test]
    fn each_limit_refuses_one_over_in_vault_order() {
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        assert_eq!(policy.check_shape(&shape()), Ok(()));
        let per_pool = signing_limits::MAX_ACTIONS_PER_POOL;
        for over in [
            SpendShape {
                ironwood_actions: per_pool + 1,
                ..shape()
            },
            SpendShape {
                sapling_outputs: per_pool + 1,
                ..shape()
            },
            SpendShape {
                orchard_actions: per_pool,
                ironwood_actions: per_pool,
                transparent_actions: signing_limits::MAX_TOTAL_ACTIONS + 1 - 2 * per_pool,
                ..shape()
            },
        ] {
            assert_eq!(policy.check_shape(&over), Err(SpendError::ResourceActions));
        }
        let signatures = SpendShape {
            required_signatures: vault_protocol::MAX_ACTION_SIGNATURES + 1,
            ..shape()
        };
        assert_eq!(
            policy.check_shape(&signatures),
            Err(SpendError::ResourceSignatures)
        );
        // Two items per Orchard or Ironwood action.
        let at_items = SpendShape {
            orchard_actions: signing_limits::MAX_REVIEW_ITEMS / 4,
            ironwood_actions: signing_limits::MAX_REVIEW_ITEMS / 4,
            ..shape()
        };
        assert_eq!(
            at_items.review_items(),
            Some(signing_limits::MAX_REVIEW_ITEMS)
        );
        assert_eq!(policy.check_shape(&at_items), Ok(()));
        let items = SpendShape {
            transparent_outputs: 1,
            ..at_items
        };
        assert_eq!(
            policy.check_shape(&items),
            Err(SpendError::ResourceReviewItems)
        );
        let overflow = SpendShape {
            orchard_actions: usize::MAX,
            ..shape()
        };
        let mut unbounded = policy;
        unbounded.max_actions_per_pool = usize::MAX;
        assert_eq!(
            unbounded.check_shape(&overflow),
            Err(SpendError::ResourceActions)
        );
    }

    #[test]
    fn the_compact_view_bound_plans_children_of_one_request() {
        let fifty = CompactSignerView {
            actions: 54,
            paying_outputs: 54,
            user_address_bytes: 5_500,
            ..CompactSignerView::default()
        };
        assert_eq!(fifty.upper_bound_bytes(), Some(1_024 + 54 * 640 + 5_500));
        assert!(fifty.fits_signer_pczt());
        assert!(fits(&[fifty; 2]));
        // Four such transactions exceed the request's PCZT budget.
        assert!(!fits(&[fifty; 4]));
        assert!(!fits(&[]));
        let hundred = CompactSignerView {
            actions: 104,
            paying_outputs: 104,
            user_address_bytes: 11_000,
            ..CompactSignerView::default()
        };
        assert!(!hundred.fits_signer_pczt());
        assert!(!fits(&[hundred]));
        // 64 small transactions stay within the bytes; a 65th is one too many.
        let tiny = CompactSignerView {
            actions: 1,
            paying_outputs: 1,
            ..CompactSignerView::default()
        };
        let members = vault_protocol::MAX_SIGNING_ROUND_MEMBERS;
        assert!(fits(&vec![tiny; members]));
        assert!(!fits(&vec![tiny; members + 1]));
        for invalid in [
            CompactSignerView {
                paying_outputs: 55,
                ..fifty
            },
            CompactSignerView { memos: 55, ..fifty },
        ] {
            assert_eq!(invalid.upper_bound_bytes(), None);
            assert!(!invalid.fits_signer_pczt());
            assert!(!fits(&[invalid]));
        }
    }

    #[test]
    fn a_version_7_review_lists_valued_ironwood_outputs_again() {
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        // Sixteen Quantum-Safe coins to a P2PKH address and a Quantum-Safe
        // change output, then the same coins shielded to two Ironwood outputs.
        let coins = SpendShape {
            quantum_safe_inputs: 16,
            transparent_outputs: 1,
            quantum_safe_outputs: 1,
            transparent_actions: 16,
            required_signatures: 16,
            review_items: ReviewItemRule::Version7 {
                valued_ironwood_outputs: 0,
            },
            ..SpendShape::default()
        };
        assert_eq!(coins.review_items(), Some(18));
        assert_eq!(policy.check_shape(&coins), Ok(()));
        let shielded = SpendShape {
            ironwood_actions: 2,
            transparent_outputs: 0,
            quantum_safe_outputs: 0,
            review_items: ReviewItemRule::Version7 {
                valued_ironwood_outputs: 2,
            },
            ..coins
        };
        assert_eq!(shielded.review_items(), Some(4 + 16 + 2));
        // Each valued output costs one more item than in an ordinary review.
        let at_items = SpendShape {
            ironwood_actions: 40,
            quantum_safe_inputs: 0,
            transparent_actions: 0,
            required_signatures: 1,
            review_items: ReviewItemRule::Version7 {
                valued_ironwood_outputs: 40,
            },
            ..coins
        };
        assert_eq!(at_items.review_items(), Some(80 + 1 + 1 + 40));
        assert_eq!(policy.check_shape(&at_items), Ok(()));
        let ordinary = SpendShape {
            review_items: ReviewItemRule::Ordinary,
            ..at_items
        };
        assert_eq!(policy.check_shape(&ordinary), Ok(()));
        // Seven more outputs reach the limit, eight pass it.
        let over = SpendShape {
            transparent_outputs: 1 + signing_limits::MAX_REVIEW_ITEMS - 122 + 1,
            ..at_items
        };
        assert_eq!(
            policy.check_shape(&over),
            Err(SpendError::ResourceReviewItems)
        );
    }

    #[test]
    fn every_part_of_a_member_adds_to_the_compact_view_bound() {
        let base = CompactSignerView::default().upper_bound_bytes().unwrap();
        for (view, part) in [
            (
                CompactSignerView {
                    sapling_spends: 1,
                    ..CompactSignerView::default()
                },
                CompactSignerView::SAPLING_SPEND_BYTES,
            ),
            (
                CompactSignerView {
                    version_7_actions: 1,
                    ..CompactSignerView::default()
                },
                CompactSignerView::VERSION_7_ACTION_BYTES,
            ),
            (
                CompactSignerView {
                    sapling_outputs: 1,
                    ..CompactSignerView::default()
                },
                CompactSignerView::SAPLING_OUTPUT_BYTES,
            ),
            (
                CompactSignerView {
                    transparent_inputs: 1,
                    ..CompactSignerView::default()
                },
                CompactSignerView::TRANSPARENT_INPUT_BYTES,
            ),
            (
                CompactSignerView {
                    transparent_outputs: 1,
                    user_address_bytes: 35,
                    ..CompactSignerView::default()
                },
                CompactSignerView::TRANSPARENT_OUTPUT_BYTES + 35,
            ),
        ] {
            assert_eq!(view.upper_bound_bytes(), Some(base + part));
        }
        // A member that spends Quantum-Safe coins has its own sizes.
        let coins = CompactSignerView {
            quantum_safe_inputs: 16,
            ..CompactSignerView::default()
        };
        assert_eq!(coins.upper_bound_bytes(), Some(129 + 16 * 209));
        let shielded = CompactSignerView {
            version_7_actions: 2,
            ..coins
        };
        assert_eq!(
            shielded.upper_bound_bytes(),
            Some(129 + 16 * 209 + 2 * 2_286)
        );
        // Sixty-four shielded coins fit one PCZT and several fit one request.
        let shielding = CompactSignerView {
            actions: 2,
            paying_outputs: 1,
            transparent_inputs: 64,
            ..CompactSignerView::default()
        };
        assert!(shielding.fits_signer_pczt());
        assert!(fits(&[shielding; 8]));
        let overflow = CompactSignerView {
            transparent_inputs: usize::MAX,
            ..CompactSignerView::default()
        };
        assert_eq!(overflow.upper_bound_bytes(), None);
    }

    /// A view whose bound is exactly `bytes`.
    fn bounded(bytes: usize) -> CompactSignerView {
        let base = CompactSignerView::default().upper_bound_bytes().unwrap();
        CompactSignerView {
            user_address_bytes: bytes - base,
            ..CompactSignerView::default()
        }
    }

    #[test]
    fn a_request_plan_counts_the_framing_at_the_envelope() {
        use vault_protocol::{
            MAX_PCZT_BYTES, MAX_SIGNING_ENVELOPE_BYTES, MAX_SIGNING_TOTAL_PCZT_BYTES,
            signing_round_request_framing,
        };
        // Two children under the PCZT limit fill the PCZT budget and the
        // envelope together.
        let largest = MAX_PCZT_BYTES - 1;
        let rest = MAX_SIGNING_TOTAL_PCZT_BYTES - largest;
        assert!(fits(&[bounded(largest), bounded(rest)]));
        assert!(!fits(&[bounded(largest), bounded(rest + 1)]));
        // A child at the PCZT limit takes a longer length head: the same total
        // is within the PCZT budget but not the envelope.
        let fill = MAX_SIGNING_ENVELOPE_BYTES
            - MAX_PCZT_BYTES
            - signing_round_request_framing(&[MAX_PCZT_BYTES, largest]);
        assert!(fill + MAX_PCZT_BYTES < MAX_SIGNING_TOTAL_PCZT_BYTES);
        assert!(fits(&[bounded(MAX_PCZT_BYTES), bounded(fill)]));
        assert!(!fits(&[bounded(MAX_PCZT_BYTES), bounded(fill + 1)]));
        // Sixty-four children carry framing two children do not.
        let members = vault_protocol::MAX_SIGNING_ROUND_MEMBERS;
        let each = MAX_SIGNING_TOTAL_PCZT_BYTES / members;
        let framing = signing_round_request_framing(&vec![each; members]);
        assert!(each * members + framing > MAX_SIGNING_ENVELOPE_BYTES);
        assert!(!fits(&vec![bounded(each); members]));
        let largest = (MAX_SIGNING_ENVELOPE_BYTES - framing) / members;
        assert!(fits(&vec![bounded(largest); members]));
    }

    #[test]
    fn a_request_plan_counts_the_round_signatures_and_quantum_safe_inputs() {
        use vault_protocol::MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES;
        let view = CompactSignerView {
            actions: 2,
            paying_outputs: 2,
            ..CompactSignerView::default()
        };
        let signing = |signatures| {
            (
                SpendShape {
                    required_signatures: signatures,
                    ..SpendShape::default()
                },
                view,
            )
        };
        // Thirteen members of 63 signatures and one of the remainder.
        let mut children = vec![signing(63); 12];
        children.push(signing(MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES - 63 * 12));
        assert_eq!(MAX_SIGNING_ROUND_AGGREGATE_SIGNATURES, 817);
        assert!(CompactSignerView::fit_one_request(&policy(), &children));
        children.push(signing(1));
        assert!(!CompactSignerView::fit_one_request(&policy(), &children));
        let coins = |inputs| {
            (
                SpendShape {
                    quantum_safe_inputs: inputs,
                    required_signatures: inputs,
                    ..SpendShape::default()
                },
                view,
            )
        };
        let mut children = vec![coins(1); signing_limits::MAX_PQ_INPUTS];
        assert!(CompactSignerView::fit_one_request(&policy(), &children));
        children.push(coins(1));
        assert!(!CompactSignerView::fit_one_request(&policy(), &children));
    }

    #[test]
    fn a_request_plan_refuses_a_member_the_shape_check_refuses() {
        let view = CompactSignerView {
            actions: 2,
            paying_outputs: 2,
            ..CompactSignerView::default()
        };
        let per_pool = signing_limits::MAX_ACTIONS_PER_POOL;
        let signatures = vault_protocol::MAX_ACTION_SIGNATURES;
        assert_eq!((per_pool, signatures), (64, 64));
        let at = SpendShape {
            ironwood_actions: per_pool,
            required_signatures: signatures,
            ..SpendShape::default()
        };
        assert!(plans(at, view));
        for (over, cause) in [
            (
                SpendShape {
                    ironwood_actions: per_pool + 1,
                    ..at
                },
                SpendError::ResourceActions,
            ),
            (
                SpendShape {
                    required_signatures: signatures + 1,
                    ..at
                },
                SpendError::ResourceSignatures,
            ),
            (
                SpendShape {
                    transparent_outputs: 1,
                    ..at
                },
                SpendError::ResourceReviewItems,
            ),
        ] {
            assert!(!plans(over, view), "{cause:?}");
            assert_eq!(policy().check_shape(&over), Err(cause));
            // One refused member refuses the whole request.
            let children = [(SpendShape::default(), view), (over, view)];
            assert!(!CompactSignerView::fit_one_request(&policy(), &children));
        }
        // A narrower policy narrows the plan, and an invalid one plans nothing.
        let mut narrow = policy();
        narrow.max_required_signatures = 1;
        narrow.max_signer_pczt_bytes = view.upper_bound_bytes().unwrap();
        let one = SpendShape {
            required_signatures: 1,
            ..SpendShape::default()
        };
        assert!(CompactSignerView::fit_one_request(&narrow, &[(one, view)]));
        let two = SpendShape {
            required_signatures: 2,
            ..one
        };
        assert!(!CompactSignerView::fit_one_request(&narrow, &[(two, view)]));
        let larger = CompactSignerView { memos: 1, ..view };
        assert!(!CompactSignerView::fit_one_request(
            &narrow,
            &[(one, larger)]
        ));
        narrow.max_actions_per_pool = 0;
        assert!(!CompactSignerView::fit_one_request(&narrow, &[(one, view)]));
    }

    #[test]
    fn a_request_plan_counts_the_round_facts() {
        let members = vault_protocol::MAX_SIGNING_ROUND_MEMBERS;
        let each = signing_limits::FACTS / members;
        assert_eq!((members, each), (64, 80));
        let paying = |outputs| SpendShape {
            transparent_outputs: outputs,
            transparent_actions: outputs,
            ..SpendShape::default()
        };
        let view = CompactSignerView::default();
        let mut children = vec![(paying(each), view); members];
        assert!(CompactSignerView::fit_one_request(&policy(), &children));
        // One more output keeps every member and the bytes within their
        // limits and passes only the round's fact limit.
        children[0].0 = paying(each + 1);
        assert_eq!(policy().check_shape(&children[0].0), Ok(()));
        assert!(!CompactSignerView::fit_one_request(&policy(), &children));
    }

    #[test]
    fn a_request_plan_applies_the_version_7_limits() {
        let version_7 = ReviewItemRule::Version7 {
            valued_ironwood_outputs: 0,
        };
        // Quantum-Safe coins to one P2PKH recipient.
        let coins = |inputs| SpendShape {
            quantum_safe_inputs: inputs,
            transparent_outputs: 1,
            transparent_actions: inputs,
            required_signatures: inputs,
            review_items: version_7,
            ..SpendShape::default()
        };
        // Ordinary transparent coins moved to one Quantum-Safe output.
        let move_in = |inputs| SpendShape {
            transparent_inputs: inputs,
            quantum_safe_outputs: 1,
            transparent_actions: inputs,
            required_signatures: inputs,
            review_items: version_7,
            ..SpendShape::default()
        };
        // An Ironwood-funded payment to Quantum-Safe outputs.
        let ironwood = |outputs| SpendShape {
            ironwood_actions: 2,
            quantum_safe_outputs: outputs,
            transparent_actions: outputs,
            required_signatures: 1,
            review_items: version_7,
            ..SpendShape::default()
        };
        // The smallest view that lists a member's Ironwood actions and
        // Quantum-Safe coins.
        let view = |shape: &SpendShape| CompactSignerView {
            version_7_actions: shape.ironwood_actions,
            quantum_safe_inputs: shape.quantum_safe_inputs,
            ..CompactSignerView::default()
        };
        let coin_limit = signing_limits::MAX_PQ_PCZT_BYTES;
        let outputs = signing_limits::MAX_PQ_OUTPUTS;
        let transparent = signing_limits::MAX_PQ_TRANSPARENT_INPUTS;
        let quantum_safe = signing_limits::MAX_PQ_INPUTS;
        assert_eq!(
            (coin_limit, outputs, transparent, quantum_safe),
            (8 * 1024, 16, 20, 16)
        );
        for (fits, over) in [
            (coins(quantum_safe), coins(quantum_safe + 1)),
            (move_in(transparent), move_in(transparent + 1)),
            (ironwood(outputs), ironwood(outputs + 1)),
            // A coin-funded member counts its Ironwood actions as outputs.
            (
                SpendShape {
                    ironwood_actions: 2,
                    transparent_outputs: outputs - 2,
                    ..coins(1)
                },
                SpendShape {
                    ironwood_actions: 2,
                    transparent_outputs: outputs - 1,
                    ..coins(1)
                },
            ),
            // One kind of funds per member, and no Orchard or Sapling.
            (
                move_in(1),
                SpendShape {
                    quantum_safe_inputs: 1,
                    ..move_in(1)
                },
            ),
            (
                move_in(1),
                SpendShape {
                    ironwood_actions: 2,
                    ..move_in(1)
                },
            ),
            (
                ironwood(1),
                SpendShape {
                    orchard_actions: 2,
                    ..ironwood(1)
                },
            ),
            (
                ironwood(1),
                SpendShape {
                    sapling_outputs: 2,
                    ..ironwood(1)
                },
            ),
            // Ironwood notes pay Quantum-Safe outputs, at least one.
            (
                ironwood(1),
                SpendShape {
                    transparent_outputs: 1,
                    ..ironwood(1)
                },
            ),
            (ironwood(1), ironwood(0)),
            // Shielding Quantum-Safe coins adds one padded Ironwood bundle.
            (
                SpendShape {
                    ironwood_actions: 2,
                    transparent_outputs: 0,
                    ..coins(1)
                },
                SpendShape {
                    ironwood_actions: 3,
                    transparent_outputs: 0,
                    ..coins(1)
                },
            ),
            // Ordinary coins leave for Quantum-Safe outputs, but for the one
            // payment step of a TEX payment.
            (
                SpendShape {
                    quantum_safe_outputs: 0,
                    transparent_outputs: 1,
                    ..move_in(1)
                },
                SpendShape {
                    quantum_safe_outputs: 0,
                    transparent_outputs: 1,
                    ..move_in(2)
                },
            ),
        ] {
            assert_eq!(policy().check_shape(&over), Ok(()), "{over:?}");
            assert!(plans(fits, view(&fits)), "{fits:?}");
            assert!(!plans(over, view(&over)), "{over:?}");
        }
        // A view that leaves out the version 7 actions or coins is refused.
        let shield = SpendShape {
            ironwood_actions: 2,
            transparent_outputs: 0,
            ..coins(1)
        };
        assert!(plans(shield, view(&shield)));
        for shape in [shield, ironwood(1)] {
            assert!(!plans(shape, CompactSignerView::default()));
            let compact = CompactSignerView {
                actions: 2,
                ..CompactSignerView::default()
            };
            assert!(!plans(shape, compact));
        }
        assert!(!plans(coins(1), CompactSignerView::default()));
        // A coin-funded PCZT has its own byte limit; an Ironwood-funded one
        // has the ordinary limit.
        let filled = |bytes: usize| CompactSignerView {
            user_address_bytes: bytes - view(&coins(1)).upper_bound_bytes().unwrap(),
            ..view(&coins(1))
        };
        assert!(plans(coins(1), filled(coin_limit)));
        assert!(!plans(coins(1), filled(coin_limit + 1)));
        assert!(!plans(move_in(1), bounded(coin_limit + 1)));
        let larger = CompactSignerView {
            user_address_bytes: coin_limit,
            ..view(&ironwood(1))
        };
        assert!(larger.upper_bound_bytes().unwrap() > coin_limit);
        assert!(plans(ironwood(1), larger));
        // An earlier version has none of these limits.
        let ordinary = SpendShape {
            review_items: ReviewItemRule::Ordinary,
            ..ironwood(outputs + 1)
        };
        assert!(plans(ordinary, bounded(coin_limit + 1)));
    }
}
