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
//!
//! `Debug` exists only in host test builds (docs/rust-subset.md,
//! `derive-debug`): in trynum's own under `cfg(test)`, and in a
//! dependent's through the `debug` feature, which it enables only in its
//! `[dev-dependencies]`, so that its `assert_eq!` can print trynum values:
//!
//! ```toml
//! [dependencies]
//! trynum = { path = "../trynum" }
//!
//! [dev-dependencies]
//! trynum = { path = "../trynum", features = ["debug"] }
//! ```

#![no_std]

mod binary;
mod tryte;
mod word;

pub use binary::B32;
pub use tryte::Tryte;
pub use word::Word;
