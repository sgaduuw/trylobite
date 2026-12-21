// crates/tryfs/src/store.rs: where blocks live while the filesystem
// works on them.
//
// A Store holds copies of blocks in slots: the file server's slots are
// its block windows, the host's (and the tests', mem.tst) a whole disk
// in memory. The filesystem asks for a block by number (`load`) and
// then reads and writes its words through the slot it gets back. A slot
// stays the block's through the next three loads at least: the tree
// never needs more than four blocks at once.
//
// A slot that changed is dirty until `flush` writes it. The store may
// write a dirty block early to make room, but only a fresh one, which
// nothing on the disk points to yet (every changed node is, and so is a
// new data block), and a node written early is sealed (node::seal) so
// that it reads back sound. A flush seals nothing: Fs::commit has sealed
// every new node, children first, since a parent records its children's
// sums. It writes its dirty blocks in any order: what must reach the
// disk before what is the caller's to say, by flushing in turn
// (Fs::commit flushes the tree, then the superblock naming it).
//
// A slot is a Word (the Rust's `Slot`, a usize): Tryst has no type
// aliases, so it is written out. A failure is one of layout.tst's E_
// numbers, a Word, so a result is `Result[T, Word]`.

use key::trytes;
use sum::step;

pub trait Store {
    // Make block `b` available, reading it if need be, and return its
    // slot.
    fn load(inout self, b: Word) -> Result[Word, Word];

    // Make block `b` a block of zeros, dirty, without reading it: a block
    // just allocated. (The Rust's `zero`, a register name in Tryst.)
    fn zeros(inout self, b: Word) -> Result[Word, Word];

    // Word `i` (0 to BLOCK_WORDS - 1) of the block in slot `s`.
    fn word(self, s: Word, i: Word) -> Word;

    // Change word `i` of the block in slot `s`, which makes it dirty.
    fn set_word(inout self, s: Word, i: Word, w: Word);

    // Move `n` words within slot `s` from word `src` to word `to`, as
    // memmove does. (`from` is a keyword in Tryst.)
    fn move_words(inout self, s: Word, src: Word, to: Word, n: Word) {
        if to < src {
            for k in 0..n {
                let w = self.word(s, src + k);
                self.set_word(s, to + k, w);
            }
        } else {
            let mut k = n;
            while k > 0 {
                k -= 1;
                let w = self.word(s, src + k);
                self.set_word(s, to + k, w);
            }
        }
    }

    // Copy `n` words from slot `a`'s word `src` to slot `b`'s word `to`.
    // `a` may be `b`, the ranges overlapping: the copy is then a move, as
    // memmove's, so an implementation must not assume two slots.
    fn copy_words(inout self, a: Word, src: Word, b: Word, to: Word, n: Word) {
        if a == b {
            self.move_words(a, src, to, n);
            return;
        }
        for k in 0..n {
            let w = self.word(a, src + k);
            self.set_word(b, to + k, w);
        }
    }

    // The sum (sum.tst) of the slot's first `n` words, word `skip`
    // counted as 0. A store that can do it faster says so.
    fn sum_words(self, s: Word, n: Word, skip: Word) -> Word {
        let mut sum = 0;
        for i in 0..n {
            let w = if i == skip { 0 } else { self.word(s, i) };
            sum = step(sum, w);
        }
        sum
    }

    // In the leaf in slot `s`, node::find_from's answer for a walk that
    // may start at `at` (ITEMS or an item's position), if the store can
    // work it out faster than node::find_from's own loop.
    fn find(self, _s: Word, _at: Word, _k: [Word], _strict: bool) -> Option[(Word, bool)] {
        None
    }

    // A store that keeps an index of the leaf in slot `s` is told, just
    // before node::insert puts an item of `size` words in at `pos`
    // (`item_added`), node::remove takes the one of `size` words at `pos`
    // out (`item_removed`), or node::resize makes the one at `pos` `new`
    // words from `old` (`item_resized`), so that it can keep it. Nothing
    // else moves an item: node.tst's three functions are the only ones
    // that change where items start, bar a split, which changes N_COUNT
    // and N_USED too (tree.tst, room_at).
    fn item_added(inout self, _s: Word, _pos: Word, _size: Word) {}
    fn item_removed(inout self, _s: Word, _pos: Word, _size: Word) {}
    fn item_resized(inout self, _s: Word, _pos: Word, _old: Word, _new: Word) {}

    // For node::verify: whether the items of the node in slot `s` are
    // laid out as it wants them (N_COUNT of them, with sound lengths,
    // ending where N_USED says), if the store can walk them faster than
    // verify's own loop.
    fn verify_items(self, _s: Word) -> Option[bool] {
        None
    }

    // A word's trytes, low first (key::trytes). A store on a machine that
    // can read them directly says so.
    fn trytes(self, w: Word) -> [Tryte; 3] {
        trytes(w)
    }

    // The block in slot `s` becomes block `to`, dirty: a copy about to
    // change. The block it was keeps what the disk has. The new slot.
    fn copy_to(inout self, s: Word, to: Word) -> Result[Word, Word];

    // Forget block `b`, dirty or not: it is free again.
    fn forget(inout self, b: Word);

    // Whether the node or data block in slot `s` has had its sum checked
    // since it was read, and say that it has. A block this call wrote is
    // checked by construction.
    fn checked(self, s: Word) -> bool;
    fn set_checked(inout self, s: Word);

    // Say that slot `s` holds a node, so that it is sealed (its sequence
    // number and sum filled in, node::seal) if it is written early.
    fn set_node(inout self, s: Word);

    // The commit the nodes written early from now on belong to.
    fn set_seq(inout self, seq: Word);

    // Write every dirty block, in any order, as it is.
    fn flush(inout self) -> Result[(), Word];

    // Drop every change since the last flush: dirty blocks are forgotten,
    // and read again from the disk if needed.
    fn discard(inout self);
}
