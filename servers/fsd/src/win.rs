//! The file server's store: its NWIN block windows, which the disk
//! server reads blocks into and writes them from, a call each on the
//! disk's descriptor, DISK_FD, which init lets only the file server
//! inherit (include/layout.s). They are
//! a cache: the window used least recently goes when another block is
//! needed, a clean one first, else a dirty one written out early (only
//! ever a fresh block or a new data block, which the disk's tree does
//! not point to yet, so writing it early is safe; tryfs's store.rs).
//! A superblock is never written early, and a flush writes every dirty
//! window in any order: Fs::commit flushes the tree, then the superblock
//! naming it, on its own.

use tryfs::consts::{word, E_IO};
use tryfs::layout::index::{BLOCK_WORDS, NWIN as NW, PAGE, V_BLOCK};
use tryfs::layout::word::{DISK_FD, FS_SUPERS, IO_READ, IO_WRITE, SYS_IOCALL, SYS_WINDOW};
use tryfs::{layout, Result, Slot, Store};
use trynum::{Tryte, Word};

use crate::sys;

/// No block: a window's block number when it holds none, as no block on
/// the disk can be.
const NONE: Word = Word::new(-1);

#[derive(Clone, Copy)]
struct Win {
    block: Word,
    /// The clock when it was last used: a count, not a number on the
    /// disk, so a usize, whose add and compare are one instruction each.
    used: usize,
    dirty: bool,
    checked: bool,
    node: bool,
    /// The window's residency number, which ties its slot array to the leaf
    /// it was made for (servers/fsd/fs_find.s; not the tree's generation): a number
    /// no other residency of any window has had, given when a block is put
    /// in (`put`), kept when it is copied to another block.
    id: Word,
}

pub struct Windows {
    w: [Win; NW],
    clock: usize,
    seq: Word,
    gens: Word,       // the last residency number given
    made: [bool; NW], // each window SYS_WINDOW has made
}

/// Window 0's first tryte, V_BLOCK + BLOCK_T0, as an address: window `k`'s
/// is PAGE * k on. The windows' addresses are `usize` arithmetic, which
/// the compiler folds, and hoists out of a loop over a block's words,
/// where a `Word`'s are builtins it cannot move; Store::word asks for one
/// on every word it reads. The build checks it is an address.
const T0: usize = {
    let t = layout::V_BLOCK + layout::BLOCK_T0;
    assert!(t > 0 && t < 1 << 31, "the block windows are at no address");
    t as usize
};

/// Window `k`'s centre, as the disk server and spawnw take it.
#[inline(always)]
pub fn centre(k: usize) -> Word {
    word(V_BLOCK + PAGE * k)
}

/// Window `k`'s first tryte, as an address.
#[inline(always)]
fn first(k: usize) -> *mut u8 {
    (T0 + PAGE * k) as *mut u8
}

/// Window `k`'s first word, a tryte on from its first tryte.
#[inline(always)]
fn base(k: usize) -> *mut u8 {
    first(k).wrapping_add(1)
}

/// Window `k`'s first tryte, where a file's data starts.
pub fn first_tryte(k: usize) -> Word {
    word(T0 + PAGE * k)
}

/// A disk call: IO_READ or IO_WRITE of block `b` to or from the
/// page-sized buffer centred at `buf`, in this process's memory. The disk
/// server's answer: 0, or how it failed (E_BADF with no disk descriptor,
/// a file server started without one).
pub fn disk(op: Word, b: Word, buf: Word) -> Word {
    sys::call(SYS_IOCALL, &[DISK_FD, op, b, buf])
}

impl Windows {
    pub const fn new() -> Windows {
        let none = Win { block: NONE, used: 0, dirty: false, checked: false, node: false, id: Word::ZERO };
        let w = [none; NW];
        Windows { w, clock: 0, seq: Word::ZERO, gens: Word::ZERO, made: [false; NW] }
    }

    /// Window `k` holds block `b` afresh: nothing of what it held, its slot
    /// array included, is its now, which a new residency number says.
    fn put(&mut self, k: usize, b: Word, dirty: bool, checked: bool) {
        self.gens = self.gens + Word::ONE;
        self.w[k] = Win { block: b, used: 0, dirty, checked, node: false, id: self.gens };
    }

    fn touch(&mut self, k: usize) {
        // Wrapping: 2^32 uses on, the order is wrong once, and one window
        // goes early, which costs a read and nothing else.
        self.clock = self.clock.wrapping_add(1);
        self.w[k].used = self.clock;
    }

    fn find(&self, b: Word) -> Option<usize> {
        (0..NW).find(|&k| self.w[k].block == b)
    }

    /// Make window `k` if it is not there yet.
    fn make(&mut self, k: usize) -> Result<()> {
        if !self.made[k] {
            let r = sys::call(SYS_WINDOW, &[word(k)]);
            if r < Word::ZERO {
                return Err(r);
            }
            self.made[k] = true;
        }
        Ok(())
    }

    // Any nonzero result is E_IO. E_INTR never comes back here: trysys's
    // entry makes a call it cut short again, and fsd catches no signal
    // and diskd never answers NOTE_INTR anyway.
    fn disk_call(&self, op: Word, b: Word, k: usize) -> Result<()> {
        if disk(op, b, centre(k)) != Word::ZERO {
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
        self.disk_call(IO_WRITE, self.w[k].block, k)?;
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
    pub fn read_into(&mut self, b: Word, k: usize) -> Result<()> {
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
        self.disk_call(IO_READ, b, k)?;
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
        // SAFETY: make has made window k, a page mapped writable, and a
        // block is the 3 * BLOCK_WORDS trytes from its first tryte.
        unsafe { core::ptr::write_bytes(first(k), 0, 3 * BLOCK_WORDS) };
        self.put(k, NONE, false, false);
        self.touch(k);
        Ok(())
    }

    /// Copy `n` words of slot `from`, from its word `at`, to the start of
    /// scratch window `k`, which stays clean. E_IO if `from` is `k` or `k`
    /// has a block: the copy would read what it writes, or dirty a block
    /// behind the store's back; and if either window is not made, or the
    /// words run past a block.
    pub fn copy_to_scratch(&mut self, from: Slot, at: usize, k: usize, n: usize) -> Result<()> {
        // What the copy needs, checked here rather than trusted to the
        // caller (its scratch and find_value): a few compares, once a spawn.
        if from == k || self.w[k].block != NONE || !self.made[k] || !self.made[from] {
            return Err(E_IO);
        }
        if n > BLOCK_WORDS || at > BLOCK_WORDS - n {
            return Err(E_IO);
        }
        // SAFETY: both windows are made, so mapped and writable, and the
        // words at to at + n are within a block, as are 0 to n; from != k,
        // so the ranges cannot overlap.
        unsafe { core::ptr::copy_nonoverlapping(first(from).wrapping_add(3 * at), first(k), 3 * n) };
        Ok(())
    }
}

impl Store for Windows {
    fn load(&mut self, b: Word) -> Result<Slot> {
        if let Some(k) = self.find(b) {
            self.touch(k);
            return Ok(k);
        }
        let k = self.victim()?;
        self.read_into(b, k)?;
        Ok(k)
    }

    fn zero(&mut self, b: Word) -> Result<Slot> {
        let k = match self.find(b) {
            Some(k) => k,
            None => self.victim()?,
        };
        // SAFETY: victim made window k, or find found it holding a block,
        // so made; a block is the 3 * BLOCK_WORDS trytes from its first.
        unsafe { core::ptr::write_bytes(first(k), 0, 3 * BLOCK_WORDS) };
        self.put(k, b, true, true);
        self.touch(k);
        Ok(k)
    }

    #[inline(always)]
    fn word(&self, s: Slot, i: usize) -> Word {
        sys::word(base(s), i)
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
        sys::trytes(w)
    }

    fn sum_words(&self, s: Slot, n: usize, skip: usize) -> Word {
        sys::sum(base(s), n, skip)
    }

    fn set_word(&mut self, s: Slot, i: usize, w: Word) {
        sys::set_word(base(s), i, w);
        self.w[s].dirty = true;
    }

    fn move_words(&mut self, s: Slot, from: usize, to: usize, n: usize) {
        let p = first(s);
        // SAFETY: slot s is a made window holding a block, and tryfs
        // keeps from + n and to + n within BLOCK_WORDS (an item's move in
        // its node); ptr::copy allows the overlap.
        unsafe { core::ptr::copy(p.wrapping_add(3 * from), p.wrapping_add(3 * to), 3 * n) };
        self.w[s].dirty = true;
    }

    fn copy_words(&mut self, a: Slot, from: usize, b: Slot, to: usize, n: usize) {
        // `ptr::copy`, not `copy_nonoverlapping`: the trait lets `a` be
        // `b` with the ranges overlapping (Store::copy_words), where the
        // latter is undefined behaviour. Both are the same tmove here
        // (fs_copy.s), so the sound one costs nothing.
        // SAFETY: slots a and b are made windows holding blocks, and tryfs
        // keeps from + n and to + n within BLOCK_WORDS; ptr::copy allows
        // a to be b, overlapping.
        unsafe { core::ptr::copy(first(a).wrapping_add(3 * from), first(b).wrapping_add(3 * to), 3 * n) };
        self.w[b].dirty = true;
    }

    fn copy_to(&mut self, s: Slot, to: Word) -> Result<Slot> {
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
