//! A file's data: where its blocks are, writing them, and giving them
//! back.
//!
//! A file's data is its extents, [ino, K_EXTENT, end] = [first block,
//! length, birth, sums...] (see [`crate::extent`]): file blocks end -
//! length to end - 1, in disk blocks first to first + length - 1. A file
//! block no extent covers is a hole, and reads as zeros.
//!
//! A committed block is never written over: a write copies it to a
//! fresh block first ([`Fs::write_block`]), as the tree copies a node,
//! so a power cut leaves the old data under the old tree. Each block's
//! sum goes into its extent as it is written, and is checked when the
//! block is read into a window ([`Fs::read_block`]).

use crate::extent::Extent;
use crate::fs::{CachedExtent, Fs};
use crate::key::Key;
use crate::layout::*;
use crate::consts::{E_FBIG, E_IO};
use crate::shim;
use crate::store::{Slot, Store};
use crate::tree::{Item, VALUE_MAX};
use crate::Result;

impl<S: Store> Fs<S> {
    /// The extent bmap found lately (`ecache`) that covers file block
    /// `fb` of inode `ino`, if one does.
    fn cached(&self, ino: i64, fb: i64) -> Option<&CachedExtent> {
        self.ecache.iter().flatten().find(|c| c.ino == ino && c.first <= fb && fb < c.first + shim::i(c.e.len))
    }

    /// The disk block holding file block `fb` of inode `ino`, or NO_BLOCK
    /// for a hole.
    pub fn bmap(&mut self, ino: i64, fb: i64) -> Result<i64> {
        Ok(self.bmap_sum(ino, fb)?.0)
    }

    /// The disk block holding file block `fb` of inode `ino` and the sum
    /// its extent records for it, or (NO_BLOCK, 0) for a hole: from the
    /// extent cache when an extent there covers it, with no lookup.
    pub fn bmap_sum(&mut self, ino: i64, fb: i64) -> Result<(i64, i64)> {
        if let Some(c) = self.cached(ino, fb) {
            let i = (fb - c.first) as usize;
            return Ok((shim::i(c.e.start) + i as i64, shim::i(c.e.sums[i])));
        }
        let (mut b, mut sum) = ([NO_BLOCK], [0]);
        self.bmap_sums(ino, fb, &mut b, &mut sum)?;
        Ok((b[0], sum[0]))
    }

    /// The disk blocks holding file blocks `fb` on of inode `ino`, as many
    /// as `blocks` has room for (and `sums`, which must be as long), and
    /// the sum each one's extent records: NO_BLOCK and 0 for a hole. One
    /// tree lookup an extent, not a block, for a program load, which wants
    /// a window's worth at once, and none for an extent cached. Not
    /// inlined, so that its Item and extent are not in the frame of its
    /// callers, on the file server's stack.
    #[inline(never)]
    pub fn bmap_sums(&mut self, ino: i64, fb: i64, blocks: &mut [i64], sums: &mut [i64]) -> Result<()> {
        let mut it = Item::new();
        let mut k = 0;
        while k < blocks.len() {
            let at = fb + k as i64;
            let left = (blocks.len() - k) as i64;
            // Holes from at: up to the next extent, or all that are left
            // when there is none.
            let mut run = left;
            let mut found = self.cached(ino, at).map(|c| (c.first, c.e));
            if found.is_none()
                && self.seek(&Key::extent(shim::w(ino), shim::w(at)), true, &mut it)?
                && shim::i(it.key.ino()) == ino
                && shim::i(it.key.kind()) == K_EXTENT
            {
                let e = Extent::from_value(it.value()).ok_or(E_IO)?;
                let first = shim::i(e.first(it.key.w[2]));
                if first <= at {
                    self.cache_extent(ino, first, &e);
                    found = Some((first, e));
                } else {
                    run = (first - at).min(left);
                }
            }
            match found {
                Some((first, e)) => {
                    // at is in it (seek found it as the first extent
                    // ending after at): from block at - first of it to its
                    // end, or as many as are left.
                    let n = (first + shim::i(e.len) - at).min(left) as usize;
                    let i = (at - first) as usize;
                    for j in 0..n {
                        blocks[k + j] = shim::i(e.start) + (i + j) as i64;
                        sums[k + j] = shim::i(e.sums[i + j]);
                    }
                    k += n;
                }
                None => {
                    blocks[k..k + run as usize].fill(NO_BLOCK);
                    sums[k..k + run as usize].fill(0);
                    k += run as usize;
                }
            }
        }
        Ok(())
    }

    /// The sum of the data block in slot `s`: FS_SUM over every one of its
    /// words, none skipped, since a data block keeps its sum in its extent
    /// and not in itself. A block of zeros sums to 0.
    pub fn data_sum(&self, s: Slot) -> i64 {
        shim::i(self.store.sum_words(s, BLOCK_WORDS as usize, BLOCK_WORDS as usize))
    }

    /// Check the data block `b`, in slot `s`, against `sum`, its extent's:
    /// once a load, as a node is, so nothing if the slot is checked
    /// already (it was written by this call, or read and found good).
    /// E_IO on a mismatch, with `bad_block` naming `b`; the slot stays
    /// unchecked, so that a second read finds it again. Not inlined: a
    /// sum is a loop of its own, and not to be copied into each caller.
    #[inline(never)]
    pub fn check_data(&mut self, s: Slot, b: i64, sum: i64) -> Result<()> {
        if self.store.checked(s) {
            return Ok(());
        }
        if self.data_sum(s) != sum {
            self.bad_block = b;
            return Err(E_IO);
        }
        self.store.set_checked(s);
        Ok(())
    }

    /// The slot holding file block `fb` of inode `ino`, its data checked
    /// against the sum its extent records, or None for a hole (which
    /// reads as zeros). E_IO if the block is not what was written.
    /// A block costs no tree lookup while its extent is cached (`ecache`,
    /// the last few bmap found, with their sums), checked or not: a file
    /// read through looks up each extent once, not each block. The
    /// lookup, when there is one, comes before the block is loaded, since
    /// it reads nodes, which may take the block's slot.
    pub fn read_block(&mut self, ino: i64, fb: i64) -> Result<Option<Slot>> {
        let (b, sum) = self.bmap_sum(ino, fb)?;
        if b == NO_BLOCK {
            return Ok(None);
        }
        let s = self.store.load(shim::w(b))?;
        self.check_data(s, b, sum)?;
        Ok(Some(s))
    }

    /// Write file block `fb` of inode `ino`: make it a block of this call,
    /// holding what it held (zeros for a hole, nothing read when `whole`),
    /// let `fill` write into its slot, and record its sum in its extent.
    /// `whole` says `fill` writes every tryte, so the old data need not be
    /// read. A block this call already wrote is written again in place. A
    /// committed one is checked against its sum, then copied to a fresh
    /// block, and its extent split around `fb`: the pieces before and
    /// after keep its birth and their sums, and the old block is freed at
    /// the commit, so the trees the superblocks name keep their data.
    ///
    /// The block is filled and summed before the tree changes, so that
    /// the one update of its extent carries the sum: a second walk to put
    /// it in afterwards cost a seek and a put a write. A `fill` that fails
    /// has changed no item; the call must be aborted all the same, as the
    /// new block is taken and its slot written.
    ///
    /// The disk block. E_FBIG outside 0..FS_MAX_BLOCKS, E_NOSPC, E_IO for
    /// old data that fails its sum, and whatever `fill` says; after a
    /// failure the call must be aborted.
    pub fn write_block(
        &mut self,
        ino: i64,
        fb: i64,
        whole: bool,
        fill: impl FnOnce(&mut S, Slot) -> Result<()>,
    ) -> Result<i64> {
        // One body for every fill, called through a reference: a body
        // for each would be a copy of all of it, and the file server
        // writes through two (a write's copy from the caller, and an
        // inline file's move to its block, Fs::write_at), on an image
        // that has pages to the tryte.
        let mut fill = Some(fill);
        self.write_block_dyn(ino, fb, whole, &mut |st, s| match fill.take() {
            Some(f) => f(st, s),
            None => Err(E_IO), // called once, by fill_block
        })
    }

    /// [`Fs::write_block`]'s body. Not inlined, so that its Item is in no
    /// caller's frame on the file server's stack.
    #[inline(never)]
    fn write_block_dyn(
        &mut self,
        ino: i64,
        fb: i64,
        whole: bool,
        fill: &mut dyn FnMut(&mut S, Slot) -> Result<()>,
    ) -> Result<i64> {
        if !(0..FS_MAX_BLOCKS).contains(&fb) {
            return Err(E_FBIG);
        }
        let mut it = Item::new();
        // The extent holding fb, if one does: its end and itself.
        let mut held = None;
        if self.seek(&Key::extent(shim::w(ino), shim::w(fb)), true, &mut it)? && shim::i(it.key.ino()) == ino && shim::i(it.key.kind()) == K_EXTENT {
            let e = Extent::from_value(it.value()).ok_or(E_IO)?;
            if shim::i(e.first(it.key.w[2])) <= fb {
                held = Some((shim::i(it.key.w[2]), e));
            }
        }
        let (first, old) = match &held {
            Some((end, e)) => (shim::i(e.first(shim::w(*end))), shim::i(e.start) + fb - shim::i(e.first(shim::w(*end)))),
            None => (fb, NO_BLOCK),
        };
        if old != NO_BLOCK && self.is_fresh(old) {
            // Written by this call: again in place, and the new sum into
            // the value `it` still holds as the seek found it. First
            // checked against the sum this call recorded for it, as any
            // block read is: a store may have written it early to make
            // room and read it back since (the file server's windows do),
            // and summing what came back would bless trytes the disk
            // changed. A call that moves an inline file writes block 0
            // and may then write it again (Fs::write_at). Nothing to do
            // for a slot still checked from its first write.
            let i = EX_SUMS as usize + (fb - first) as usize;
            let sum = self.fill_block(old, Some(shim::i(it.value[i])), fill)?;
            it.value[i] = shim::w(sum);
            let k = it.key;
            self.put(&k, &it.value[..it.len])?;
            return Ok(old);
        }
        // Where fb's new block goes: after the extent ending at fb, which
        // it then grows, when that block is free and the extent has room;
        // else near it, or near the old block. Only another extent can end
        // at fb, and only when fb begins the one holding it.
        let mut near = if old == NO_BLOCK { 0 } else { old + 1 };
        let before = Key::extent(shim::w(ino), shim::w(fb));
        let mut prev = None;
        if fb > 0 && first == fb && self.get(&before, &mut it)? {
            let e = Extent::from_value(it.value()).ok_or(E_IO)?;
            near = shim::i(e.start + e.len);
            prev = Some(e);
        }
        // Copying bad data would give it a good sum: the old block must be
        // what was written. Checked once a load (check_data), and copied
        // from this same slot, before any other load can take it and a
        // second read bring back other data.
        let mut src = None;
        if let (Some((_, e)), false) = (&held, whole) {
            let s = self.store.load(shim::w(old))?;
            self.check_data(s, old, shim::i(e.sums[(fb - first) as usize]))?;
            src = Some(s);
        }
        let grow = prev.is_some_and(|e| shim::i(e.len) < EXT_MAX) && self.alloc_at(near);
        let b = if grow { near } else { self.alloc(near)? };
        match src {
            Some(s) => self.store.copy_to(s, shim::w(b))?,
            None => self.store.zero(shim::w(b))?,
        };
        let sum = self.fill_block(b, None, fill)?;
        if let Some((end, mut e)) = held {
            let i = fb - first;
            if i > 0 {
                // The piece before, ending at fb.
                e.value(&mut it.value);
                let n = Extent::shorten(&mut it.value, shim::w(i));
                self.put(&before, &it.value[..n])?;
            }
            if fb + 1 < end {
                // The piece after, under the extent's own key.
                let rest = (end - fb - 1) as usize;
                e.sums.copy_within(i as usize + 1..shim::i(e.len) as usize, 0);
                e.sums[rest..].fill(trynum::Word::ZERO);
                e.start = shim::w(old + 1);
                e.len = shim::w(rest as i64);
                self.put_extent(ino, end, &e, &mut it.value)?;
            }
            // Else the extent ended at fb + 1, so its key is the one the
            // new or grown extent is put under below, which replaces it:
            // deleting it first would be a second walk for nothing.
            self.release(old);
        }
        match prev {
            Some(mut e) if grow => {
                // It keeps its birth: older is safe, younger would free a
                // block a snapshot still has.
                self.delete(&before)?;
                e.sums[shim::i(e.len) as usize] = shim::w(sum);
                e.len = e.len + trynum::Word::ONE;
                self.put_extent(ino, fb + 1, &e, &mut it.value)?;
            }
            _ => {
                let mut e = Extent {
                    start: shim::w(b),
                    len: trynum::Word::ONE,
                    birth: shim::w(self.this_commit()),
                    sums: [trynum::Word::ZERO; EXT_MAX as usize],
                };
                e.sums[0] = shim::w(sum);
                self.put_extent(ino, fb + 1, &e, &mut it.value)?;
            }
        }
        Ok(b)
    }

    /// Let `fill` write into data block `b`, a block of this call: its
    /// sum. The slot is checked, as written here. With `was`, the sum
    /// this call recorded for it, it is first checked against that, in
    /// the slot `fill` then writes, so that no other read comes between.
    fn fill_block(
        &mut self,
        b: i64,
        was: Option<i64>,
        fill: &mut dyn FnMut(&mut S, Slot) -> Result<()>,
    ) -> Result<i64> {
        let s = self.store.load(shim::w(b))?;
        if let Some(sum) = was {
            self.check_data(s, b, sum)?;
        }
        fill(&mut self.store, s)?;
        let sum = self.data_sum(s);
        self.store.set_checked(s);
        Ok(sum)
    }

    /// Put extent `e` of inode `ino`, ending before file block `end`,
    /// through the caller's value buffer `buf`: a buffer of its own would
    /// be a second one on the file server's stack, which was tight under
    /// its old limit of 9,597 trytes; the one buffer is kept.
    fn put_extent(&mut self, ino: i64, end: i64, e: &Extent, buf: &mut [trynum::Word; VALUE_MAX]) -> Result<()> {
        let n = e.value(buf);
        self.put(&Key::extent(shim::w(ino), shim::w(end)), &buf[..n])
    }

    /// Give back inode `ino`'s data blocks from file block `from` on,
    /// and from 0 its inline value too (crate::inline), which a file has
    /// in place of blocks.
    pub fn free_data(&mut self, ino: i64, from: i64) -> Result<()> {
        let mut it = Item::new();
        loop {
            if !self.seek(&Key::extent(shim::w(ino), shim::w(from)), true, &mut it)? {
                return Ok(());
            }
            let k = it.key;
            if shim::i(k.ino()) != ino {
                return Ok(());
            }
            if shim::i(k.kind()) == K_INLINE {
                // K_INLINE sorts after K_EXTENT, so this seek finds an
                // inline file's value where it would find its extents:
                // deleted by the key found, with no lookup of its own.
                if from == 0 {
                    self.delete(&k)?;
                }
                return Ok(());
            }
            if shim::i(k.kind()) != K_EXTENT {
                return Ok(());
            }
            let end = shim::i(k.w[2]);
            let Some(e) = Extent::from_value(it.value()) else {
                return Err(E_IO);
            };
            let (start, len, first) = (shim::i(e.start), shim::i(e.len), shim::i(e.first(shim::w(end))));
            self.delete(&k)?;
            let keep = (from - first).max(0); // blocks of it below from
            for b in start + keep..start + len {
                self.release(b);
            }
            if keep > 0 {
                // What stays keeps its birth and its sums, in the value
                // `it` still holds; those of the blocks given back go.
                let n = Extent::shorten(&mut it.value, shim::w(keep));
                self.put(&Key::extent(shim::w(ino), shim::w(first + keep)), &it.value[..n])?;
            }
        }
    }
}
