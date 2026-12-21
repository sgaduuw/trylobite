// The second test image: tests.rs's two sweeps (sweeps.tst), which take
// most of the tests' steps, so that `make -j tryst-test` runs them beside
// lib.tst's image. An image runs every test in the modules it holds, so
// this one runs the leaf modules' own tests again (bits, key, sum,
// extent, node, fs, tree), which are short; it holds none of the other
// test modules.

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
mod sweeps;
