//! trynum: ternary numbers for the host's disk tool.
//!
//! `crates/tryfs` and `tools/rust/tryfs` read and write a disk of words
//! and trytes, and work them out as the machine does
//! (docs/rust-subset.md, the integer rule):
//!
//! - [`Tryte`] and [`Word`] are 9 and 27 trits, each a balanced range.
//! - [`B32`] is 32 bits, for a set of blocks kept a bit each.
//!
//! An overflow of a word wraps into the range in a release build, as the
//! ISA does, and aborts under `debug_assertions`; division by zero aborts
//! in every build; widening is `From`, and narrowing is a method that
//! returns an `Option`; where wrapping is the point, a `wrapping_` method
//! says so by name. The integer inside each type is private.

#![no_std]

mod binary;
mod tryte;
mod word;

pub use binary::B32;
pub use tryte::Tryte;
pub use word::Word;
