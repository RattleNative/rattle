// Copyright 2026 Anthropic PBC
// SPDX-License-Identifier: Apache-2.0

//! macOS ARM64 `cdylib` entry crate for `libantt_facade.dylib`.
//!
//! Re-exports `antt_facade_inner` (from `facade-crate/`, pointing at `compiler/antt-facade`)
//! at the crate root (aliased as `::antt_facade` for `antt.shims`) and compiles all
//! `rattle_shim_*` C ABI functions with Rust's standard macOS allocator.

extern crate self as antt_facade;

pub use antt_facade_inner::*;

#[path = "antt.shims"]
pub mod shims;
