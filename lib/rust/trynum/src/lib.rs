//! trynum: the ternary integer types for trylobite's Rust.
//!
//! trylobite's Rust compiles for a 32-bit binary target, whose integers
//! truncate words by accident and run 64-bit arithmetic as two halves
//! (docs/rust-subset.md, the integer rule). These types replace them:
//!
//! - [`Trit`], [`Tryte`], [`Word`] and [`DWord`] for ordinary values:
//!   one trit, 9, 27 and 54 trits, each a balanced range.
//! - [`B32`] and [`B64`] for algorithms defined in binary (SHA-256, the
//!   curve arithmetic, checksums), with wrapping arithmetic only.
//!
//! On detrytus, `Word`'s operations are the machine's single-instruction
//! builtins (detrytus docs/rust.md, "Words and the machine"); on the host
//! they are plain Rust giving the same results, so host tests check what
//! the machine does. Only `sys` knows which it is.
//!
//! The rules every ternary type follows: an overflow wraps into the range
//! in a release build, as the ISA does, and aborts under
//! `debug_assertions`; division by zero aborts in every build; widening
//! is `From`, and narrowing is a method that returns an `Option`. The
//! integer inside each type is private.

#![no_std]

mod binary;
mod dword;
mod sys;
mod trit;
mod tryte;
mod word;

pub use binary::{B32, B64};
pub use dword::DWord;
pub use trit::Trit;
pub use tryte::Tryte;
pub use word::Word;
