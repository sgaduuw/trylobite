//! The file server's store: its NWIN block windows, which the disk
//! server reads blocks into and writes them from, a call each. They are
//! a cache: the window used least recently goes when another block is
//! needed, a clean one first, else a dirty one written out early (only
//! ever a fresh block or a new data block, which the disk's tree does
//! not point to yet, so writing it early is safe; tryfs's store.rs).
//! A superblock is never written early, and a flush writes every dirty
//! window in any order: Fs::commit flushes the tree, then the superblock
//! naming it, on its own.

use tryfs::layout::*;
use tryfs::consts::E_IO;
use tryfs::{Result, Slot, Store};
use trynum::{Tryte, Word};

use crate::sys;

const NW: usize = NWIN as usize;
const NONE: i64 = -1;

#[derive(Clone, Copy)]
struct Win {
    block: i64,
    used: u32,
    dirty: bool,
    checked: bool,
    node: bool,
    /// The window's residency number, which ties its slot array to the leaf
    /// it was made for (servers/fsd/fs_find.s; not the tree's generation): a number
    /// no other residency of any window has had, given when a block is put
    /// in (`put`), kept when it is copied to another block.
    id: i64,
}

pub struct Windows {
    /// The disk server's process.
    pub disk: i64,
    w: [Win; NW],
    clock: u32,
    seq: Word,
    gens: i64, // the last residency number given
    made: u32, // a bit for each window SYS_WINDOW has made
}

/// Window `k`'s centre, as the disk server and spawnw take it.
#[inline(always)]
pub fn centre(k: usize) -> i64 {
    V_BLOCK + PAGE * k as i64
}

/// Window `k`'s first word.
#[inline(always)]
fn base(k: usize) -> *mut u8 {
    (centre(k) + BLOCK_W0) as usize as *mut u8
}

/// Window `k`'s first tryte, where a file's data starts.
pub fn first_tryte(k: usize) -> i64 {
    centre(k) + BLOCK_T0
}

impl Windows {
    pub const fn new() -> Windows {
        let none = Win { block: NONE, used: 0, dirty: false, checked: false, node: false, id: 0 };
        Windows { disk: tryfs::layout::E_NOPROC, w: [none; NW], clock: 0, seq: Word::ZERO, gens: 0, made: 0 }
    }

    /// Window `k` holds block `b` afresh: nothing of what it held, its slot
    /// array included, is its now, which a new residency number says.
    fn put(&mut self, k: usize, b: i64, dirty: bool, checked: bool) {
        self.gens += 1;
        self.w[k] = Win { block: b, used: 0, dirty, checked, node: false, id: self.gens };
    }

    fn touch(&mut self, k: usize) {
        self.clock += 1;
        self.w[k].used = self.clock;
    }

    fn find(&self, b: i64) -> Option<usize> {
        (0..NW).find(|&k| self.w[k].block == b)
    }

    /// Make window `k` if it is not there yet.
    fn make(&mut self, k: usize) -> Result<()> {
        if self.made & (1 << k) == 0 {
            let r = sys::call(SYS_WINDOW, k as i64, 0, 0, 0, 0);
            if r < 0 {
                // A register holds a word: the E_IO is never taken.
                return Err(tryfs::Error::from_i64(r).unwrap_or(E_IO));
            }
            self.made |= 1 << k;
        }
        Ok(())
    }

    // Any nonzero result is E_IO. E_INTR never comes back here: trysys's
    // entry makes a call it cut short again, and fsd catches no signal
    // and diskd never answers NOTE_INTR anyway.
    fn disk_call(&self, op: i64, b: i64, k: usize) -> Result<()> {
        if sys::call(SYS_CALL, self.disk, op, b, centre(k), 0) != 0 {
            return Err(E_IO);
        }
        Ok(())
    }

    /// Write window `k`'s block, sealing it first if it is a node and
    /// `seal`: a fresh node written before the commit is sealed so that it
    /// reads back sound, and the commit's flush writes the nodes it has
    /// sealed, each parent holding its children's sums, as they are.
    fn write(&mut self, k: usize, seal: bool) -> Result<()> {
        if seal && self.w[k].node {
            tryfs::node::seal(self, k, self.seq);
        }
        self.disk_call(DK_WRITE, self.w[k].block, k)?;
        self.w[k].dirty = false;
        Ok(())
    }

    /// A window to put a new block in: the clean one used least
    /// recently, else the dirty one used least recently, written out.
    fn victim(&mut self) -> Result<usize> {
        let mut best: Option<usize> = None;
        for k in 0..NW {
            if !self.w[k].dirty && best.is_none_or(|b| self.w[k].used < self.w[b].used) {
                best = Some(k);
            }
        }
        if best.is_none() {
            for k in 0..NW {
                if self.w[k].block >= FS_SUPERS && best.is_none_or(|b| self.w[k].used < self.w[b].used) {
                    best = Some(k);
                }
            }
            let k = best.ok_or(E_IO)?;
            self.write(k, true)?;
        }
        let k = best.ok_or(E_IO)?;
        self.make(k)?;
        Ok(k)
    }

    /// Read block `b` into window `k`, which must not be dirty: what it
    /// held is dropped, and so is any other window's copy of `b`.
    pub fn read_into(&mut self, b: i64, k: usize) -> Result<()> {
        if self.w[k].block == b {
            self.touch(k);
            return Ok(());
        }
        if let Some(other) = self.find(b) {
            if self.w[other].dirty {
                self.write(other, true)?; // early, as victim's
            }
            self.w[other].block = NONE;
        }
        self.make(k)?;
        self.w[k].block = NONE; // nothing, unless the read works
        self.w[k].dirty = false;
        self.disk_call(DK_READ, b, k)?;
        self.put(k, b, false, false);
        self.touch(k);
        Ok(())
    }

    /// Say that the block in window `k` changed by other means (a copyin).
    /// Not its slots' (servers/fsd/fs_find.s): the copyin writes trytes of a file's
    /// data, or of an inline value in its leaf, which move no item.
    pub fn mark_dirty(&mut self, k: usize) {
        self.w[k].dirty = true;
    }

    /// Make window `k` a scratch window: zeroed, clean and no block's, so
    /// that nothing takes it for one or writes it out. E_IO if it is
    /// dirty. spawn puts an inline program in window 0 so, where a
    /// program's first block goes. Touched, so that the next load takes
    /// another window while a clean one is left.
    pub fn scratch(&mut self, k: usize) -> Result<()> {
        // E_IO rather than dropping a change the commit has not written.
        if self.w[k].dirty {
            return Err(E_IO);
        }
        self.make(k)?;
        let p = base(k).wrapping_sub(1); // the first tryte
        unsafe { core::ptr::write_bytes(p, 0, 3 * BLOCK_WORDS as usize) };
        self.put(k, NONE, false, false);
        self.touch(k);
        Ok(())
    }

    /// Copy `n` words of slot `from`, from its word `at`, to the start of
    /// scratch window `k`, which stays clean. E_IO if `from` is `k` or `k`
    /// has a block: the copy would read what it writes, or dirty a block
    /// behind the store's back.
    pub fn copy_to_scratch(&mut self, from: Slot, at: usize, k: usize, n: usize) -> Result<()> {
        if from == k || self.w[k].block != NONE {
            return Err(E_IO);
        }
        let pa = base(from).wrapping_sub(1);
        let pb = base(k).wrapping_sub(1);
        unsafe { core::ptr::copy_nonoverlapping(pa.wrapping_add(3 * at), pb, 3 * n) };
        Ok(())
    }
}

impl Store for Windows {
    fn load(&mut self, b: Word) -> Result<Slot> {
        let b = b.to_i64();
        if let Some(k) = self.find(b) {
            self.touch(k);
            return Ok(k);
        }
        let k = self.victim()?;
        self.read_into(b, k)?;
        Ok(k)
    }

    fn zero(&mut self, b: Word) -> Result<Slot> {
        let b = b.to_i64();
        let k = match self.find(b) {
            Some(k) => k,
            None => self.victim()?,
        };
        let p = base(k).wrapping_sub(1); // the first tryte
        unsafe { core::ptr::write_bytes(p, 0, 3 * BLOCK_WORDS as usize) };
        self.put(k, b, true, true);
        self.touch(k);
        Ok(k)
    }

    #[inline(always)]
    fn word(&self, s: Slot, i: usize) -> Word {
        // SAFETY: lw loads a word, so the value is in a word's range.
        unsafe { Word::from_i64_unchecked(sys::word(base(s), i)) }
    }

    fn find(&self, s: Slot, from: usize, k: &[Word], strict: bool) -> Option<(usize, bool)> {
        Some(sys::find(base(s), s, self.w[s].id, from, k, strict))
    }

    fn verify_items(&self, s: Slot) -> Option<bool> {
        Some(sys::slot_verify(base(s), s, self.w[s].id))
    }

    fn item_added(&mut self, s: Slot, pos: usize, size: usize) {
        sys::slot_add(s, pos, size);
    }

    fn item_removed(&mut self, s: Slot, pos: usize, size: usize) {
        sys::slot_del(s, pos, size);
    }

    fn item_resized(&mut self, s: Slot, pos: usize, old: usize, new: usize) {
        sys::slot_resize(s, pos, old, new);
    }

    fn trytes(&self, w: Word) -> [Tryte; 3] {
        sys::trytes(w.to_i64())
    }

    fn sum_words(&self, s: Slot, n: usize, skip: usize) -> Word {
        // SAFETY: fs_sum leaves a word, loaded with lw.
        unsafe { Word::from_i64_unchecked(sys::sum(base(s), n, skip)) }
    }

    fn set_word(&mut self, s: Slot, i: usize, w: Word) {
        sys::set_word(base(s), i, w.to_i64());
        self.w[s].dirty = true;
    }

    fn move_words(&mut self, s: Slot, from: usize, to: usize, n: usize) {
        let p = base(s).wrapping_sub(1); // the first tryte
        unsafe { core::ptr::copy(p.wrapping_add(3 * from), p.wrapping_add(3 * to), 3 * n) };
        self.w[s].dirty = true;
    }

    fn copy_words(&mut self, a: Slot, from: usize, b: Slot, to: usize, n: usize) {
        let pa = base(a).wrapping_sub(1);
        let pb = base(b).wrapping_sub(1);
        // `ptr::copy`, not `copy_nonoverlapping`: the trait lets `a` be
        // `b` with the ranges overlapping (Store::copy_words), where the
        // latter is undefined behaviour. Both are the same tmove here
        // (fs_copy.s), so the sound one costs nothing.
        unsafe { core::ptr::copy(pa.wrapping_add(3 * from), pb.wrapping_add(3 * to), 3 * n) };
        self.w[b].dirty = true;
    }

    fn copy_to(&mut self, s: Slot, to: Word) -> Result<Slot> {
        let to = to.to_i64();
        if let Some(other) = self.find(to) {
            if other != s {
                self.w[other].block = NONE;
                self.w[other].dirty = false;
            }
        }
        self.w[s].block = to;
        self.w[s].dirty = true;
        self.w[s].checked = true;
        self.touch(s);
        Ok(s)
    }

    fn forget(&mut self, b: Word) {
        let b = b.to_i64();
        if let Some(k) = self.find(b) {
            self.w[k].block = NONE;
            self.w[k].dirty = false;
        }
    }

    fn checked(&self, s: Slot) -> bool {
        self.w[s].checked
    }

    fn set_checked(&mut self, s: Slot) {
        self.w[s].checked = true;
    }

    fn set_node(&mut self, s: Slot) {
        self.w[s].node = true;
    }

    fn set_seq(&mut self, seq: Word) {
        self.seq = seq;
    }

    fn flush(&mut self) -> Result<()> {
        let mut result = Ok(());
        for k in 0..NW {
            if self.w[k].dirty {
                if let Err(e) = self.write(k, false) {
                    result = Err(e);
                }
            }
        }
        result
    }

    fn discard(&mut self) {
        for w in self.w.iter_mut() {
            if w.dirty {
                w.block = NONE;
                w.dirty = false;
            }
        }
    }
}
