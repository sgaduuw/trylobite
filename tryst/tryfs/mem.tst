// crates/tryfs/src/mem.rs: the store the tests use, a whole disk in
// memory. The blocks change in place, so the disk is them, and a flush
// writes nothing (Fs::commit has sealed the nodes). For a power cut to
// come (`cut_after`) it also keeps a disk of its own, which gets each
// flushed block in the order a disk would, until the power goes.
//
// The Rust's store owns its blocks on the heap, which Tryst has not yet
// (stage 3). Here the disks are fixed static arrays, DISKS of them of up
// to MAX_BLOCKS blocks each (the largest carried test's disk), and a
// MemStore is a handle to one: `new` takes the next in turn, and the
// handle notes which turn it was, so that a store whose disk was taken
// again for a newer one stops at its next use (a word read aside, see
// `word`) rather than reading or changing another test's blocks. A test holds at most DISKS stores at once.
//
// The Rust's disk image file (`image`, `from_image`) is the host's byte
// form of a disk, little-endian i16s, which Tryst has no counterpart
// for (no binary). What the tests do with images is copy a disk,
// damage the copy, mount it and compare two: `image` here makes a store
// holding a copy of this one's blocks, and `same` compares two.

use layout::BLOCK_WORDS;
use layout::E_IO;
use layout::E_NOMEM;
use key::trytes;
use store::Store;

const W: Word = BLOCK_WORDS;
// Disks at once, and blocks on one.
pub const DISKS: Word = 4;
pub const MAX_BLOCKS: Word = 729;
// 3^9: a tryte's digits.
const DIGIT: Word = 19683;
// The largest Word: as many block writes as a cut can count.
pub const NO_CUT: Word = 3812798742493;

// Every disk's blocks, and each block as it was before this flush's
// first change to it (the Rust's `undo`).
static mut BLOCKS: [[[Word; W]; MAX_BLOCKS]; DISKS] = [[[0; W]; MAX_BLOCKS]; DISKS];
static mut UNDO: [[[Word; W]; MAX_BLOCKS]; DISKS] = [[[0; W]; MAX_BLOCKS]; DISKS];

// What a disk keeps beside its blocks. A flag is a Word, 0 or 1, so that
// the static stays zeros, reserved rather than stored (a `false` is -1).
#[derive(Copy, Clone)]
struct Disk {
    len: Word,
    // The turn of `new` that took it.
    turn: Word,
    // The blocks `UNDO` holds, `nkept` of them, in the order they were
    // kept: a discard restores just these, and a flush clears just their
    // marks. A flush finds the dirty blocks by walking `dirty` instead,
    // which gives ascending order without a sort, and a walk of at most
    // MAX_BLOCKS flags is cheap.
    kept: [Word; MAX_BLOCKS],
    nkept: Word,
    has_undo: [Word; MAX_BLOCKS],
    dirty: [Word; MAX_BLOCKS],
    checked: [Word; MAX_BLOCKS],
    // A block whose load fails with E_NOMEM, as the file server's does
    // when it has no page for the window the block needs (#305), when
    // `starving` is 1.
    starving: Word,
    starved: Word,
}

static mut DISK: [Disk; DISKS] = [Disk {
    len: 0,
    turn: 0,
    kept: [0; MAX_BLOCKS],
    nkept: 0,
    has_undo: [0; MAX_BLOCKS],
    dirty: [0; MAX_BLOCKS],
    checked: [0; MAX_BLOCKS],
    starving: 0,
    starved: 0,
}; DISKS];

// A power cut to come, on one disk at a time: the disk as the block
// writes since `cut_after` have left it, and how many of them it takes.
struct Cut {
    // The disk cut, plus one; 0 for none.
    owner: Word,
    // Block writes the disk takes in all; the next one is torn.
    budget: Word,
    // Words of that torn write that reach the disk.
    torn: Word,
    // Block writes the disk has taken.
    writes: Word,
    // Whether the power has gone, 0 or 1.
    off: Word,
}

static mut CUT: Cut = Cut { owner: 0, budget: 0, torn: 0, writes: 0, off: 0 };
static mut CUT_DISK: [[Word; W]; MAX_BLOCKS] = [[0; W]; MAX_BLOCKS];

// The next disk `new` takes, and the turns taken so far.
static mut NEXT: Word = 0;
static mut TURNS: Word = 0;

pub struct MemStore {
    d: Word,
    turn: Word,
}

// The word of three trytes, low first.
pub fn join(t: [Tryte; 3]) -> Word {
    t[0] as Word + DIGIT * (t[1] as Word + DIGIT * t[2] as Word)
}

impl MemStore {
    // A disk of `n` blocks of zeros.
    pub fn new(n: Word) -> MemStore {
        // SAFETY: the tests run on one hart, and only a MemStore reaches
        // these statics.
        let mut st = unsafe {
            let d = NEXT;
            NEXT = (NEXT + 1) % DISKS;
            TURNS += 1;
            DISK[d].turn = TURNS;
            MemStore { d: d, turn: TURNS }
        };
        st.renew(n);
        st
    }

    // Make this store's disk `n` blocks of zeros, nothing dirty: `new`
    // without taking another disk, for a test that makes a filesystem
    // afresh at every turn of a loop.
    pub fn renew(inout self, n: Word) {
        if n < 0 || n > MAX_BLOCKS {
            panic("tryfs: a MemStore holds 0 to MAX_BLOCKS blocks");
        }
        self.live();
        // SAFETY: as in `new`.
        unsafe {
            for b in 0..n {
                BLOCKS[self.d][b] = [0; W];
            }
        }
        self.reset(n);
    }

    // This store's disk `n` blocks long, its blocks as they are: nothing
    // kept, dirty, checked or starving, and no cut. What `renew` and
    // `assign` leave besides the blocks they write.
    fn reset(inout self, n: Word) {
        // SAFETY: as in `new`.
        unsafe {
            let d = self.d;
            let old = DISK[d].len;
            for b in 0..old.max(n) {
                DISK[d].has_undo[b] = 0;
                DISK[d].dirty[b] = 0;
                DISK[d].checked[b] = 0;
            }
            DISK[d].nkept = 0;
            DISK[d].len = n;
            DISK[d].starving = 0;
            if CUT.owner == d + 1 {
                CUT.owner = 0;
            }
        }
    }

    // A store of its own holding a copy of this one's blocks as they are
    // now, nothing dirty: the Rust's `MemStore::from_image(&st.image())`.
    pub fn image(self) -> MemStore {
        let n = self.len();
        let copy = MemStore::new(n);
        // SAFETY: as in `new`; `copy` took another disk than this one,
        // which `live` holds to.
        unsafe {
            self.live();
            for b in 0..n {
                BLOCKS[copy.d][b] = BLOCKS[self.d][b];
            }
        }
        copy
    }

    // Whether two stores hold the same blocks: the Rust's comparison of
    // two images.
    pub fn same(self, other: MemStore) -> bool {
        let n = self.len();
        if other.len() != n {
            return false;
        }
        // SAFETY: as in `new`.
        unsafe {
            self.live();
            other.live();
            for b in 0..n {
                for i in 0..W {
                    if BLOCKS[self.d][b][i] != BLOCKS[other.d][b][i] {
                        return false;
                    }
                }
            }
        }
        true
    }

    // Damage tryte `t` of block `b` as the Rust's tests damage an image
    // (tests.rs's `flip`): the low bit of its little-endian i16 flipped, a
    // bit the disk lost, which takes an even tryte one up and an odd one
    // one down. On the disk as it is, not a change of a call: nothing is
    // kept for a discard and nothing is dirty.
    pub fn flip_tryte(inout self, b: Word, t: Word) {
        // SAFETY: as in `new`.
        unsafe {
            self.live();
            let w = t / 3;
            let mut ts = trytes(BLOCKS[self.d][b][w]);
            let x = ts[t % 3] as Word;
            let y = if x % 2 == 0 { x + 1 } else { x - 1 };
            if y < -9841 {
                panic("tryfs: a flip past a tryte's range, which the Rust's image refuses");
            }
            ts[t % 3] = y as Tryte;
            BLOCKS[self.d][b][w] = join(ts);
        }
    }

    // Damage word `word` of block `b`: its low tryte flipped.
    pub fn flip(inout self, b: Word, word: Word) {
        self.flip_tryte(b, 3 * word);
    }

    // Make block `b` what it is in `other`, on the disk as it is: for a
    // test that puts an image's blocks back, as the Rust's copies a slice
    // of one image into another.
    pub fn take_block(inout self, b: Word, other: MemStore) {
        // SAFETY: as in `new`.
        unsafe {
            self.live();
            other.live();
            BLOCKS[self.d][b] = BLOCKS[other.d][b];
        }
    }

    // Tryte `t` of block `b`.
    pub fn tryte(self, b: Word, t: Word) -> Tryte {
        // SAFETY: as in `new`.
        unsafe {
            self.live();
            trytes(BLOCKS[self.d][b][t / 3])[t % 3]
        }
    }

    // Whether trytes `lo` to `hi` - 1 of block `b` are all `t`: what the
    // Rust's tests ask of `trytes(b)`, without a page of trytes copied out.
    pub fn all(self, b: Word, lo: Word, hi: Word, t: Tryte) -> bool {
        for i in lo..hi {
            if self.tryte(b, i) != t {
                return false;
            }
        }
        true
    }

    // Stop if this store's disk was taken again by a newer `new`.
    fn live(self) {
        // SAFETY: as in `new`.
        unsafe {
            if DISK[self.d].turn != self.turn {
                panic("tryfs: a MemStore whose disk a newer one took");
            }
        }
    }

    pub fn len(self) -> Word {
        // SAFETY: as in `new`.
        unsafe { DISK[self.d].len }
    }

    pub fn is_empty(self) -> bool {
        self.len() == 0
    }

    // Write trytes into the block in slot `s` from its first, the rest
    // left as it was.
    pub fn set_trytes(inout self, s: Word, ts: [Tryte]) {
        self.set_trytes_at(s, 0, ts);
    }

    // Write trytes into the block in slot `s` from its tryte `at`, the
    // rest left as it was: where a file's trytes are, in a data block or
    // inline in a leaf (Fs::write_at_begin), a word's three at a time.
    // The Rust checks each is within a tryte's range; a Tryte is.
    pub fn set_trytes_at(inout self, s: Word, at: Word, ts: [Tryte]) {
        self.keep(s);
        let mut k = 0;
        while k < ts.len() {
            let w = (at + k) / 3;
            let j = (at + k) % 3;
            let n = (3 - j).min(ts.len() - k);
            // SAFETY: as in `new`.
            unsafe {
                let mut old = trytes(BLOCKS[self.d][s][w]);
                for m in 0..n {
                    old[j + m] = ts[k + m];
                }
                BLOCKS[self.d][s][w] = join(old);
                DISK[self.d].dirty[s] = 1;
            }
            k += n;
        }
    }

    // Write `n` trytes `t` into the block in slot `s` from its tryte `at`,
    // the rest left as it was: set_trytes_at with every tryte the same,
    // as the Rust's tests write `&[t; n]`, without the slice.
    pub fn fill_trytes(inout self, s: Word, at: Word, n: Word, t: Tryte) {
        self.keep(s);
        let mut k = at;
        while k < at + n {
            let w = k / 3;
            // SAFETY: as in `new`.
            unsafe {
                let mut old = trytes(BLOCKS[self.d][s][w]);
                let mut j = k % 3;
                while j < 3 && k < at + n {
                    old[j] = t;
                    j += 1;
                    k += 1;
                }
                BLOCKS[self.d][s][w] = join(old);
                DISK[self.d].dirty[s] = 1;
            }
        }
    }

    // Make this store's disk a copy of `other`'s as it is now, nothing
    // dirty: `image`, onto a disk this store has already, for a test that
    // makes an image at every turn of a loop and would otherwise take
    // every disk in turn.
    pub fn assign(inout self, other: MemStore) {
        let n = other.len();
        // SAFETY: as in `new`.
        unsafe {
            self.live();
            other.live();
            if self.d == other.d {
                panic("tryfs: a MemStore assigned its own disk");
            }
            for b in 0..n {
                BLOCKS[self.d][b] = BLOCKS[other.d][b];
            }
        }
        self.reset(n);
    }

    // Forget that slot `s` was checked, as for a block read again from
    // the disk: what the file server's windows do, and a MemStore never.
    pub fn uncheck(inout self, s: Word) {
        self.live();
        // SAFETY: as in `new`.
        unsafe {
            DISK[self.d].checked[s] = 0;
        }
    }

    // Make the load of block `b` fail with E_NOMEM, until `feed`.
    pub fn starve(inout self, b: Word) {
        self.live();
        // SAFETY: as in `new`.
        unsafe {
            DISK[self.d].starving = 1;
            DISK[self.d].starved = b;
        }
    }

    pub fn feed(inout self) {
        self.live();
        // SAFETY: as in `new`.
        unsafe {
            DISK[self.d].starving = 0;
        }
    }

    // Lose power after `writes` more block writes: the one after writes
    // only its first `torn` words (0: none of it), and every flush from
    // then on fails, E_IO. NO_CUT writes is no cut, only a count. Called
    // with nothing dirty, as right after a mount. One store at a time is
    // cut: a cut of another takes it over.
    pub fn cut_after(inout self, writes: Word, torn: Word) {
        let n = self.len();
        // SAFETY: as in `new`.
        unsafe {
            self.live();
            for b in 0..n {
                if DISK[self.d].dirty[b] != 0 {
                    panic("tryfs: a cut starts with nothing dirty");
                }
            }
            if torn < 0 || torn > W {
                panic("tryfs: a torn write of more words than a block's");
            }
            for b in 0..n {
                CUT_DISK[b] = BLOCKS[self.d][b];
            }
            CUT = Cut { owner: self.d + 1, budget: writes, torn: torn, writes: 0, off: 0 };
        }
    }

    // The block writes that reached the disk since `cut_after`, a torn
    // one not counted.
    pub fn writes(self) -> Word {
        self.live();
        // SAFETY: as in `new`.
        unsafe {
            if CUT.owner == self.d + 1 { CUT.writes } else { 0 }
        }
    }

    // A store holding the disk as the writes since `cut_after` left it;
    // without a cut, `image`.
    pub fn disk_image(self) -> MemStore {
        self.live();
        if !self.is_cut() {
            return self.image();
        }
        let n = self.len();
        let copy = MemStore::new(n);
        // SAFETY: as in `new`.
        unsafe {
            for b in 0..n {
                BLOCKS[copy.d][b] = CUT_DISK[b];
            }
        }
        copy
    }

    // Make this store's disk what `other`'s disk_image would hold,
    // nothing dirty: disk_image onto a disk this store has already, for a
    // test that takes one at every turn of a loop.
    pub fn assign_disk_image(inout self, other: MemStore) {
        if !other.is_cut() {
            self.assign(other);
            return;
        }
        let n = other.len();
        // SAFETY: as in `new`.
        unsafe {
            self.live();
            other.live();
            if self.d == other.d {
                panic("tryfs: a MemStore assigned its own disk");
            }
            for b in 0..n {
                BLOCKS[self.d][b] = CUT_DISK[b];
            }
        }
        self.reset(n);
    }

    fn is_cut(self) -> bool {
        // SAFETY: as in `new`.
        unsafe { CUT.owner == self.d + 1 }
    }

    // Write block `s` to the cut disk, if the power holds: whether it
    // did.
    fn cut_write(self, s: Word) -> bool {
        // SAFETY: as in `new`.
        unsafe {
            if CUT.off != 0 {
                return false;
            }
            if CUT.writes == CUT.budget {
                for i in 0..CUT.torn {
                    CUT_DISK[s][i] = BLOCKS[self.d][s][i];
                }
                CUT.off = 1;
                return false;
            }
            CUT_DISK[s] = BLOCKS[self.d][s];
            CUT.writes += 1;
        }
        true
    }

    // Save how block `s` was before this flush's first change to it.
    // Every change to a block comes through here first, so this is where a
    // stale store stops before it writes.
    fn keep(inout self, s: Word) {
        self.live();
        // SAFETY: as in `new`.
        unsafe {
            if DISK[self.d].has_undo[s] == 0 {
                UNDO[self.d][s] = BLOCKS[self.d][s];
                DISK[self.d].has_undo[s] = 1;
                DISK[self.d].kept[DISK[self.d].nkept] = s;
                DISK[self.d].nkept += 1;
            }
        }
    }
}

impl Store for MemStore {
    fn load(inout self, b: Word) -> Result[Word, Word] {
        self.live();
        // SAFETY: as in `new`.
        unsafe {
            if DISK[self.d].starving != 0 && DISK[self.d].starved == b {
                return Err(E_NOMEM);
            }
            if b >= 0 && b < DISK[self.d].len { Ok(b) } else { Err(E_IO) }
        }
    }

    fn zeros(inout self, b: Word) -> Result[Word, Word] {
        let s = self.load(b)?;
        self.keep(s);
        // SAFETY: as in `new`.
        unsafe {
            BLOCKS[self.d][s] = [0; W];
            DISK[self.d].dirty[s] = 1;
            DISK[self.d].checked[s] = 1;
        }
        Ok(s)
    }

    // Not checked for a stale store, unlike every other call: it is the
    // hottest one (a check here costs about 40% more steps over the
    // tests). What that gives up: a slot loaded before a newer store took
    // the disk still reads that store's block, silently; only the stale
    // store's next write, load or flush stops.
    fn word(self, s: Word, i: Word) -> Word {
        // SAFETY: as in `new`.
        unsafe { BLOCKS[self.d][s][i] }
    }

    fn set_word(inout self, s: Word, i: Word, w: Word) {
        self.keep(s);
        // SAFETY: as in `new`.
        unsafe {
            BLOCKS[self.d][s][i] = w;
            DISK[self.d].dirty[s] = 1;
        }
    }

    fn copy_to(inout self, s: Word, to: Word) -> Result[Word, Word] {
        let t = self.load(to)?;
        self.keep(t);
        // SAFETY: as in `new`.
        unsafe {
            BLOCKS[self.d][t] = BLOCKS[self.d][s];
            DISK[self.d].dirty[t] = 1;
            DISK[self.d].checked[t] = 1;
        }
        Ok(t)
    }

    fn forget(inout self, b: Word) {
        self.live();
        // SAFETY: as in `new`.
        unsafe {
            if b >= 0 && b < DISK[self.d].len {
                DISK[self.d].dirty[b] = 0;
            }
        }
    }

    fn checked(self, s: Word) -> bool {
        // SAFETY: as in `new`.
        unsafe { DISK[self.d].checked[s] != 0 }
    }

    fn set_checked(inout self, s: Word) {
        self.live();
        // SAFETY: as in `new`.
        unsafe {
            DISK[self.d].checked[s] = 1;
        }
    }

    // Nothing is written before a flush, so no node is sealed here.
    fn set_node(inout self, _s: Word) {}

    fn set_seq(inout self, _seq: Word) {}

    fn flush(inout self) -> Result[(), Word] {
        self.live();
        let cut = self.is_cut();
        let n = self.len();
        // SAFETY: as in `new`.
        unsafe {
            if cut && CUT.off != 0 {
                return Err(E_IO);
            }
            // Every dirty block is clean from here, as the Rust's flush
            // has them, written in ascending order, so that a power cut
            // after k writes is one disk, the same each run. Which order is
            // the caller's to choose: Fs::commit flushes the tree, then
            // the superblock on its own.
            let mut refused = false;
            for s in 0..n {
                if DISK[self.d].dirty[s] != 0 {
                    DISK[self.d].dirty[s] = 0;
                    if cut && !refused && !self.cut_write(s) {
                        refused = true;
                    }
                }
            }
            if refused {
                return Err(E_IO); // the undo stays, for discard
            }
            for k in 0..DISK[self.d].nkept {
                DISK[self.d].has_undo[DISK[self.d].kept[k]] = 0;
            }
            DISK[self.d].nkept = 0;
        }
        Ok(())
    }

    fn discard(inout self) {
        self.live();
        // SAFETY: as in `new`.
        unsafe {
            for k in 0..DISK[self.d].nkept {
                let s = DISK[self.d].kept[k];
                if DISK[self.d].has_undo[s] != 0 {
                    BLOCKS[self.d][s] = UNDO[self.d][s];
                    DISK[self.d].has_undo[s] = 0;
                }
                DISK[self.d].checked[s] = 0;
                DISK[self.d].dirty[s] = 0;
            }
            DISK[self.d].nkept = 0;
        }
    }
}
