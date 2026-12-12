//! trynum: the ternary number types for trylobite's Rust.
//!
//! trylobite's Rust compiles for a 32-bit binary target, whose integers
//! truncate words by accident and run 64-bit arithmetic as two halves
//! (docs/rust-subset.md, the integer rule). These types replace them:
//!
//! - [`Trit`], [`Tryte`], [`Word`] and [`DWord`] for ordinary values:
//!   one trit, 9, 27 and 54 trits, each a balanced range.
//! - [`B32`] and [`B64`] for algorithms defined in binary (SHA-256, the
//!   curve arithmetic, checksums), with wrapping arithmetic only.
//! - [`Float`], the machine's ternary floating point (detrytus isa.md
//!   7.11), one word, in place of Rust's binary `f32` and `f64`.
//!
//! On detrytus, `Word`'s operations are the machine's builtins, each one
//! instruction on the word (detrytus docs/rust.md, "Words and the
//! machine"). A word crosses a function boundary as two binary limbs,
//! joined and split by the translator, so the methods are `#[inline]`
//! and a chain of them fuses in the caller. On the host they are plain
//! Rust giving the same results, so host tests check what the machine
//! does. Only `sys` knows which it is.
//!
//! The rules every ternary type follows: an overflow wraps into the range
//! in a release build, as the ISA does, and aborts under
//! `debug_assertions`; division by zero aborts in every build; widening
//! is `From`, and narrowing is a method that returns an `Option`; where
//! wrapping is the point (a counter in binary), a `wrapping_` method says
//! so by name, as `B32::wrapping_from_word` does. The integer inside
//! each type is private.
//!
//! `Debug` exists only in host test builds (docs/rust-subset.md,
//! `derive-debug`): in trynum's own under `cfg(test)`, and in a
//! dependent's through the `debug` feature, which it enables only in its
//! `[dev-dependencies]`, so that its `assert_eq!` can print trynum values
//! while nothing trylobite builds for detrytus carries a `Debug` impl:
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
mod decimal;
mod dword;
mod float;
#[cfg(not(target_arch = "riscv32"))]
mod float_host;
mod sys;
mod trit;
mod tryte;
mod word;

pub use binary::{B32, B64};
pub use dword::DWord;
pub use float::Float;
pub use trit::Trit;
pub use tryte::Tryte;
pub use word::Word;
