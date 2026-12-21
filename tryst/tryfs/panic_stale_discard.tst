// A program that must panic: a MemStore whose disk a newer one took
// stops, as mem.tst says, rather than changing the newer store's disk.
// Here the stale handle's discard is the first use after its disk was
// taken: with no check it restores its own undo over the newer store's
// change, and the newer store reads back 0, not 7.
//
// panics: tryfs: a MemStore whose disk a newer one took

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

use store::Store;
use mem::MemStore;

fn main() -> Word {
    let mut old = MemStore::new(1);
    let s = old.load(0).unwrap();
    old.set_word(s, 0, 5);
    // Three more, then a fourth, which takes old's disk (DISKS is 4).
    let _a = MemStore::new(1);
    let _b = MemStore::new(1);
    let _c = MemStore::new(1);
    let mut d = MemStore::new(1);
    let t = d.load(0).unwrap();
    d.set_word(t, 0, 7);
    old.discard();
    d.word(t, 0)
}
