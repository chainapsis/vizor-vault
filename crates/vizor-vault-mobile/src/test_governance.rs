//! Public synthetic governance fixtures shared by private unit-test modules.
use vizor_vault_core::{
    governance::{GovernanceContext, PaddingOpening, RealNoteOpening, context_key},
    signing_account::SigningAccountContext,
};

#[path = "../../test-support/governance/governance_fixture.rs"]
pub(crate) mod fixtures;
#[path = "../../test-support/governance/governance_recoverable_fixture.rs"]
pub(crate) mod recoverable;
#[path = "../../test-support/governance/governance.rs"]
pub(crate) mod support;
