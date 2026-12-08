//! The B-tree: finding, putting and deleting items by key.
//!
//! Every change copies the nodes it touches, from the leaf up to the
//! root ([`Fs::cow`]), unless this call has copied them already. A leaf
//! that would overflow splits in two by words, and the split goes up
//! the path; a root that splits gets a new root above it. A node left
//! empty is taken out of its parent, and a root with one child gives way
//! to it. There are no sibling links, which copy-on-write would have to
//! keep up: the next leaf is found from the parent's next key.

use core::cmp::Ordering;

use trynum::Word;

use crate::fs::Fs;
use crate::key::{self, Key};
use crate::consts::*;
use crate::layout;
use crate::node;
use crate::shim;
use crate::store::{Slot, Store};
use crate::Result;

/// Levels a tree may have: far more than growth or churn reaches (churn
/// can make four, since delete never merges leaves).
pub(crate) const DEPTH: usize = 8;

/// The words of the longest value an [`Item`] holds, an inode's. An
/// inline value is longer, and is read and written in its leaf
/// ([`Fs::size_value`]) instead.
pub const VALUE_MAX: usize = INODE_WORDS;

/// Words the longest item [`Fs::size_value`] makes may take: an eighth of
/// a leaf's room, so that either half of a split has room for it.
const SIZED_MAX: usize = node::ROOM / 8;

// An inline item of INLINE_MAX trytes, three to a word, under its
// two-word key, is one of those.
const _: () = assert!(IT_KEY + 2 + (layout::INLINE_MAX as usize).div_ceil(3) <= SIZED_MAX);

// An extent of EXT_MAX blocks is as long a value, no more: it sits in an
// Item on the file server's stack. That stack's old limit, 9,597 trytes
// (tools/server.py, before the server mapped its stack at boot), is why
// EXT_MAX was held to 12; it is left as it is.
const _: () = assert!(EX_SUMS + EXT_MAX == VALUE_MAX);

/// The way from the root down to a leaf: each node's block, and the
/// position in it of the item leading down.
struct Path {
    depth: usize,
    block: [Word; DEPTH],
    pos: [usize; DEPTH],
}

/// An item found: its key and its value, cut to VALUE_MAX words. An
/// inline value is longer, so an Item holding one holds only its first
/// VALUE_MAX words: never put one back ([`Fs::put`] refuses an inline
/// key in a debug build), and read inline values in the leaf
/// ([`Fs::find_value`]).
pub struct Item {
    pub key: Key,
    pub len: usize,
    pub value: [Word; VALUE_MAX],
}

impl Item {
    pub const fn new() -> Item {
        Item { key: Key::empty(), len: 0, value: [Word::ZERO; VALUE_MAX] }
    }

    pub fn value(&self) -> &[Word] {
        &self.value[..self.len]
    }
}

impl<S: Store> Fs<S> {
    /// node::find in leaf `b`, in slot `s`, starting where the last
    /// search in it ended (`cursor`) if the tree has not changed since,
    /// and remember where this one ends. A file read through looks up its
    /// extents in turn, each after the last in the same leaf: from the
    /// first item, each walk passed every earlier inode's items again.
    ///
    /// The generation is what makes a block's reuse safe: a committed
    /// leaf that changes is copied and its block freed, and two commits
    /// on the block may hold another leaf, its items elsewhere, while
    /// the cursor still names it (nothing but a search of a committed
    /// leaf replaces it). Every change moves the generation on, so a
    /// position is used only in the tree it was found in. Only a leaf
    /// checked against its parent's sum is remembered, so that a leaf
    /// read again from the disk within that tree is the same node, its
    /// items where they were: not a fresh one, which may be written early
    /// and read back checked by its own sum alone, nor the root a delete
    /// gave way to before the commit, checked the same way (Fs::child).
    fn find_in(&mut self, b: Word, s: Slot, k: &[Word], strict: bool) -> (usize, bool) {
        let from = match self.cursor {
            Some((cb, pos, g)) if cb == shim::i(b) && g == self.generation => pos,
            _ => node::ITEMS,
        };
        let (pos, exact) = node::find_from(&self.store, s, from, k, strict);
        let own_sum_only = self.fresh.has(b) || (shim::i(b) == self.root && self.root != self.live.root);
        if pos < node::end(&self.store, s) && !own_sum_only {
            self.cursor = Some((shim::i(b), pos, self.generation));
        }
        (pos, exact)
    }

    /// Go down from the root to the leaf that holds `k`, or would.
    fn descend(&mut self, k: &[Word], path: &mut Path) -> Result<()> {
        let mut b = shim::w(self.root);
        let mut sum = shim::w(self.live.sum); // the root's, as the root table records it
        path.depth = 0;
        loop {
            if path.depth == DEPTH {
                return Err(E_IO);
            }
            let s = self.child(shim::i(b), shim::i(sum))?;
            path.block[path.depth] = b;
            if node::level(&self.store, s) == Word::ZERO {
                path.depth += 1;
                return Ok(());
            }
            if node::count(&self.store, s) == 0 {
                return Err(E_IO); // an inner node always has a child
            }
            let (pos, _) = node::child_for(&self.store, s, k);
            path.pos[path.depth] = pos;
            path.depth += 1;
            b = node::value(&self.store, s, pos, CH_BLOCK);
            sum = node::value(&self.store, s, pos, CH_SUM);
        }
    }

    /// The first item whose key is `k` or more (more than `k` when
    /// `strict`), into `out`: false if there is none. A value longer than
    /// VALUE_MAX words (an inline one) is cut to VALUE_MAX, with `len`
    /// saying so, not its own length: its key is right, its words are
    /// not all there (see [`Item`]).
    pub fn seek(&mut self, k: &Key, strict: bool, out: &mut Item) -> Result<bool> {
        // Where to look again when the leaf ends before an item: the
        // next leaf's first key. Rare, so made only then (keys are big to
        // copy).
        let mut again: Option<Key> = None;
        let mut strict = strict;
        loop {
            let kw = match &again {
                Some(a) => a.words(),
                None => k.words(),
            };
            let mut b = shim::w(self.root);
            let mut sum = shim::w(self.live.sum); // the root's, as the root table records it
            let mut upper: Option<(Word, usize)> = None; // the next leaf's separator
            let mut levels = 0;
            let s = loop {
                levels += 1;
                if levels > DEPTH {
                    return Err(E_IO);
                }
                let s = self.child(shim::i(b), shim::i(sum))?;
                if node::level(&self.store, s) == Word::ZERO {
                    break s;
                }
                if node::count(&self.store, s) == 0 {
                    return Err(E_IO);
                }
                let (pos, next) = node::child_for(&self.store, s, kw);
                if let Some(next) = next {
                    upper = Some((b, next));
                }
                b = node::value(&self.store, s, pos, CH_BLOCK);
                sum = node::value(&self.store, s, pos, CH_SUM);
            };
            let (pos, _) = self.find_in(b, s, kw, strict);
            if pos < node::end(&self.store, s) {
                node::key_into(&self.store, s, pos, &mut out.key);
                out.len = node::vlen(&self.store, s, pos).min(VALUE_MAX);
                for i in 0..out.len {
                    out.value[i] = node::value(&self.store, s, pos, i);
                }
                return Ok(true);
            }
            match upper {
                Some((ub, next)) => {
                    let s = self.node(shim::i(ub))?;
                    let mut a = Key::empty();
                    node::key_into(&self.store, s, next, &mut a);
                    again = Some(a);
                    strict = false;
                }
                None => return Ok(false),
            }
        }
    }

    /// The item whose key is `k`, into `out`: false if there is none.
    pub fn get(&mut self, k: &Key, out: &mut Item) -> Result<bool> {
        Ok(self.seek(k, false, out)? && key::cmp(out.key.words(), k.words()) == Ordering::Equal)
    }

    /// Put an item of key `k` and value `v`, in place of one of that key
    /// if there is one. Never an inline value: those are sized in their
    /// leaf ([`Fs::size_value`]), and one put back from an [`Item`] would
    /// lose every word past VALUE_MAX.
    pub fn put(&mut self, k: &Key, v: &[Word]) -> Result<()> {
        // Checked in debug builds only: the file server's image and its
        // stack have no room to spare, and no caller passes one.
        debug_assert!(k.kind() != K_INLINE, "an inline value is never put: it would be cut to an Item's");
        self.forget_for(k);
        let mut path = Path { depth: 0, block: [Word::ZERO; DEPTH], pos: [0; DEPTH] };
        self.descend(k.words(), &mut path)?;
        let b = shim::w(self.cow(shim::i(path.block[path.depth - 1]))?);
        let s = self.node(shim::i(b))?;
        let (pos, exact) = node::find(&self.store, s, k.words(), false);
        let split = if exact && node::vlen(&self.store, s, pos) == v.len() {
            // The same size: the new value over the old, as an inode's
            // record is at every write.
            let at = node::value_at(&self.store, s, pos);
            for (i, &w) in v.iter().enumerate() {
                self.store.set_word(s, at + i, w);
            }
            None
        } else {
            if exact {
                node::remove(&mut self.store, s, pos);
            }
            self.insert_at(b, pos, k, v)?
        };
        self.up(&path, b, split)
    }

    /// Make the value of item `k` exactly `vlen` words, in its leaf: put
    /// there as zeros if it is absent, its old words kept and new ones
    /// zero if it grows, its tail cut if it shrinks. For a value too long
    /// for an [`Item`] (an inline one): the leaf's block, fresh, and the
    /// value's first word in it, where the caller reads and writes it.
    /// The caller loads that block just before, since any other load may
    /// move it to another slot. E_INVAL for an item of more than an
    /// eighth of a leaf.
    pub fn size_value(&mut self, k: &Key, vlen: usize) -> Result<(Word, usize)> {
        if IT_KEY + k.len + vlen > SIZED_MAX {
            return Err(E_INVAL);
        }
        self.forget_for(k);
        let mut path = Path { depth: 0, block: [Word::ZERO; DEPTH], pos: [0; DEPTH] };
        self.descend(k.words(), &mut path)?;
        let b = shim::w(self.cow(shim::i(path.block[path.depth - 1]))?);
        let s = self.node(shim::i(b))?;
        let (pos, exact) = node::find(&self.store, s, k.words(), false);
        let old = if exact { node::vlen(&self.store, s, pos) } else { 0 };
        let need = if exact { vlen.saturating_sub(old) } else { IT_KEY + k.len + vlen };
        let (hb, hpos, split) = self.room_at(b, pos, need, exact)?;
        let s = self.node(shim::i(hb))?;
        if exact {
            node::resize(&mut self.store, s, hpos, vlen);
        } else {
            node::insert_zeroed(&mut self.store, s, hpos, k, vlen);
        }
        let at = node::value_at(&self.store, s, hpos);
        self.up(&path, b, split)?;
        Ok((hb, at))
    }

    /// Where the value of item `k` is, without copying it: its leaf's
    /// block, the value's first word in it and its length, or None if
    /// there is no such item. For a value too long for an [`Item`] (an
    /// inline one). The nodes on the way are checked as for any read; the
    /// caller loads the leaf ([`Fs::node`]) right before using it, since
    /// any other load may move it to another slot. Not inlined, so that
    /// its path is in no caller's frame on the file server's stack.
    #[inline(never)]
    pub fn find_value(&mut self, k: &Key) -> Result<Option<(Word, usize, usize)>> {
        let mut path = Path { depth: 0, block: [Word::ZERO; DEPTH], pos: [0; DEPTH] };
        self.descend(k.words(), &mut path)?;
        let b = path.block[path.depth - 1];
        let s = self.node(shim::i(b))?;
        let (pos, exact) = self.find_in(b, s, k.words(), false);
        if !exact {
            return Ok(None);
        }
        Ok(Some((b, node::value_at(&self.store, s, pos), node::vlen(&self.store, s, pos))))
    }

    /// Finish a change to fresh leaf `b` on `path`: copy each node above
    /// it and point it at the fresh child, put in the separator of a
    /// split, splitting in turn, and give a root that split a new root.
    ///
    /// Not inlined, and room_at always is: once size_value calls both too,
    /// the compiler's own choice took the file server's deepest chain (a
    /// rename freeing a file's data, putting a cut extent) 177 trytes past
    /// its stack, and put and up apart, with room_at in insert_at, is the
    /// shape that fits.
    #[inline(never)]
    fn up(&mut self, path: &Path, b: Word, split: Option<(Key, Word)>) -> Result<()> {
        let (mut b, mut split) = (b, split);
        let mut level = path.depth - 1;
        while level > 0 {
            level -= 1;
            let child = b;
            b = shim::w(self.cow(shim::i(path.block[level]))?);
            let s = self.node(shim::i(b))?;
            let pos = path.pos[level];
            // The child is fresh: its sum is filled in at the commit.
            let at = node::value_at(&self.store, s, pos);
            self.store.set_word(s, at + CH_BLOCK, child);
            split = match split {
                None => None,
                Some((sep, right)) => {
                    let next = pos + node::size(&self.store, s, pos);
                    self.insert_at(b, next, &sep, &[right, Word::ZERO])?
                }
            };
        }
        self.root = shim::i(b);
        if let Some((sep, right)) = split {
            // The root split: a new root above the two halves.
            let s = self.node(shim::i(b))?;
            let first = node::key(&self.store, s, node::ITEMS);
            let up = node::level(&self.store, s) + Word::ONE;
            let nb = self.alloc_node()?;
            let s = self.store.zero(shim::w(nb))?;
            node::init(&mut self.store, s, up);
            node::insert(&mut self.store, s, node::ITEMS, &first, &[b, Word::ZERO]);
            let end = node::end(&self.store, s);
            node::insert(&mut self.store, s, end, &sep, &[right, Word::ZERO]);
            self.root = nb;
        }
        Ok(())
    }

    /// Put an item at position `pos` of fresh node `b`, splitting the node
    /// if it does not fit: the new right half's first key and block if it
    /// split.
    fn insert_at(&mut self, b: Word, pos: usize, k: &Key, v: &[Word]) -> Result<Option<(Key, Word)>> {
        let (hb, hpos, split) = self.room_at(b, pos, IT_KEY + k.len + v.len(), false)?;
        let s = self.node(shim::i(hb))?;
        node::insert(&mut self.store, s, hpos, k, v);
        Ok(split)
    }

    /// Make room for `need` more words at position `pos` of fresh node
    /// `b`, for a new item there or, with `grows`, for the item there to
    /// grow: splitting the node by words if they do not fit, so that the
    /// halves end up about even with them counted. The block and position
    /// the item is at now, and the new right half's first key and block
    /// if it split: that key stays its first, since a new item never goes
    /// in before it and a growing one keeps its key. Always inlined, for
    /// the file server's stack (see [`Fs::up`]).
    #[inline(always)]
    fn room_at(&mut self, b: Word, pos: usize, need: usize, grows: bool) -> Result<(Word, usize, Option<(Key, Word)>)> {
        let s = self.node(shim::i(b))?;
        if node::has_room(&self.store, s, need) {
            return Ok((b, pos, None));
        }
        let level = node::level(&self.store, s);
        let end = node::end(&self.store, s);
        let total = node::used(&self.store, s) + need;
        let mut cut = node::ITEMS;
        let mut kept = 0;
        while cut < end && (kept == 0 || cut - node::ITEMS < total / 2) {
            cut += node::size(&self.store, s, cut);
            kept += 1;
        }
        if cut >= end {
            return Err(E_IO); // one item takes a whole node: cannot happen
        }
        let rb = shim::w(self.alloc_node()?);
        let r = self.store.zero(rb)?;
        node::init(&mut self.store, r, level);
        let s = self.node(shim::i(b))?;
        let moved = end - cut;
        self.store.copy_words(s, cut, r, node::ITEMS, moved);
        let n = node::count(&self.store, s);
        self.store.set_word(r, N_COUNT, word(n - kept));
        self.store.set_word(r, N_USED, word(moved));
        for i in cut..end {
            self.store.set_word(s, i, Word::ZERO);
        }
        self.store.set_word(s, N_COUNT, word(kept));
        self.store.set_word(s, N_USED, word(cut - node::ITEMS));
        let r = self.node(shim::i(rb))?;
        let sep = node::key(&self.store, r, node::ITEMS);
        // The item is in whichever half its position is in: one growing
        // there starts before the cut, a new one goes in at the cut, the
        // left half's end (the loop above kept at least one item).
        if pos < cut || (pos == cut && !grows) {
            Ok((b, pos, Some((sep, rb))))
        } else {
            Ok((rb, pos - cut + node::ITEMS, Some((sep, rb))))
        }
    }

    /// Take away the item of key `k`: false if there was none.
    pub fn delete(&mut self, k: &Key) -> Result<bool> {
        self.forget_for(k);
        let mut path = Path { depth: 0, block: [Word::ZERO; DEPTH], pos: [0; DEPTH] };
        self.descend(k.words(), &mut path)?;
        let mut level = path.depth - 1;
        {
            let s = self.node(shim::i(path.block[level]))?;
            if !node::find(&self.store, s, k.words(), false).1 {
                return Ok(false);
            }
        }
        let mut b = shim::w(self.cow(shim::i(path.block[level]))?);
        let s = self.node(shim::i(b))?;
        let (pos, _) = node::find(&self.store, s, k.words(), false);
        node::remove(&mut self.store, s, pos);
        let mut empty = node::count(&self.store, s) == 0;
        while level > 0 {
            level -= 1;
            let child = b;
            b = shim::w(self.cow(shim::i(path.block[level]))?);
            let s = self.node(shim::i(b))?;
            let pos = path.pos[level];
            if empty {
                node::remove(&mut self.store, s, pos);
                self.release(shim::i(child));
                empty = node::count(&self.store, s) == 0;
            } else {
                let at = node::value_at(&self.store, s, pos);
                self.store.set_word(s, at + CH_BLOCK, child);
            }
        }
        self.root = shim::i(b);
        loop {
            let s = self.node(self.root)?;
            let level = node::level(&self.store, s);
            let n = node::count(&self.store, s);
            if level == Word::ZERO || n > 1 {
                break;
            }
            let old = self.root;
            if n == 1 {
                // A root with one child: the child is the root, if it is
                // the node its parent says.
                let c = shim::i(node::value(&self.store, s, node::ITEMS, CH_BLOCK));
                let sum = shim::i(node::value(&self.store, s, node::ITEMS, CH_SUM));
                self.child(c, sum)?;
                self.root = c;
            } else {
                // Every leaf went: an empty leaf is the root.
                let nb = self.alloc_node()?;
                let s = self.store.zero(shim::w(nb))?;
                node::init(&mut self.store, s, Word::ZERO);
                self.root = nb;
            }
            self.release(old);
        }
        Ok(true)
    }
}
