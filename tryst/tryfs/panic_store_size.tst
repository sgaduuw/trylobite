// A program that must panic, as a Rust #[should_panic] test would
// (panic_negative_block.tst says how these run). MemStore::new refuses a
// negative size, which the Rust's usize cannot be, rather than making an
// empty disk.
//
// panics: tryfs: a MemStore holds 0 blocks or more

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

fn main() -> Word {
    mem::MemStore::new(-1).len()
}
