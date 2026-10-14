//! Online-only synthetic fixture, proving, and finalization host.
//!
//! This crate deliberately contains proving and extraction dependencies. It is
//! not linked into the signer core or either future mobile application.

pub mod finalization;
pub mod fixture;
pub mod independent_batch_fixture;
pub mod linked_tex_fixture;
pub mod multiple_recipient_fixture;
pub mod native_vault_independent_batch_fixture;
pub mod native_vault_multiple_recipient_fixture;
pub mod signed_fixture;

pub mod qr_fixture;
pub mod receive_fixture;
pub mod vault_fixture;
