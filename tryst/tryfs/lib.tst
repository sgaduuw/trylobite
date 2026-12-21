// The trylobite filesystem (docs/filesystem.md) in Tryst, detrytus's
// own language (detrytus docs/tryst.md): crates/tryfs ported a module at
// a time, each with its Rust tests carried as #[test] functions. The
// Rust crate stays, and stays the one the file server and the host's
// disk tool build on, until its last Rust user moves.
//
// `make tryst-test` builds this file's test image and runs it on the
// emulator. A module's paths start here, at the root, so the modules
// build as one image, and its tests run in the order of the `mod`
// items below. tests.rs's two longest tests, its sweeps, are a second
// image (sweeps_image.tst), model_tests.rs's test a third
// (model_image.tst), and power.rs's tests of its script of ops but the
// torn superblocks' (power_script.tst) a fourth (power_image.tst), run
// beside this one, so that no image takes much longer than the sweeps.
// The Rust tests not carried are in STAGE3.md, with what each needs.
//
// layout.tst is include/layout.s's numbers, each a Word, or a DWord
// past one, written by tools/layout-tst (`make tryst`), so that no
// number is repeated.

mod layout;
mod consts;
mod sum;
mod key;
mod tree;
mod extent;
mod bits;
mod store;
mod mem;
mod node;
mod fs;
mod ops;
mod data;
mod inline;
mod escape;
mod check;
mod common;
mod tests;
mod data_tests;
mod inline_tests;
mod check_tests;
mod supers_tests;
mod reserve_tests;
mod power;
mod power_ops;
mod power_torn;
mod same_state_tests;
