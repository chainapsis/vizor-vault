//! Online-only fixture, proving, and finalization host for Seal G1.
//!
//! This crate deliberately contains proving and extraction dependencies. It is
//! not linked into the signer core or either future mobile application.

pub mod finalization;
pub mod fixture;
pub mod signed_fixture;
