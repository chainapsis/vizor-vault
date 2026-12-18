//! The counts that Vault's payment limits bound, and a conservative size of
//! the compact signer view that carries them.
//!
//! Vault checks every payment member with [`SpendPolicy::check_shape`]. A
//! producer that builds signing requests calls the same check, and
//! [`CompactSignerView::upper_bound_bytes`], before it shows a request, so it
//! never offers one Vault will refuse for its size.

use super::{SpendError, SpendPolicy};

/// The action and item counts of one payment PCZT, as Vault counts them.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SpendShape {
    /// Orchard actions, padding included.
    pub orchard_actions: usize,
    /// Ironwood actions, padding included.
    pub ironwood_actions: usize,
    pub sapling_spends: usize,
    pub sapling_outputs: usize,
    pub transparent_inputs: usize,
    pub transparent_outputs: usize,
    /// ZIP 317 transparent logical actions: the larger of the inputs and the
    /// serialized outputs divided by the standard P2PKH output size.
    pub transparent_actions: usize,
    /// Signatures Vault would make: real Orchard, Ironwood and Sapling spends
    /// and transparent inputs.
    pub required_signatures: usize,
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
    /// an output item, every other spend, output and input one.
    pub fn review_items(&self) -> Option<usize> {
        self.orchard_actions
            .checked_mul(2)?
            .checked_add(self.ironwood_actions.checked_mul(2)?)?
            .checked_add(self.sapling_spends)?
            .checked_add(self.sapling_outputs)?
            .checked_add(self.transparent_inputs)?
            .checked_add(self.transparent_outputs)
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

/// An Orchard and Ironwood payment as the pinned SDK's compact signer view
/// (`SignerView::Compact`) encodes it, without Sapling or transparent parts.
///
/// Each action carries one output. An output that pays an address keeps its
/// note plaintext; padding and the outputs of spend-only actions keep their
/// full ciphertext and cost more.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CompactSignerView {
    /// Orchard and Ironwood actions together, padding included.
    pub actions: usize,
    /// Actions whose output pays an address: recipients and change.
    pub paying_outputs: usize,
    /// UTF-8 bytes of the user addresses attached to outputs.
    pub user_address_bytes: usize,
    /// Paying outputs whose memo is not the empty memo.
    pub memos: usize,
}

impl CompactSignerView {
    /// Fixed fields and two bundle headers.
    const BASE_BYTES: usize = 1_024;
    /// An action that pays an address, with a dummy or a real spend. The
    /// fixtures measure 614 bytes at most.
    const PAYING_ACTION_BYTES: usize = 640;
    /// An action whose output keeps its ciphertext, with a real or dummy
    /// spend. The fixtures measure 1,129 bytes at most.
    const OTHER_ACTION_BYTES: usize = 1_160;
    /// A full memo plaintext and its length.
    const MEMO_BYTES: usize = 512 + 3;

    /// An upper bound of the compact signer view's serialized length, or
    /// `None` for an inconsistent shape. The vault-test-host Gift Card and
    /// multiple-recipient fixtures hold this bound for every shape they build.
    pub fn upper_bound_bytes(&self) -> Option<usize> {
        let other = self.actions.checked_sub(self.paying_outputs)?;
        if self.memos > self.paying_outputs {
            return None;
        }
        Self::BASE_BYTES
            .checked_add(self.paying_outputs.checked_mul(Self::PAYING_ACTION_BYTES)?)?
            .checked_add(other.checked_mul(Self::OTHER_ACTION_BYTES)?)?
            .checked_add(self.user_address_bytes)?
            .checked_add(self.memos.checked_mul(Self::MEMO_BYTES)?)
    }

    /// Whether the bound fits one signing request's PCZT budget, which also
    /// bounds a single signer PCZT.
    pub fn fits_one_request(&self) -> bool {
        self.upper_bound_bytes()
            .is_some_and(|bytes| bytes <= vault_protocol::MAX_SIGNING_TOTAL_PCZT_BYTES)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use vault_protocol::{NetworkId, signing_limits};

    fn shape() -> SpendShape {
        SpendShape {
            orchard_actions: 0,
            ironwood_actions: 104,
            sapling_spends: 0,
            sapling_outputs: 0,
            transparent_inputs: 0,
            transparent_outputs: 0,
            transparent_actions: 0,
            required_signatures: 1,
        }
    }

    #[test]
    fn a_100_card_group_passes_and_each_limit_refuses_one_over() {
        let policy = SpendPolicy::provisional(NetworkId::Testnet);
        assert_eq!(policy.check_shape(&shape()), Ok(()));
        let per_pool = signing_limits::MAX_ACTIONS_PER_POOL;
        let both = SpendShape {
            orchard_actions: per_pool,
            ironwood_actions: per_pool,
            ..shape()
        };
        assert_eq!(
            both.total_actions(),
            Some(signing_limits::MAX_TOTAL_ACTIONS)
        );
        assert_eq!(both.review_items(), Some(signing_limits::MAX_REVIEW_ITEMS));
        assert_eq!(policy.check_shape(&both), Ok(()));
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
                transparent_actions: 1,
                ..both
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
        let items = SpendShape {
            transparent_outputs: 1,
            ..both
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
    fn the_compact_view_bound_refuses_inconsistent_shapes() {
        let view = CompactSignerView {
            actions: 104,
            paying_outputs: 104,
            user_address_bytes: 11_000,
            memos: 0,
        };
        assert_eq!(view.upper_bound_bytes(), Some(1_024 + 104 * 640 + 11_000));
        assert!(view.fits_one_request());
        for invalid in [
            CompactSignerView {
                paying_outputs: 105,
                ..view
            },
            CompactSignerView { memos: 105, ..view },
        ] {
            assert_eq!(invalid.upper_bound_bytes(), None);
            assert!(!invalid.fits_one_request());
        }
    }
}
