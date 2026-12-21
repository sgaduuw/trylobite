// crates/tryfs/src/data.rs: a file's data, where its blocks are,
// writing them, and giving them back.
//
// A file's data is its extents, [ino, K_EXTENT, end] = [first block,
// length, birth, sums...] (extent.tst): file blocks end - length to
// end - 1, in disk blocks first to first + length - 1. A file block no
// extent covers is a hole, and reads as zeros.
//
// A committed block is never written over: a write copies it to a fresh
// block first (Fs::write_begin), as the tree copies a node, so a power
// cut leaves the old data under the old tree. Each block's sum goes into
// its extent as it is written, and is checked when the block is read
// into a window (Fs::read_block).
//
// The Rust's write_block takes a closure, `fill`, that writes into the
// block's slot between the copy and the extent's update. Tryst has no
// closures yet (stage 3), so the write is two calls: `write_begin` does
// what comes before the fill and gives a `Write` holding the slot, the
// caller fills `fs.store` at `w.slot`, and `write_end` does what comes
// after. A fill that fails is one whose caller never calls write_end:
// no item has changed, and the call must be aborted all the same, as
// the Rust's must be.

use layout::BLOCK_WORDS;
use layout::NO_BLOCK;
use layout::EX_SUMS;
use layout::EXT_MAX;
use layout::FS_MAX_BLOCKS;
use layout::K_EXTENT;
use layout::K_INLINE;
use layout::E_IO;
use layout::E_FBIG;
use extent::Extent;
use fs::CACHED;
use fs::Fs;
use key::Key;
use store::Store;
use tree::Item;
use tree::VALUE_MAX;

// A write begun (Fs::write_begin): the slot to fill, and what write_end
// needs to finish it.
#[derive(Copy, Clone)]
pub struct Write {
    // The slot of the block to fill, loaded and, for a block written
    // again, checked.
    pub slot: Word,
    // The disk block.
    pub b: Word,
    ino: Word,
    fb: Word,
    first: Word,
    old: Word,
    // Whether the block is this call's already, written again in place.
    again: bool,
    // The extent item the seek found, or the one before fb's.
    it: Item,
    // The extent holding fb, if one does: its end and itself.
    held: Option[(Word, Extent)],
    // The extent ending at fb, if one does and fb begins its own.
    prev: Option[Extent],
    grow: bool,
    before: Key,
}

impl[S: Store] Fs[S] {
    // The extent bmap found lately (`ecache`) that covers file block `fb`
    // of inode `ino`: its index there, if one does.
    fn cached(self, ino: Word, fb: Word) -> Option[Word] {
        for k in 0..CACHED {
            if let Some(c) = self.ecache[k] {
                if c.ino == ino && c.first <= fb && fb < c.first + c.e.len {
                    return Some(k);
                }
            }
        }
        None
    }

    // The disk block holding file block `fb` of inode `ino`, or NO_BLOCK
    // for a hole.
    pub fn bmap(inout self, ino: Word, fb: Word) -> Result[Word, Word] {
        Ok(self.bmap_sum(ino, fb)?.0)
    }

    // The disk block holding file block `fb` of inode `ino` and the sum
    // its extent records for it, or (NO_BLOCK, 0) for a hole: from the
    // extent cache when an extent there covers it, with no lookup.
    pub fn bmap_sum(inout self, ino: Word, fb: Word) -> Result[(Word, Word), Word] {
        if let Some(k) = self.cached(ino, fb) {
            if let Some(c) = self.ecache[k] {
                let i = fb - c.first;
                return Ok((c.e.start + i, c.e.sums[i]));
            }
        }
        let mut b = [NO_BLOCK];
        let mut sum = [0];
        self.bmap_sums(ino, fb, inout b[..], inout sum[..])?;
        Ok((b[0], sum[0]))
    }

    // The disk blocks holding file blocks `fb` on of inode `ino`, as many
    // as `blocks` has room for (and `sums`, which must be as long), and
    // the sum each one's extent records: NO_BLOCK and 0 for a hole. One
    // tree lookup an extent, not a block, for a program load, which wants
    // a window's worth at once, and none for an extent cached.
    pub fn bmap_sums(inout self, ino: Word, fb: Word, inout blocks: [Word], inout sums: [Word]) -> Result[(), Word] {
        let mut it = Item::new();
        let mut k = 0;
        while k < blocks.len() {
            let at = fb + k;
            let left = blocks.len() - k;
            // Holes from at: up to the next extent, or all that are left
            // when there is none.
            let mut run = left;
            let mut found: Option[(Word, Extent)] = None;
            if let Some(c) = self.cached(ino, at) {
                if let Some(c) = self.ecache[c] {
                    found = Some((c.first, c.e));
                }
            }
            if found.is_none()
                && self.seek(Key::extent(ino, at), true, inout it)?
                && it.key.ino() == ino
                && it.key.kind() == K_EXTENT
            {
                let e = Extent::from_value(it.value()).ok_or(E_IO)?;
                let first = e.first(it.key.w[2]);
                if first <= at {
                    self.cache_extent(ino, first, e);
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
                    let n = (first + e.len - at).min(left);
                    let i = at - first;
                    for j in 0..n {
                        blocks[k + j] = e.start + i + j;
                        sums[k + j] = e.sums[i + j];
                    }
                    k += n;
                }
                None => {
                    for j in k..k + run {
                        blocks[j] = NO_BLOCK;
                        sums[j] = 0;
                    }
                    k += run;
                }
            }
        }
        Ok(())
    }

    // The sum of the data block in slot `s`: FS_SUM over every one of its
    // words, none skipped, since a data block keeps its sum in its extent
    // and not in itself. A block of zeros sums to 0.
    pub fn data_sum(self, s: Word) -> Word {
        self.store.sum_words(s, BLOCK_WORDS, BLOCK_WORDS)
    }

    // Check the data block `b`, in slot `s`, against `sum`, its extent's:
    // once a load, as a node is, so nothing if the slot is checked already
    // (it was written by this call, or read and found good). E_IO on a
    // mismatch, with `bad_block` naming `b`; the slot stays unchecked, so
    // that a second read finds it again.
    pub fn check_data(inout self, s: Word, b: Word, sum: Word) -> Result[(), Word] {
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

    // The slot holding file block `fb` of inode `ino`, its data checked
    // against the sum its extent records, or None for a hole (which reads
    // as zeros). E_IO if the block is not what was written. A block costs
    // no tree lookup while its extent is cached (`ecache`). The lookup,
    // when there is one, comes before the block is loaded, since it reads
    // nodes, which may take the block's slot.
    pub fn read_block(inout self, ino: Word, fb: Word) -> Result[Option[Word], Word] {
        let (b, sum) = self.bmap_sum(ino, fb)?;
        if b == NO_BLOCK {
            return Ok(None);
        }
        let s = self.store.load(b)?;
        self.check_data(s, b, sum)?;
        Ok(Some(s))
    }

    // Begin writing file block `fb` of inode `ino`: make it a block of
    // this call, holding what it held (zeros for a hole, nothing read when
    // `whole`), and give its slot, for the caller to fill and then finish
    // with write_end, which records its sum in its extent. `whole` says
    // the caller writes every tryte, so the old data need not be read. A
    // block this call already wrote is written again in place, first
    // checked against the sum this call recorded for it. A committed one
    // is checked against its sum, then copied to a fresh block, and its
    // extent split around `fb` at write_end: the pieces before and after
    // keep its birth and their sums, and the old block is freed at the
    // commit, so the trees the superblocks name keep their data.
    //
    // E_FBIG outside 0..FS_MAX_BLOCKS, E_NOSPC, E_IO for old data that
    // fails its sum; after a failure the call must be aborted.
    pub fn write_begin(inout self, ino: Word, fb: Word, whole: bool) -> Result[Write, Word] {
        if fb < 0 || fb >= FS_MAX_BLOCKS {
            return Err(E_FBIG);
        }
        let mut it = Item::new();
        let mut held: Option[(Word, Extent)] = None;
        if self.seek(Key::extent(ino, fb), true, inout it)? && it.key.ino() == ino && it.key.kind() == K_EXTENT {
            let e = Extent::from_value(it.value()).ok_or(E_IO)?;
            if e.first(it.key.w[2]) <= fb {
                held = Some((it.key.w[2], e));
            }
        }
        let (first, old) = match held {
            Some((end, e)) => (e.first(end), e.start + fb - e.first(end)),
            None => (fb, NO_BLOCK),
        };
        let before = Key::extent(ino, fb);
        if old != NO_BLOCK && self.is_fresh(old) {
            // Written by this call: again in place, checked first against
            // the sum this call recorded for it, as any block read is: a
            // store may have written it early to make room and read it
            // back since, and summing what came back would bless trytes
            // the disk changed. Nothing to do for a slot still checked
            // from its first write.
            let s = self.store.load(old)?;
            self.check_data(s, old, it.value[EX_SUMS + fb - first])?;
            return Ok(Write {
                slot: s,
                b: old,
                ino: ino,
                fb: fb,
                first: first,
                old: old,
                again: true,
                it: it,
                held: held,
                prev: None,
                grow: false,
                before: before,
            });
        }
        // Where fb's new block goes: after the extent ending at fb, which
        // it then grows, when that block is free and the extent has room;
        // else near it, or near the old block. Only another extent can end
        // at fb, and only when fb begins the one holding it.
        let mut near = if old == NO_BLOCK { 0 } else { old + 1 };
        let mut prev: Option[Extent] = None;
        if fb > 0 && first == fb && self.get(before, inout it)? {
            let e = Extent::from_value(it.value()).ok_or(E_IO)?;
            near = e.start + e.len;
            prev = Some(e);
        }
        // Copying bad data would give it a good sum: the old block must be
        // what was written. Checked once a load (check_data), and copied
        // from this same slot, before any other load can take it and a
        // second read bring back other data.
        let mut src: Option[Word] = None;
        if !whole {
            if let Some((_, e)) = held {
                let s = self.store.load(old)?;
                self.check_data(s, old, e.sums[fb - first])?;
                src = Some(s);
            }
        }
        let roomy = match prev {
            Some(e) => e.len < EXT_MAX,
            None => false,
        };
        let grow = roomy && self.alloc_at(near);
        let b = if grow { near } else { self.alloc(near)? };
        match src {
            Some(s) => {
                self.store.copy_to(s, b)?;
            }
            None => {
                self.store.zeros(b)?;
            }
        }
        let s = self.store.load(b)?;
        Ok(Write {
            slot: s,
            b: b,
            ino: ino,
            fb: fb,
            first: first,
            old: old,
            again: false,
            it: it,
            held: held,
            prev: prev,
            grow: grow,
            before: before,
        })
    }

    // Finish write `w`, its slot filled: record the block's sum in its
    // extent, splitting or growing extents as write_begin found them. The
    // slot is checked, as written here. The disk block.
    pub fn write_end(inout self, sink w: Write) -> Result[Word, Word] {
        let mut w = w;
        let sum = self.data_sum(w.slot);
        self.store.set_checked(w.slot);
        if w.again {
            // The new sum into the value `it` still holds as the seek
            // found it.
            w.it.value[EX_SUMS + w.fb - w.first] = sum;
            let k = w.it.key;
            self.put(k, w.it.value())?;
            return Ok(w.old);
        }
        if let Some((end, e)) = w.held {
            let mut e = e;
            let i = w.fb - w.first;
            if i > 0 {
                // The piece before, ending at fb.
                e.value(inout w.it.value);
                let n = Extent::shorten(inout w.it.value, i);
                self.put(w.before, w.it.value[0..n])?;
            }
            if w.fb + 1 < end {
                // The piece after, under the extent's own key.
                let rest = end - w.fb - 1;
                for j in 0..rest {
                    e.sums[j] = e.sums[i + 1 + j];
                }
                for j in rest..EXT_MAX {
                    e.sums[j] = 0;
                }
                e.start = w.old + 1;
                e.len = rest;
                self.put_extent(w.ino, end, e, inout w.it.value)?;
            }
            // Else the extent ended at fb + 1, so its key is the one the
            // new or grown extent is put under below, which replaces it:
            // deleting it first would be a second walk for nothing.
            self.release(w.old);
        }
        let grown = match w.prev {
            Some(e) => {
                if w.grow {
                    // It keeps its birth: older is safe, younger would free
                    // a block a snapshot still has.
                    let mut e = e;
                    self.delete(w.before)?;
                    e.sums[e.len] = sum;
                    e.len += 1;
                    self.put_extent(w.ino, w.fb + 1, e, inout w.it.value)?;
                    true
                } else {
                    false
                }
            }
            None => false,
        };
        if !grown {
            let mut e = Extent { start: w.b, len: 1, birth: self.this_commit(), sums: [0; EXT_MAX] };
            e.sums[0] = sum;
            self.put_extent(w.ino, w.fb + 1, e, inout w.it.value)?;
        }
        Ok(w.b)
    }

    // Put extent `e` of inode `ino`, ending before file block `end`,
    // through the caller's value buffer `buf`, which the file server's
    // stack has room for once.
    fn put_extent(inout self, ino: Word, end: Word, e: Extent, inout buf: [Word; VALUE_MAX]) -> Result[(), Word] {
        let n = e.value(inout buf);
        self.put(Key::extent(ino, end), buf[0..n])
    }

    // Give back inode `ino`'s data blocks from file block `start` on, and
    // from 0 its inline value too (inline.tst), which a file has in place
    // of blocks. (`start` is the Rust's `from`, a keyword in Tryst.)
    pub fn free_data(inout self, ino: Word, start: Word) -> Result[(), Word] {
        let mut it = Item::new();
        loop {
            if !self.seek(Key::extent(ino, start), true, inout it)? {
                return Ok(());
            }
            let k = it.key;
            if k.ino() != ino {
                return Ok(());
            }
            if k.kind() == K_INLINE {
                // K_INLINE sorts after K_EXTENT, so this seek finds an
                // inline file's value where it would find its extents:
                // deleted by the key found, with no lookup of its own.
                if start == 0 {
                    self.delete(k)?;
                }
                return Ok(());
            }
            if k.kind() != K_EXTENT {
                return Ok(());
            }
            let e = match Extent::from_value(it.value()) {
                Some(e) => e,
                None => return Err(E_IO),
            };
            let first = e.first(k.w[2]);
            self.delete(k)?;
            let keep = (start - first).max(0); // blocks of it below start
            let mut b = e.start + keep;
            while b < e.start + e.len {
                self.release(b);
                b += 1;
            }
            if keep > 0 {
                // What stays keeps its birth and its sums, in the value
                // `it` still holds; those of the blocks given back go.
                let n = Extent::shorten(inout it.value, keep);
                self.put(Key::extent(ino, first + keep), it.value[0..n])?;
            }
        }
    }
}
