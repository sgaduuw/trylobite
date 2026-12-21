// The fourth test image: power.rs's tests of its script of ops
// (power_script.tst; power_ops.tst runs the script), which cut each op's
// commit at every block write, so that `make -j tryst-test` runs them
// beside the other images; the torn superblocks' tests (power_torn.tst)
// are in lib.tst's. Like the sweeps' image, it runs the leaf modules'
// own tests again, which are short.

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
mod power_ops;
mod power_script;
