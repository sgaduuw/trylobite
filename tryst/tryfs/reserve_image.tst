// The fifth test image: the reserve's sizing on a 7,000-block disk
// (reserve_size.tst), apart from the others for the memory it takes
// (the Makefile's TRYST_RESERVE_PAGES). It runs the leaf modules' own
// tests again, as sweeps_image.tst does.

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
mod reserve_size;
