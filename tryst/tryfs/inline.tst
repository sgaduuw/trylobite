// crates/tryfs/src/inline.rs: a file's trytes wherever they are, inline
// in its leaf, for a small regular file, or in data blocks (data.tst).
// Fs::read_at and Fs::write_at_begin hide which, so that the file server
// and the host tool read and write a file one way.
//
// A file is inline or has extents, never both. A regular file with no
// extents whose end stays at or under INLINE_MAX keeps its trytes in one
// item, [ino, K_INLINE], of ceil(size / 3) words, word k holding trytes
// 3k, 3k + 1 and 3k + 2 as a data block's word k holds the block's:
// tryte t of the file is tryte 3 * value_at + t of its leaf's slot, as
// tryte t of a block is tryte t of the block's slot. The leaf's own sum
// covers it, so it is checked whenever the leaf is. It is read and
// written in the leaf (Fs::find_value, Fs::size_value), never through an
// Item: INLINE_MAX / 3 words would not fit the file server's stack.
//
// Any other write to an inline file first moves it to block 0, in the
// same call, so that a power cut finds it in one place or the other.
// Nothing moves a file back: one truncated to 0 has neither, and its
// next small write goes inline.
//
// The Rust's write_at takes a closure, as write_block does; here it is
// two calls, as there (data.tst): write_at_begin gives where the trytes
// go, the caller writes them, and write_at_end finishes.

use layout::FS_MAX_BLOCKS;
use layout::PAGE;
use layout::INLINE_MAX;
use layout::K_EXTENT;
use layout::K_INLINE;
use layout::K_INODE;
use layout::T_FILE;
use layout::E_IO;
use layout::E_FBIG;
use data::Write;
use fs::CACHED;
use fs::Fs;
use fs::Placed;
use key::Key;
use node;
use store::Store;
use tree::Item;

// Where a file's trytes from a position on are.
#[derive(Copy, Clone, Eq)]
pub enum Span {
    // Zeros: a hole, or past an inline file's last word.
    Zeros,
    // In the slot, from that tryte of it.
    At(Word, Word),
}

// Where a write puts a file's trytes.
enum Goes {
    // Inline, the value made that many words.
    Inline(Word),
    // In a block, the file inline until now.
    Moved,
    // In a block, as the file's are already, or it has none.
    Blocks,
}

// A write begun (Fs::write_at_begin): the slot and its tryte the trytes
// go from, and the block write to finish, for one not inline.
#[derive(Copy, Clone)]
pub struct WriteAt {
    pub slot: Word,
    pub at: Word,
    block: Option[Write],
}

// One past a file's last position: FS_MAX_BLOCKS * PAGE (3^18).
const FILE_END: Word = FS_MAX_BLOCKS * PAGE;

// The file block position `pos` is in, and the tryte in it. E_FBIG
// outside a file's positions.
fn in_block(pos: Word) -> Result[(Word, Word), Word] {
    if pos < 0 || pos >= FILE_END {
        return Err(E_FBIG);
    }
    Ok((pos / PAGE, pos % PAGE))
}

impl[S: Store] Fs[S] {
    // Where the trytes of file `ino` from `pos` on are. The caller copies
    // them at once, before anything else loads a block, and no further
    // than the end of `pos`'s block (PAGE - pos % PAGE) or the file's
    // size, whichever comes first: an inline file's span ends at its
    // size. E_IO for a node or block that is not what was written, with
    // `bad_block` naming it, and for an inline file whose size is past
    // its value's trytes, naming none (its leaf's sum is sound); E_FBIG
    // past the largest file.
    pub fn read_at(inout self, ino: Word, pos: Word) -> Result[Span, Word] {
        let (fb, off) = in_block(pos)?;
        // The inode's size tells which lookup to make, at no cost: the
        // caller has just read the inode, so it is cached.
        let k = self.with_inode(ino)?;
        let size = match self.icache[k] {
            Some(node) => node.size,
            None => return Err(E_IO),
        };
        if size <= INLINE_MAX {
            if let Some((s, at, n)) = self.inline_slot(ino)? {
                // The caller copies up to the size from the value's first
                // word, so a size past the value's trytes would hand out
                // the next item's words as the file's. Only a bug makes
                // one (check reports it): refused, not read.
                let trytes = 3 * n;
                if size > trytes {
                    return Err(E_IO);
                }
                if pos >= trytes {
                    return Ok(Span::Zeros);
                }
                return Ok(Span::At(s, 3 * at + pos));
            }
        }
        match self.read_block(ino, fb)? {
            Some(s) => Ok(Span::At(s, off)),
            None => Ok(Span::Zeros),
        }
    }

    // File `ino`'s inline value: its leaf's slot, checked, the value's
    // first word in it and its words; None if it has none. Where the last
    // read found it (`vcache`), at the cost of loading the leaf, if the
    // tree has not changed since (`generation`) and the leaf's slot is
    // still checked; else one lookup.
    fn inline_slot(inout self, ino: Word) -> Result[Option[(Word, Word, Word)], Word] {
        let g = self.generation;
        for k in 0..CACHED {
            if let Some(c) = self.vcache[k] {
                if c.ino == ino && c.generation == g {
                    let s = self.store.load(c.leaf)?;
                    if self.store.checked(s) {
                        return Ok(Some((s, c.at, c.n)));
                    }
                    break;
                }
            }
        }
        let (b, at, n) = match self.find_value(Key::inline(ino))? {
            Some(x) => x,
            None => return Ok(None),
        };
        let s = self.node(b)?;
        // In place of this inode's entry if it has one, else the oldest.
        let mut k = -1;
        for i in 0..CACHED {
            if k < 0 {
                if let Some(c) = self.vcache[i] {
                    if c.ino == ino {
                        k = i;
                    }
                }
            }
        }
        if k < 0 {
            self.vnext = (self.vnext + 1) % CACHED;
            k = self.vnext;
        }
        self.vcache[k] = Some(Placed { ino: ino, leaf: b, at: at, n: n, generation: g });
        Ok(Some((s, at, n)))
    }

    // Begin writing `count` trytes of file `ino` at `pos`: the slot and
    // the tryte in it they start at, inline for a regular file with no
    // extents that stays within INLINE_MAX, else in `pos`'s block, an
    // inline file moved to block 0 first, all in this call. `pos + count`
    // must not pass the end of `pos`'s block (the caller clips). The
    // caller writes the trytes, then calls write_at_end. The size and
    // times are the caller's to set. E_FBIG past the largest file, E_NOSPC
    // and E_IO as write_begin says them; after a failure the call must be
    // aborted.
    pub fn write_at_begin(inout self, ino: Word, pos: Word, count: Word) -> Result[WriteAt, Word] {
        let (fb, off) = in_block(pos)?;
        match self.goes(ino, pos + count)? {
            Goes::Inline(words) => {
                let (b, at) = self.size_value(Key::inline(ino), words)?;
                let s = self.node(b)?;
                return Ok(WriteAt { slot: s, at: 3 * at + off, block: None });
            }
            Goes::Moved => self.to_blocks(ino)?,
            Goes::Blocks => {}
        }
        let w = self.write_begin(ino, fb, off == 0 && count == PAGE)?;
        Ok(WriteAt { slot: w.slot, at: off, block: Some(w) })
    }

    // Finish write `w`, its trytes written.
    pub fn write_at_end(inout self, sink w: WriteAt) -> Result[(), Word] {
        if let Some(b) = w.block {
            self.write_end(b)?;
        }
        Ok(())
    }

    // Where a write to file `ino` ending at `end` puts its trytes. A file
    // whose size is past INLINE_MAX cannot be inline (a size only lags
    // its data during a call, never leads it), so it goes to its blocks
    // with no lookup. For any other, one lookup tells both whether it has
    // extents and whether it is inline: K_INLINE sorts after K_EXTENT, so
    // the first item from its first extent's key on is an extent, its
    // inline value, or neither.
    fn goes(inout self, ino: Word, end: Word) -> Result[Goes, Word] {
        let k = self.with_inode(ino)?;
        let (size, typ) = match self.icache[k] {
            Some(node) => (node.size, node.typ),
            None => return Err(E_IO),
        };
        if size > INLINE_MAX {
            return Ok(Goes::Blocks);
        }
        let mut it = Item::new();
        let kind = if self.seek(Key::extent(ino, 0), false, inout it)? && it.key.ino() == ino {
            it.key.kind()
        } else {
            K_INODE // neither
        };
        let last = size.max(end);
        Ok(if kind == K_EXTENT {
            Goes::Blocks
        } else if typ == T_FILE && last <= INLINE_MAX {
            Goes::Inline((last + 2) / 3)
        } else if kind == K_INLINE {
            Goes::Moved
        } else {
            Goes::Blocks
        })
    }

    // Move inline file `ino` to block 0, a fresh block with its sum, and
    // delete its inline item. The words go from the leaf's slot to the
    // block's, both loaded: the leaf is loaded again, since write_begin's
    // own loads may have taken its slot. A leaf read again from the disk
    // is checked in that same slot before the copy, as write_begin checks
    // old data: copying a wrong read would give its trytes a good sum.
    fn to_blocks(inout self, ino: Word) -> Result[(), Word] {
        let k = Key::inline(ino);
        let (leaf, at, n) = self.find_value(k)?.ok_or(E_IO)?;
        let w = self.write_begin(ino, 0, true)?;
        let l = self.store.load(leaf)?;
        if !self.store.checked(l) {
            if node::verify(self.store, l).is_err() {
                self.bad_block = leaf;
                return Err(E_IO);
            }
            self.store.set_checked(l);
            self.store.set_node(l);
        }
        self.store.copy_words(l, at, w.slot, 0, n);
        self.write_end(w)?;
        self.delete(k)?;
        Ok(())
    }
}
