// crates/tryfs/src/tree.rs: the B-tree, finding, putting and deleting
// items by key.
//
// Every change copies the nodes it touches, from the leaf up to the root
// (Fs::cow), unless this call has copied them already. A leaf that would
// overflow splits in two by words, and the split goes up the path; a
// root that splits gets a new root above it. A node left empty is taken
// out of its parent, and a root with one child gives way to it. There
// are no sibling links, which copy-on-write would have to keep up: the
// next leaf is found from the parent's next key.

use layout::INODE_WORDS;
use layout::INLINE_MAX;
use layout::IT_KEY;
use layout::CH_BLOCK;
use layout::CH_SUM;
use layout::N_COUNT;
use layout::N_USED;
use layout::K_INLINE;
use layout::E_IO;
use layout::E_INVAL;
use fs::Fs;
use key::Key;
use key::cmp;
use node;
use node::ROOM;
use store::Store;

// Levels a tree may have: far more than growth or churn reaches (churn
// can make four, since delete never merges leaves).
pub const DEPTH: Word = 8;

// Words in the longest value an Item holds, an inode's. An inline value
// is longer, and is read and written in its leaf (Fs::size_value)
// instead. An extent's, EX_SUMS + EXT_MAX words, is exactly as long
// (extent.tst's test an_extent_fills_the_longest_value holds that, as
// tree.rs's assert does).
pub const VALUE_MAX: Word = INODE_WORDS;

// Words the longest item size_value makes may take: an eighth of a
// leaf's room, so that either half of a split has room for it.
pub const SIZED_MAX: Word = ROOM / 8;

// The way from the root down to a leaf: each node's block, and the
// position in it of the item leading down.
struct Path {
    depth: Word,
    block: [Word; DEPTH],
    pos: [Word; DEPTH],
}

fn path() -> Path {
    Path { depth: 0, block: [0; DEPTH], pos: [0; DEPTH] }
}

// An item found: its key and its value, cut to VALUE_MAX words. An
// inline value is longer, so an Item holding one holds only its first
// VALUE_MAX words: never put one back (Fs::put refuses an inline key),
// and read inline values in the leaf (Fs::find_value).
#[derive(Copy, Clone)]
pub struct Item {
    pub key: Key,
    pub len: Word,
    pub value: [Word; VALUE_MAX],
}

impl Item {
    pub const fn new() -> Item {
        Item { key: Key::empty(), len: 0, value: [0; VALUE_MAX] }
    }

    pub fn value(self) -> [Word] from self {
        self.value[0..self.len]
    }
}

impl[S: Store] Fs[S] {
    // node::find in leaf `b`, in slot `s`, starting where the last search
    // in it ended (`cursor`) if the tree has not changed since, and
    // remember where this one ends. A file read through looks up its
    // extents in turn, each after the last in the same leaf: from the
    // first item, each walk passed every earlier inode's items again.
    //
    // The generation is what makes a block's reuse safe: a committed leaf
    // that changes is copied and its block freed, and two commits on the
    // block may hold another leaf, its items elsewhere, while the cursor
    // still names it. Every change moves the generation on, so a position
    // is used only in the tree it was found in. Only a leaf checked
    // against its parent's sum is remembered, so that a leaf read again
    // from the disk within that tree is the same node, its items where
    // they were: not a fresh one, nor the root a delete gave way to before
    // the commit, checked by its own sum alone (Fs::child).
    fn find_in(inout self, b: Word, s: Word, k: [Word], strict: bool) -> (Word, bool) {
        let start = match self.cursor {
            Some((cb, pos, g)) => {
                if cb == b && g == self.generation { pos } else { node::ITEMS }
            }
            None => node::ITEMS,
        };
        let (pos, exact) = node::find_from(self.store, s, start, k, strict);
        let own_sum_only = self.fresh.has(b) || (b == self.root && self.root != self.live.root);
        if pos < node::end(self.store, s) && !own_sum_only {
            self.cursor = Some((b, pos, self.generation));
        }
        (pos, exact)
    }

    // Go down from the root to the leaf that holds `k`, or would.
    fn descend(inout self, k: [Word], inout path: Path) -> Result[(), Word] {
        let mut b = self.root;
        let mut sum = self.live.sum; // the root's, as the root table records it
        path.depth = 0;
        loop {
            if path.depth == DEPTH {
                return Err(E_IO);
            }
            let s = self.child(b, sum)?;
            path.block[path.depth] = b;
            if node::level(self.store, s) == 0 {
                path.depth += 1;
                return Ok(());
            }
            if node::count(self.store, s) == 0 {
                return Err(E_IO); // an inner node always has a child
            }
            let (pos, _) = node::child_for(self.store, s, k);
            path.pos[path.depth] = pos;
            path.depth += 1;
            b = node::value(self.store, s, pos, CH_BLOCK);
            sum = node::value(self.store, s, pos, CH_SUM);
        }
    }

    // The first item whose key is `k` or more (more than `k` when
    // `strict`), into `out`: false if there is none. A value longer than
    // VALUE_MAX words (an inline one) is cut to VALUE_MAX, with `len`
    // saying so, not its own length: its key is right, its words are not
    // all there (see Item).
    pub fn seek(inout self, k: Key, strict: bool, inout out: Item) -> Result[bool, Word] {
        // Where to look again when the leaf ends before an item: the next
        // leaf's first key.
        let mut cur = k;
        let mut strict = strict;
        loop {
            let kw = cur.words();
            let mut b = self.root;
            let mut sum = self.live.sum; // the root's, as the root table records it
            let mut upper: Option[(Word, Word)] = None; // the next leaf's separator
            let mut levels = 0;
            let mut s = 0;
            loop {
                levels += 1;
                if levels > DEPTH {
                    return Err(E_IO);
                }
                s = self.child(b, sum)?;
                if node::level(self.store, s) == 0 {
                    break;
                }
                if node::count(self.store, s) == 0 {
                    return Err(E_IO);
                }
                let (pos, next) = node::child_for(self.store, s, kw);
                if let Some(next) = next {
                    upper = Some((b, next));
                }
                b = node::value(self.store, s, pos, CH_BLOCK);
                sum = node::value(self.store, s, pos, CH_SUM);
            }
            let (pos, _) = self.find_in(b, s, kw, strict);
            if pos < node::end(self.store, s) {
                node::key_into(self.store, s, pos, inout out.key);
                out.len = node::vlen(self.store, s, pos).min(VALUE_MAX);
                for i in 0..out.len {
                    out.value[i] = node::value(self.store, s, pos, i);
                }
                return Ok(true);
            }
            match upper {
                Some((ub, next)) => {
                    let s = self.node(ub)?;
                    let mut a = Key::empty();
                    node::key_into(self.store, s, next, inout a);
                    cur = a;
                    strict = false;
                }
                None => return Ok(false),
            }
        }
    }

    // The item whose key is `k`, into `out`: false if there is none.
    pub fn get(inout self, k: Key, inout out: Item) -> Result[bool, Word] {
        let found = self.seek(k, false, inout out)?;
        Ok(found && cmp(out.key.words(), k.words()) == Trit::Zero)
    }

    // Put an item of key `k` and value `v`, in place of one of that key if
    // there is one. Never an inline value: those are sized in their leaf
    // (size_value), and one put back from an Item would lose every word
    // past VALUE_MAX. The Rust checks it in debug builds only; every build
    // checks it here, at one compare, and panic_put_inline.tst holds it.
    pub fn put(inout self, k: Key, v: [Word]) -> Result[(), Word] {
        if k.kind() == K_INLINE {
            panic("an inline value is never put: it would be cut to an Item's");
        }
        self.forget_for(k);
        let mut path = path();
        self.descend(k.words(), inout path)?;
        let b = self.cow(path.block[path.depth - 1])?;
        let s = self.node(b)?;
        let (pos, exact) = node::find(self.store, s, k.words(), false);
        let split: Option[(Key, Word)] = if exact && node::vlen(self.store, s, pos) == v.len() {
            // The same size: the new value over the old, as an inode's
            // record is at every write.
            let at = node::value_at(self.store, s, pos);
            for i in 0..v.len() {
                self.store.set_word(s, at + i, v[i]);
            }
            None
        } else {
            if exact {
                node::remove(inout self.store, s, pos);
            }
            self.insert_at(b, pos, k, v)?
        };
        self.up(path, b, split)
    }

    // Make the value of item `k` exactly `vlen` words, in its leaf: put
    // there as zeros if it is absent, its old words kept and new ones zero
    // if it grows, its tail cut if it shrinks. For a value too long for an
    // Item (an inline one): the leaf's block, fresh, and the value's first
    // word in it, where the caller reads and writes it. The caller loads
    // that block just before, since any other load may move it to another
    // slot. E_INVAL for an item of more than an eighth of a leaf.
    pub fn size_value(inout self, k: Key, vlen: Word) -> Result[(Word, Word), Word] {
        if IT_KEY + k.len + vlen > SIZED_MAX {
            return Err(E_INVAL);
        }
        self.forget_for(k);
        let mut path = path();
        self.descend(k.words(), inout path)?;
        let b = self.cow(path.block[path.depth - 1])?;
        let s = self.node(b)?;
        let (pos, exact) = node::find(self.store, s, k.words(), false);
        let old = if exact { node::vlen(self.store, s, pos) } else { 0 };
        let need = if exact { (vlen - old).max(0) } else { IT_KEY + k.len + vlen };
        let (hb, hpos, split) = self.room_at(b, pos, need, exact)?;
        let s = self.node(hb)?;
        if exact {
            node::resize(inout self.store, s, hpos, vlen);
        } else {
            node::insert_zeroed(inout self.store, s, hpos, k, vlen);
        }
        let at = node::value_at(self.store, s, hpos);
        self.up(path, b, split)?;
        Ok((hb, at))
    }

    // Where the value of item `k` is, without copying it: its leaf's
    // block, the value's first word in it and its length, or None if there
    // is no such item. For a value too long for an Item (an inline one).
    // The nodes on the way are checked as for any read; the caller loads
    // the leaf (Fs::node) right before using it, since any other load may
    // move it to another slot.
    pub fn find_value(inout self, k: Key) -> Result[Option[(Word, Word, Word)], Word] {
        let mut path = path();
        self.descend(k.words(), inout path)?;
        let b = path.block[path.depth - 1];
        let s = self.node(b)?;
        let (pos, exact) = self.find_in(b, s, k.words(), false);
        if !exact {
            return Ok(None);
        }
        Ok(Some((b, node::value_at(self.store, s, pos), node::vlen(self.store, s, pos))))
    }

    // Finish a change to fresh leaf `b` on `path`: copy each node above it
    // and point it at the fresh child, put in the separator of a split,
    // splitting in turn, and give a root that split a new root.
    fn up(inout self, path: Path, b: Word, split: Option[(Key, Word)]) -> Result[(), Word] {
        let mut b = b;
        let mut split = split;
        let mut level = path.depth - 1;
        while level > 0 {
            level -= 1;
            let child = b;
            b = self.cow(path.block[level])?;
            let s = self.node(b)?;
            let pos = path.pos[level];
            // The child is fresh: its sum is filled in at the commit.
            let at = node::value_at(self.store, s, pos);
            self.store.set_word(s, at + CH_BLOCK, child);
            split = match split {
                None => None,
                Some((sep, right)) => {
                    let next = pos + node::size(self.store, s, pos);
                    let v = [right, 0];
                    self.insert_at(b, next, sep, v[..])?
                }
            };
        }
        self.root = b;
        if let Some((sep, right)) = split {
            // The root split: a new root above the two halves.
            let s = self.node(b)?;
            let first = node::key(self.store, s, node::ITEMS);
            let above = node::level(self.store, s) + 1;
            let nb = self.alloc_node()?;
            let s = self.store.zeros(nb)?;
            node::init(inout self.store, s, above);
            let left = [b, 0];
            node::insert(inout self.store, s, node::ITEMS, first, left[..]);
            let end = node::end(self.store, s);
            let other = [right, 0];
            node::insert(inout self.store, s, end, sep, other[..]);
            self.root = nb;
        }
        Ok(())
    }

    // Put an item at position `pos` of fresh node `b`, splitting the node
    // if it does not fit: the new right half's first key and block if it
    // split.
    fn insert_at(inout self, b: Word, pos: Word, k: Key, v: [Word]) -> Result[Option[(Key, Word)], Word] {
        let (hb, hpos, split) = self.room_at(b, pos, IT_KEY + k.len + v.len(), false)?;
        let s = self.node(hb)?;
        node::insert(inout self.store, s, hpos, k, v);
        Ok(split)
    }

    // Make room for `need` more words at position `pos` of fresh node `b`,
    // for a new item there or, with `grows`, for the item there to grow:
    // splitting the node by words if they do not fit, so that the halves
    // end up about even with them counted. The block and position the
    // item is at now, and the new right half's first key and block if it
    // split: that key stays its first, since a new item never goes in
    // before it and a growing one keeps its key.
    fn room_at(inout self, b: Word, pos: Word, need: Word, grows: bool) -> Result[(Word, Word, Option[(Key, Word)]), Word] {
        let s = self.node(b)?;
        if node::has_room(self.store, s, need) {
            return Ok((b, pos, None));
        }
        let level = node::level(self.store, s);
        let end = node::end(self.store, s);
        let total = node::used(self.store, s) + need;
        let mut cut = node::ITEMS;
        let mut kept = 0;
        while cut < end && (kept == 0 || cut - node::ITEMS < total / 2) {
            cut += node::size(self.store, s, cut);
            kept += 1;
        }
        if cut >= end {
            return Err(E_IO); // one item takes a whole node: a mount refuses it (Fs::walk)
        }
        let rb = self.alloc_node()?;
        let r = self.store.zeros(rb)?;
        node::init(inout self.store, r, level);
        let s = self.node(b)?;
        let moved = end - cut;
        self.store.copy_words(s, cut, r, node::ITEMS, moved);
        let n = node::count(self.store, s);
        self.store.set_word(r, N_COUNT, n - kept);
        self.store.set_word(r, N_USED, moved);
        for i in cut..end {
            self.store.set_word(s, i, 0);
        }
        self.store.set_word(s, N_COUNT, kept);
        self.store.set_word(s, N_USED, cut - node::ITEMS);
        let r = self.node(rb)?;
        let sep = node::key(self.store, r, node::ITEMS);
        // The item is in whichever half its position is in: one growing
        // there starts before the cut, a new one goes in at the cut, the
        // left half's end (the loop above kept at least one item).
        if pos < cut || (pos == cut && !grows) {
            Ok((b, pos, Some((sep, rb))))
        } else {
            Ok((rb, pos - cut + node::ITEMS, Some((sep, rb))))
        }
    }

    // Take away the item of key `k`: false if there was none.
    pub fn delete(inout self, k: Key) -> Result[bool, Word] {
        self.forget_for(k);
        let mut path = path();
        self.descend(k.words(), inout path)?;
        let mut level = path.depth - 1;
        let s = self.node(path.block[level])?;
        if !node::find(self.store, s, k.words(), false).1 {
            return Ok(false);
        }
        let mut b = self.cow(path.block[level])?;
        let s = self.node(b)?;
        let (pos, _) = node::find(self.store, s, k.words(), false);
        node::remove(inout self.store, s, pos);
        let mut empty = node::count(self.store, s) == 0;
        while level > 0 {
            level -= 1;
            let child = b;
            b = self.cow(path.block[level])?;
            let s = self.node(b)?;
            let pos = path.pos[level];
            if empty {
                node::remove(inout self.store, s, pos);
                self.release(child);
                empty = node::count(self.store, s) == 0;
            } else {
                let at = node::value_at(self.store, s, pos);
                self.store.set_word(s, at + CH_BLOCK, child);
            }
        }
        self.root = b;
        loop {
            let s = self.node(self.root)?;
            let level = node::level(self.store, s);
            let n = node::count(self.store, s);
            if level == 0 || n > 1 {
                break;
            }
            let old = self.root;
            if n == 1 {
                // A root with one child: the child is the root, if it is
                // the node its parent says.
                let c = node::value(self.store, s, node::ITEMS, CH_BLOCK);
                let sum = node::value(self.store, s, node::ITEMS, CH_SUM);
                self.child(c, sum)?;
                self.root = c;
            } else {
                // Every leaf went: an empty leaf is the root.
                let nb = self.alloc_node()?;
                let s = self.store.zeros(nb)?;
                node::init(inout self.store, s, 0);
                self.root = nb;
            }
            self.release(old);
        }
        Ok(true)
    }
}

// Tests.

// tree.rs's compile-time assert, which Tryst has no form for: an inline
// item of INLINE_MAX trytes, three to a word, under its two-word key, is
// one size_value makes.
#[test]
fn an_inline_item_of_inline_max_is_one_size_value_makes() {
    assert(IT_KEY + 2 + (INLINE_MAX + 2) / 3 <= SIZED_MAX);
}
