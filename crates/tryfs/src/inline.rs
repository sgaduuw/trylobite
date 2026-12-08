//! A file's trytes wherever they are: inline in its leaf, for a small
//! regular file, or in data blocks (data.rs). [`Fs::read_at`] and
//! [`Fs::write_at`] hide which, so that the file server and the host
//! tool read and write a file one way.
//!
//! A file is inline or has extents, never both. A regular file with no
//! extents whose end stays at or under INLINE_MAX keeps its trytes in
//! one item, [ino, K_INLINE], of ceil(size / 3) words, word k holding
//! trytes 3k, 3k + 1 and 3k + 2 as a data block's word k holds the
//! block's: tryte t of the file is tryte 3 * value_at + t of its leaf's
//! slot, as tryte t of a block is tryte t of the block's slot. The
//! leaf's own sum covers it, so it is checked whenever the leaf is. It is
//! read and written in the leaf ([`Fs::find_value`], [`Fs::size_value`]),
//! never through an Item: INLINE_MAX / 3 words would not fit the file
//! server's stack.
//!
//! Any other write to an inline file first moves it to block 0, in the
//! same call, so that a power cut finds it in one place or the other.
//! Nothing moves a file back: one truncated to 0 has neither, and its
//! next small write goes inline.

use crate::fs::{Fs, CACHED};
use crate::key::Key;
use crate::layout::*;
use crate::consts::{E_FBIG, E_IO};
use crate::node;
use crate::shim;
use crate::store::{Slot, Store};
use crate::tree::Item;
use crate::Result;

/// Where a file's trytes from a position on are.
pub enum Span {
    /// Zeros: a hole, or past an inline file's last word.
    Zeros,
    /// In the slot, from that tryte of it.
    At(Slot, usize),
}

/// Where a write puts a file's trytes.
enum Goes {
    /// Inline, the value made that many words.
    Inline(usize),
    /// In a block, the file inline until now.
    Moved,
    /// In a block, as the file's are already, or it has none.
    Blocks,
}

/// The file block position `pos` is in, and the tryte in it. A file's
/// positions are under FS_MAX_BLOCKS * PAGE (3^18), so below 2^31, where
/// u32 division serves, which detrytus does itself: an i64's is a long
/// loop, on every read and write of the file server. E_FBIG outside.
fn in_block(pos: i64) -> Result<(i64, usize)> {
    if !(0..FS_MAX_BLOCKS * PAGE).contains(&pos) {
        return Err(E_FBIG);
    }
    let p = pos as u32;
    Ok(((p / PAGE as u32) as i64, (p % PAGE as u32) as usize))
}

impl<S: Store> Fs<S> {
    /// Where the trytes of file `ino` from `pos` on are. The caller copies
    /// them at once, before anything else loads a block, and no further
    /// than the end of `pos`'s block (PAGE - pos % PAGE) or the file's
    /// size, whichever comes first: an inline file's span ends at its
    /// size. E_IO for a node or block that is not what was written, with
    /// `bad_block` naming it, and for an inline file whose size is past
    /// its value's trytes, naming none (its leaf's sum is sound); E_FBIG
    /// past the largest file.
    pub fn read_at(&mut self, ino: i64, pos: i64) -> Result<Span> {
        let (fb, off) = in_block(pos)?;
        // The inode's size tells which lookup to make, at no cost: the
        // caller has just read the inode, so it is cached. A file past
        // INLINE_MAX cannot be inline, and read_block costs no lookup for
        // a block whose extent is cached. A file within it is nearly
        // always inline, so its value is asked for first; an inline file
        // has no blocks, so finding the value settles it, and only a small
        // file in blocks takes a second lookup.
        let size = self.with_inode(ino, |node| node.size)?;
        if size <= INLINE_MAX {
            if let Some((s, at, n)) = self.inline_slot(ino)? {
                // The caller copies up to the size from the value's first
                // word, so a size past the value's trytes would hand out
                // the next item's words as the file's. Only a bug makes
                // one (check reports it): refused, not read.
                if size > 3 * n as i64 {
                    return Err(E_IO);
                }
                if pos >= 3 * n as i64 {
                    return Ok(Span::Zeros);
                }
                return Ok(Span::At(s, 3 * at + pos as usize));
            }
        }
        match self.read_block(ino, fb)? {
            Some(s) => Ok(Span::At(s, off)),
            None => Ok(Span::Zeros),
        }
    }

    /// File `ino`'s inline value: its leaf's slot, checked, the value's
    /// first word in it and its words; None if it has none. Where the
    /// last read found it (`vcache`), at the cost of loading the leaf,
    /// if the tree has not changed since (`generation`) and the leaf's
    /// slot is still checked; else one lookup. A slot read again from the
    /// disk takes the lookup rather than a check of its own sum alone,
    /// as read_block takes it for a block: the walk also asks the parent
    /// whether this is the node written there, which a sound node in
    /// the wrong place would pass on its own sum.
    fn inline_slot(&mut self, ino: i64) -> Result<Option<(Slot, usize, usize)>> {
        let g = self.generation;
        if let Some(&(_, b, at, n, _)) = self.vcache.iter().flatten().find(|c| c.0 == ino && c.4 == g) {
            let s = self.store.load(shim::w(b))?;
            if self.store.checked(s) {
                return Ok(Some((s, at, n)));
            }
        }
        let Some((b, at, n)) = self.find_value(&Key::inline(shim::w(ino)))? else {
            return Ok(None);
        };
        let b = shim::i(b);
        let s = self.node(b)?;
        // In place of this inode's entry if it has one, else the oldest.
        let k = match self.vcache.iter().position(|c| c.is_some_and(|c| c.0 == ino)) {
            Some(k) => k,
            None => {
                self.vnext = (self.vnext + 1) % CACHED;
                self.vnext
            }
        };
        self.vcache[k] = Some((ino, b, at, n, g));
        Ok(Some((s, at, n)))
    }

    /// Write `count` trytes of file `ino` at `pos` through `fill`, which
    /// is given the slot and the tryte in it they start at: inline for a
    /// regular file with no extents that stays within INLINE_MAX, else in
    /// `pos`'s block, an inline file moved to block 0 first, all in this
    /// call. `pos + count` must not pass the end of `pos`'s block (the
    /// caller clips). The size and times are the caller's to set. E_FBIG
    /// past the largest file, E_NOSPC and E_IO as [`Fs::write_block`]
    /// says them, and whatever `fill` says; after a failure the call
    /// must be aborted.
    pub fn write_at(
        &mut self,
        ino: i64,
        pos: i64,
        count: i64,
        fill: impl FnOnce(&mut S, Slot, usize) -> Result<()>,
    ) -> Result<()> {
        let (fb, off) = in_block(pos)?;
        match self.goes(ino, pos + count)? {
            Goes::Inline(words) => {
                let (b, at) = self.size_value(&Key::inline(shim::w(ino)), words)?;
                let s = self.node(shim::i(b))?;
                return fill(&mut self.store, s, 3 * at + off);
            }
            Goes::Moved => self.to_blocks(ino)?,
            Goes::Blocks => {}
        }
        self.write_block(ino, fb, off == 0 && count == PAGE, |st, s| fill(st, s, off))?;
        Ok(())
    }

    /// Where a write to file `ino` ending at `end` puts its trytes. A
    /// file whose size is past INLINE_MAX cannot be inline (a size only
    /// lags its data during a call, never leads it), so it goes to its
    /// blocks with no lookup, as every write to a large file does. For
    /// any other, one lookup tells both whether it has extents and
    /// whether it is inline: K_INLINE sorts after K_EXTENT, so the first
    /// item from its first extent's key on is an extent, its inline
    /// value, or neither. Not inlined, so that its Item and inode are in
    /// no caller's frame on the file server's stack while write_block
    /// runs.
    #[inline(never)]
    fn goes(&mut self, ino: i64, end: i64) -> Result<Goes> {
        let (size, typ) = self.with_inode(ino, |node| (node.size, node.typ))?;
        if size > INLINE_MAX {
            return Ok(Goes::Blocks);
        }
        let mut it = Item::new();
        let kind = if self.seek(&Key::extent(shim::w(ino), trynum::Word::ZERO), false, &mut it)? && shim::i(it.key.ino()) == ino {
            shim::i(it.key.kind())
        } else {
            K_INODE // neither
        };
        let last = size.max(end);
        Ok(if kind == K_EXTENT {
            Goes::Blocks
        } else if typ == T_FILE && last <= INLINE_MAX {
            Goes::Inline((last as usize).div_ceil(3))
        } else if kind == K_INLINE {
            Goes::Moved
        } else {
            Goes::Blocks
        })
    }

    /// Move inline file `ino` to block 0, a fresh block with its sum, and
    /// delete its inline item. The words go from the leaf's slot to the
    /// block's, both loaded: `fill` loads the leaf again, since
    /// write_block's own loads may have taken its slot, and one load
    /// leaves the block's (a store keeps a slot through three). A leaf
    /// read again from the disk is checked in that same slot before the
    /// copy, as write_block checks old data: copying a wrong read would
    /// give its trytes a good sum, and the walks later in the call read
    /// the leaf again, which may come back right.
    fn to_blocks(&mut self, ino: i64) -> Result<()> {
        let k = Key::inline(shim::w(ino));
        let (leaf, at, n) = self.find_value(&k)?.ok_or(E_IO)?;
        let mut bad = false;
        let wrote = self.write_block(ino, 0, true, |st, s| {
            let l = st.load(leaf)?;
            if !st.checked(l) {
                if node::verify(&*st, l).is_err() {
                    bad = true;
                    return Err(E_IO);
                }
                st.set_checked(l);
                st.set_node(l);
            }
            st.copy_words(l, at, s, 0, n);
            Ok(())
        });
        if bad {
            self.bad_block = shim::i(leaf);
        }
        wrote?;
        self.delete(&k)?;
        Ok(())
    }
}
