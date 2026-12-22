// The Rust server's win.rs's counterpart: the file server's store, its
// NWIN block windows, which the disk server reads blocks into and writes
// them from, a call each on the disk's descriptor, DISK_FD, which init
// lets only the file server inherit (include/layout.s). They are a
// cache: the window used least recently goes when another block is
// needed, a clean one first, else a dirty one written out early (only
// ever a fresh block or a new data block, which the disk's tree does not
// point to yet, so writing it early is safe; tryfs's store.tst). A
// superblock is never written early, and a flush writes every dirty
// window in any order: Fs::commit flushes the tree, then the superblock
// naming it, on its own.
//
// A slot is a window's number, a Word.

use tryfs::layout::BLOCK_T0;
use tryfs::layout::BLOCK_WORDS;
use tryfs::layout::DISK_FD;
use tryfs::layout::E_IO;
use tryfs::layout::FS_SUPERS;
use tryfs::layout::IO_READ;
use tryfs::layout::IO_WRITE;
use tryfs::layout::NWIN;
use tryfs::layout::PAGE;
use tryfs::layout::SYS_IOCALL;
use tryfs::layout::SYS_WINDOW;
use tryfs::layout::V_BLOCK;
use tryfs::node;
use sys;
use tryfs::store::Store;

// No block: a window's block number when it holds none, as no block on
// the disk can be.
const NONE: Word = -1;

// Window 0's first tryte: window `k`'s is PAGE * k on.
const T0: Word = V_BLOCK + BLOCK_T0;

#[derive(Copy, Clone)]
pub struct Win {
    pub block: Word,
    // The clock when it was last used: a count, not a number on the disk.
    pub used: Word,
    pub dirty: bool,
    pub checked: bool,
    pub node: bool,
    // The window's residency number, which ties its slot array to the
    // leaf it was made for (servers/fsd/fs_find.s; not the tree's
    // generation): a number no other residency of any window has had,
    // given when a block is put in (`put`), kept when it is copied to
    // another block.
    pub id: Word,
}

pub struct Windows {
    w: [Win; NWIN],
    clock: Word,
    seq: Word,
    // The last residency number given.
    gens: Word,
    // Each window SYS_WINDOW has made.
    made: [bool; NWIN],
}

// Window `k`'s centre, as the disk server and spawnw take it.
pub fn centre(k: Word) -> Word {
    V_BLOCK + PAGE * k
}

// Window `k`'s first tryte, where a file's data starts.
pub fn first_tryte(k: Word) -> Word {
    T0 + PAGE * k
}

// Window `k`'s first word, a tryte on from its first tryte.
fn base(k: Word) -> Word {
    first_tryte(k) + 1
}

// A disk call: IO_READ or IO_WRITE of block `b` to or from the
// page-sized buffer centred at `buf`, in this process's memory. The disk
// server's answer: 0, or how it failed (E_BADF with no disk descriptor, a
// file server started without one).
pub fn disk(op: Word, b: Word, buf: Word) -> Word {
    sys::call(SYS_IOCALL, [DISK_FD, op, b, buf][..])
}

// No block, never used.
fn empty() -> Win {
    Win { block: NONE, used: 0, dirty: false, checked: false, node: false, id: 0 }
}

// The window to put a new block in: the clean one used least recently,
// or with `dirty`, of the windows that are not a superblock's (every one
// dirty when no clean one is left), the one used least recently. None if
// there is none. Ties go to the lowest window.
pub fn least_used(w: [Win], dirty: bool) -> Option[Word] {
    let mut best: Option[Word] = None;
    for k in 0..w.len() {
        let fits = if dirty { w[k].block >= FS_SUPERS } else { !w[k].dirty };
        if fits && best.is_none_or(fn(b) w[k].used < w[b].used) {
            best = Some(k);
        }
    }
    best
}

// The window holding block `b`, if one does. Every block read comes
// through here, so it is a plain index loop: the slice's `position` with a
// closure costs about 17 steps a window probed and 46 a lookup on top,
// against about 6 a window here.
pub fn holding(w: [Win], b: Word) -> Option[Word] {
    for k in 0..w.len() {
        if w[k].block == b {
            return Some(k);
        }
    }
    None
}

impl Windows {
    pub fn new() -> Windows {
        Windows { w: [empty(); NWIN], clock: 0, seq: 0, gens: 0, made: [false; NWIN] }
    }

    // Window `k` holds block `b` afresh: nothing of what it held, its slot
    // array included, is its now, which a new residency number says.
    fn put(inout self, k: Word, b: Word, dirty: bool, checked: bool) {
        self.gens += 1;
        self.w[k] = Win { block: b, used: 0, dirty: dirty, checked: checked, node: false, id: self.gens };
    }

    // Wrapping, as the Rust's usize clock does; a word's clock never comes
    // near it, and a wrong order once only takes a window early.
    fn touch(inout self, k: Word) {
        self.clock = self.clock.wrapping_add(1);
        self.w[k].used = self.clock;
    }

    // Make window `k` if it is not there yet.
    fn make(inout self, k: Word) -> Result[(), Word] {
        if !self.made[k] {
            let r = sys::call(SYS_WINDOW, [k][..]);
            if r < 0 {
                return Err(r);
            }
            self.made[k] = true;
        }
        Ok(())
    }

    // Any nonzero result is E_IO. E_INTR never comes back here:
    // fs_syscall makes a call it cut short again, and fsd catches no
    // signal and diskd never answers NOTE_INTR anyway.
    fn disk_call(self, op: Word, b: Word, k: Word) -> Result[(), Word] {
        if disk(op, b, centre(k)) != 0 {
            return Err(E_IO);
        }
        Ok(())
    }

    // Write window `k`'s block, sealing it first if it is a node and
    // `seal`: a fresh node written before the commit is sealed so that it
    // reads back sound, and the commit's flush writes the nodes it has
    // sealed, each parent holding its children's sums, as they are.
    fn write(inout self, k: Word, seal: bool) -> Result[(), Word] {
        if seal && self.w[k].node {
            let seq = self.seq;
            node::seal(inout self, k, seq);
        }
        self.disk_call(IO_WRITE, self.w[k].block, k)?;
        self.w[k].dirty = false;
        Ok(())
    }

    // A window to put a new block in: the clean one used least recently,
    // else the dirty one used least recently, written out.
    fn victim(inout self) -> Result[Word, Word] {
        let mut best = least_used(self.w[..], false);
        if best.is_none() {
            best = least_used(self.w[..], true);
            let k = best.ok_or(E_IO)?;
            self.write(k, true)?;
        }
        let k = best.ok_or(E_IO)?;
        self.make(k)?;
        Ok(k)
    }

    // Read block `b` into window `k`, which must not be dirty: what it
    // held is dropped, and so is any other window's copy of `b`.
    pub fn read_into(inout self, b: Word, k: Word) -> Result[(), Word] {
        if self.w[k].block == b {
            self.touch(k);
            return Ok(());
        }
        if let Some(other) = holding(self.w[..], b) {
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

    // Say that the block in window `k` changed by other means (a copyin).
    // Not its slots' (servers/fsd/fs_find.s): the copyin writes trytes of
    // a file's data, or of an inline value in its leaf, which move no
    // item.
    pub fn mark_dirty(inout self, k: Word) {
        self.w[k].dirty = true;
    }

    // Make window `k` a scratch window: zeroed, clean and no block's, so
    // that nothing takes it for one or writes it out. E_IO if it is dirty.
    // spawn puts an inline program in window 0 so, where a program's first
    // block goes. Touched, so that the next load takes another window
    // while a clean one is left.
    pub fn scratch(inout self, k: Word) -> Result[(), Word] {
        // E_IO rather than dropping a change the commit has not written.
        if self.w[k].dirty {
            return Err(E_IO);
        }
        self.make(k)?;
        // make has made window k, a page mapped writable, and a block is
        // the 3 * BLOCK_WORDS trytes from its first tryte.
        sys::clear(first_tryte(k), 3 * BLOCK_WORDS);
        self.put(k, NONE, false, false);
        self.touch(k);
        Ok(())
    }

    // Copy `n` words of slot `src`, from its word `at`, to the start of
    // scratch window `k`, which stays clean. E_IO if `src` is `k` or `k`
    // has a block: the copy would read what it writes, or dirty a block
    // behind the store's back; and if either window is not made, or the
    // words run past a block.
    pub fn copy_to_scratch(inout self, src: Word, at: Word, k: Word, n: Word) -> Result[(), Word] {
        // What the copy needs, checked here rather than trusted to the
        // caller (its scratch and find_value): a few compares, once a
        // spawn.
        if src == k || self.w[k].block != NONE || !self.made[k] || !self.made[src] {
            return Err(E_IO);
        }
        if n < 0 || at < 0 || n > BLOCK_WORDS || at > BLOCK_WORDS - n {
            return Err(E_IO);
        }
        // Both windows are made, so mapped and writable, and the words at
        // to at + n are within a block, as are 0 to n; src != k, so the
        // ranges cannot overlap.
        sys::copy(first_tryte(k), first_tryte(src) + 3 * at, 3 * n);
        Ok(())
    }
}

impl Store for Windows {
    fn load(inout self, b: Word) -> Result[Word, Word] {
        if let Some(k) = holding(self.w[..], b) {
            self.touch(k);
            return Ok(k);
        }
        let k = self.victim()?;
        self.read_into(b, k)?;
        Ok(k)
    }

    fn zeros(inout self, b: Word) -> Result[Word, Word] {
        let k = match holding(self.w[..], b) {
            Some(k) => k,
            None => self.victim()?,
        };
        // victim made window k, or holding found it holding a block, so
        // made; a block is the 3 * BLOCK_WORDS trytes from its first.
        sys::clear(first_tryte(k), 3 * BLOCK_WORDS);
        self.put(k, b, true, true);
        self.touch(k);
        Ok(k)
    }

    fn word(self, s: Word, i: Word) -> Word {
        sys::word(base(s), i)
    }

    fn find(self, s: Word, at: Word, k: [Word], strict: bool) -> Option[(Word, bool)] {
        Some(sys::find(base(s), s, self.w[s].id, at, k, strict))
    }

    fn verify_items(self, s: Word) -> Option[bool] {
        Some(sys::slot_verify(base(s), s, self.w[s].id))
    }

    fn item_added(inout self, s: Word, pos: Word, size: Word) {
        sys::slot_add(s, pos, size);
    }

    fn item_removed(inout self, s: Word, pos: Word, size: Word) {
        sys::slot_del(s, pos, size);
    }

    fn item_resized(inout self, s: Word, pos: Word, old: Word, new: Word) {
        sys::slot_resize(s, pos, old, new);
    }

    fn trytes(self, w: Word) -> [Tryte; 3] {
        sys::trytes(w)
    }

    fn sum_words(self, s: Word, n: Word, skip: Word) -> Word {
        sys::sum(base(s), n, skip)
    }

    fn set_word(inout self, s: Word, i: Word, w: Word) {
        sys::set_word(base(s), i, w);
        self.w[s].dirty = true;
    }

    fn move_words(inout self, s: Word, src: Word, to: Word, n: Word) {
        // Slot s is a made window holding a block, and tryfs keeps src + n
        // and to + n within BLOCK_WORDS (an item's move in its node);
        // tmove allows the overlap.
        let p = first_tryte(s);
        sys::copy(p + 3 * to, p + 3 * src, 3 * n);
        self.w[s].dirty = true;
    }

    fn copy_words(inout self, a: Word, src: Word, b: Word, to: Word, n: Word) {
        // The trait lets `a` be `b` with the ranges overlapping, which
        // tmove copies as through a temporary. Slots a and b are made
        // windows holding blocks, and tryfs keeps src + n and to + n
        // within BLOCK_WORDS.
        sys::copy(first_tryte(b) + 3 * to, first_tryte(a) + 3 * src, 3 * n);
        self.w[b].dirty = true;
    }

    fn copy_to(inout self, s: Word, to: Word) -> Result[Word, Word] {
        if let Some(other) = holding(self.w[..], to) {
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

    fn forget(inout self, b: Word) {
        if let Some(k) = holding(self.w[..], b) {
            self.w[k].block = NONE;
            self.w[k].dirty = false;
        }
    }

    fn checked(self, s: Word) -> bool {
        self.w[s].checked
    }

    fn set_checked(inout self, s: Word) {
        self.w[s].checked = true;
    }

    fn set_node(inout self, s: Word) {
        self.w[s].node = true;
    }

    fn set_seq(inout self, seq: Word) {
        self.seq = seq;
    }

    fn flush(inout self) -> Result[(), Word] {
        let mut result: Result[(), Word] = Ok(());
        for k in 0..NWIN {
            if self.w[k].dirty {
                if let Err(e) = self.write(k, false) {
                    result = Err(e);
                }
            }
        }
        result
    }

    fn discard(inout self) {
        for inout w in self.w[..] {
            if w.dirty {
                w.block = NONE;
                w.dirty = false;
            }
        }
    }
}

// A window of block `b`, last used at `used`, dirty or not.
fn at(b: Word, used: Word, dirty: bool) -> Win {
    let mut w = empty();
    w.block = b;
    w.used = used;
    w.dirty = dirty;
    w
}

#[test]
fn windows_sit_a_page_apart_from_v_block() {
    assert_eq(centre(0), V_BLOCK);
    assert_eq(centre(4) - centre(3), PAGE);
    // A block's words run from a tryte past the window's first tryte,
    // which is BLOCK_T0 from its centre.
    assert_eq(first_tryte(2), centre(2) + BLOCK_T0);
    assert_eq(base(2), first_tryte(2) + 1);
    // The last word of a block is the window's last.
    assert_eq(base(0) + 3 * (BLOCK_WORDS - 1) + 1, first_tryte(0) + PAGE - 1);
}

#[test]
fn the_clean_window_used_least_recently_goes_first() {
    let w = [at(7, 5, false), at(8, 2, true), at(9, 3, false), at(10, 3, false)];
    assert(least_used(w[..], false) == Some(2));
    // Every one dirty: the least used that is no superblock.
    let d = [at(0, 1, true), at(1, 2, true), at(12, 9, true), at(13, 4, true)];
    assert(least_used(d[..], false).is_none());
    assert(least_used(d[..], true) == Some(3));
    // A tie goes to the lowest window.
    let t = [at(5, 4, false), at(6, 4, false)];
    assert(least_used(t[..], false) == Some(0));
    // Only superblocks: none to write early.
    let s = [at(0, 1, true), at(1, 2, true)];
    assert(least_used(s[..], true).is_none());
}

#[test]
fn a_block_is_found_in_the_window_holding_it() {
    let w = [at(7, 5, false), at(NONE, 0, false), at(9, 3, true), at(NONE, 0, false)];
    assert(holding(w[..], 9) == Some(2));
    assert(holding(w[..], 8).is_none());
    // NONE is in every window that holds no block: the first is found.
    assert(holding(w[..], NONE) == Some(1));
}

#[test]
fn a_put_gives_a_residency_number_no_window_had() {
    let mut ws = Windows::new();
    ws.put(3, 40, false, false);
    ws.put(5, 41, true, true);
    let (a, b) = (ws.w[3].id, ws.w[5].id);
    assert(a != b);
    ws.put(3, 40, false, false);
    assert(ws.w[3].id != a);
    assert(ws.w[3].id != b);
    assert(ws.w[5].dirty);
    assert(!ws.w[5].node);
    ws.touch(5);
    ws.touch(3);
    assert(ws.w[3].used > ws.w[5].used);
}
