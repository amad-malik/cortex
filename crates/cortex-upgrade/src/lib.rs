//! `cortex upgrade` (piece 14): the manifest rules, the choice of a release, and (later) the release
//! layout and the upgrade state machine. Design `the internal design notes`, test
//! definitions `the internal design notes`.
//!
//! This crate depends on `cortex-types` only (no other piece); the `cortex-cli` calls it.

pub mod choose;
pub mod compose;
pub mod engine;
pub mod fetch;
pub mod http;
pub mod layout;
pub mod manifest;
pub mod members;
pub mod ports;
pub mod provider;
pub mod real;
pub mod stack_env;
pub mod stage;
mod text;
pub mod unpack;
pub mod verify;
pub mod version;
