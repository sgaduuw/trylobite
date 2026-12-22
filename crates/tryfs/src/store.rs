//! Where blocks live while the filesystem works on them.
//!
//! A [`Store`] holds copies of blocks in slots: fsck's slots are its block
//! windows, the host's are a whole disk image in memory.
//! The filesystem asks for a block by number ([`Store::load`]) and then
//! reads and writes its words through the slot it gets back. A slot
//! stays the block's through the next three loads at least: the tree
//! never needs more than four blocks at once.
//!
//! A slot that changed is dirty until [`Store::flush`] writes it. The
//! store may write a dirty block early to make room, but only a fresh
//! one, which nothing on the disk points to yet (every changed node is,
//! and so is a new data block), and a node written early is sealed
//! ([`crate::node::seal`]) so that it reads back sound. A flush seals
//! nothing: [`crate::Fs::commit`] has sealed every new node, children
//! first, since a parent records its children's sums. It writes its dirty
//! blocks in any order: what must reach the disk before what is the
//! caller's to say, by flushing in turn ([`crate::Fs::commit`] flushes
//! the tree, then the superblock naming it).

use trynum::{Tryte, Word};

use crate::Result;

/// A block's place in the store.
pub type Slot = usize;

pub trait Store {
    /// Make block `b` available, reading it if need be, and return its
    /// slot.
    fn load(&mut self, b: Word) -> Result<Slot>;

    /// Make block `b` a block of zeros, dirty, without reading it: a
    /// block just allocated.
    fn zero(&mut self, b: Word) -> Result<Slot>;

    /// Word `i` (0 to BLOCK_WORDS - 1) of the block in slot `s`.
    fn word(&self, s: Slot, i: usize) -> Word;

    /// Change word `i` of the block in slot `s`, which makes it dirty.
    fn set_word(&mut self, s: Slot, i: usize, w: Word);

    /// Move `n` words within slot `s` from word `from` to word `to`, as
    /// memmove does.
    fn move_words(&mut self, s: Slot, from: usize, to: usize, n: usize) {
        if to < from {
            for k in 0..n {
                let w = self.word(s, from + k);
                self.set_word(s, to + k, w);
            }
        } else {
            for k in (0..n).rev() {
                let w = self.word(s, from + k);
                self.set_word(s, to + k, w);
            }
        }
    }

    /// Copy `n` words from slot `a`'s word `from` to slot `b`'s word `to`.
    /// `a` may be `b`, the ranges overlapping: the copy is then a move,
    /// as memmove's, so an implementation must not assume two slots.
    fn copy_words(&mut self, a: Slot, from: usize, b: Slot, to: usize, n: usize) {
        if a == b {
            return self.move_words(a, from, to, n);
        }
        for k in 0..n {
            let w = self.word(a, from + k);
            self.set_word(b, to + k, w);
        }
    }

    /// The block in slot `s` becomes block `to`, dirty: a copy about to
    /// change. The block it was keeps what the disk has. The new slot.
    /// The sum (sum.rs) of the slot's first `n` words, word `skip`
    /// counted as 0. A store that can do it faster says so.
    fn sum_words(&self, s: Slot, n: usize, skip: usize) -> Word {
        let mut sum = Word::ZERO;
        for i in 0..n {
            let w = if i == skip { Word::ZERO } else { self.word(s, i) };
            sum = crate::sum::step(sum, w);
        }
        sum
    }

    /// In the leaf in slot `s`, node::find_from's answer for a walk that
    /// may start at `from` (ITEMS or an item's position), if the store
    /// can work it out faster than node::find_from's own loop.
    fn find(&self, _s: Slot, _from: usize, _k: &[Word], _strict: bool) -> Option<(usize, bool)> {
        None
    }

    /// (Of the hooks that follow and `find`: a store may note state in them
    /// though they take `&self` or `&mut self` as they do; the file server's
    /// slot arrays, which the Tryst port's store keeps through the same
    /// hooks, live in its own memory, which these calls write.)
    ///
    /// A store that keeps an index of the leaf in slot `s` is told, just
    /// before node::insert puts an item of `size` words in at `pos`
    /// (`item_added`), node::remove takes the one of `size` words at `pos`
    /// out (`item_removed`), or node::resize makes the one at `pos` `new`
    /// words from `old` (`item_resized`), so that it can keep it. Nothing
    /// else moves an item: node.rs's three functions are the only ones
    /// that change where items start, bar a split, which changes
    /// N_COUNT and N_USED too (tree.rs, room_at).
    fn item_added(&mut self, _s: Slot, _pos: usize, _size: usize) {}
    fn item_removed(&mut self, _s: Slot, _pos: usize, _size: usize) {}
    fn item_resized(&mut self, _s: Slot, _pos: usize, _old: usize, _new: usize) {}

    /// For [`crate::node::verify`]: whether the items of the node in slot
    /// `s` are laid out as it wants them (N_COUNT of them, with sound
    /// lengths, ending where N_USED says), if the store can walk them
    /// faster than verify's own loop, and so may take the chance to note
    /// where they are (`item_added` and the rest keep it up).
    fn verify_items(&self, _s: Slot) -> Option<bool> {
        None
    }

    /// A word's trytes, low first (key::trytes). A store on a machine
    /// that can read them directly says so.
    fn trytes(&self, w: Word) -> [Tryte; 3] {
        crate::key::trytes(w)
    }

    fn copy_to(&mut self, s: Slot, to: Word) -> Result<Slot>;

    /// Forget block `b`, dirty or not: it is free again.
    fn forget(&mut self, b: Word);

    /// Whether the node or data block in slot `s` has had its sum checked
    /// since it was read, and say that it has. A block this call wrote is
    /// checked by construction.
    fn checked(&self, s: Slot) -> bool;
    fn set_checked(&mut self, s: Slot);

    /// Say that slot `s` holds a node, so that it is sealed (its sequence
    /// number and sum filled in, [`crate::node::seal`]) if it is written
    /// early.
    fn set_node(&mut self, s: Slot);

    /// The commit the nodes written early from now on belong to.
    fn set_seq(&mut self, seq: Word);

    /// Write every dirty block, in any order, as it is.
    fn flush(&mut self) -> Result<()>;

    /// Drop every change since the last flush: dirty blocks are
    /// forgotten, and read again from the disk if needed.
    fn discard(&mut self);
}
