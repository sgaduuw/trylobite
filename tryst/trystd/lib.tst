// trystd in Tryst: what the programs of bin/ written in Tryst share, as
// crates/trystd is for those in Rust. Only what needs no heap so far:
// the heap, Vec, String and formatted output come with Tryst's stage 3,
// part 2 (docs/superpowers/plans/2026-12-22-tryst-programs-pr1.md).
//
// tools/fs.py names it to the compiler as `trystd`, with `layout`, the
// numbers of include/layout.s, which it writes for each build. An address
// is a Word throughout, made a pointer only where memory is read or
// written, since a pointer to a slice does not exist. A failed call's
// error is its negative code, an E_ number, which error.tst puts in words.

pub mod sys;
pub mod env;
pub mod io;
pub mod fs;
pub mod error;
pub mod os;
