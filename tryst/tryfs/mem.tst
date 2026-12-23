// crates/tryfs/src/mem.rs: the store the tests use, a whole disk in
// memory. The blocks change in place, so the disk is them, and a flush
// writes nothing (Fs::commit has sealed the nodes). For a power cut to
// come (`cut_after`) it also keeps a disk of its own, which gets each
// flushed block in the order a disk would, until the power goes.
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
// 3^9: a tryte's digits.
const DIGIT: Word = 19683;
// The largest Word: as many block writes as a cut can count.
pub const NO_CUT: Word = 3812798742493;

pub struct MemStore {
    // Each block on its own, so that a disk of any size grows without
    // moving its blocks.
    blocks: Vec[Box[[Word; W]]],
    // Each block changed since the last flush, as it was before.
    undo: Vec[Option[Box[[Word; W]]]],
    // The blocks `undo` holds, so that a flush or a discard need not walk
    // the disk. Every change keeps its block first, so the dirty blocks
    // are among them.
    kept: Vec[Word],
    dirty: Vec[bool],
    checked: Vec[bool],
    cut: Option[Cut],
    // A block whose load fails with E_NOMEM, as the file server's does
    // when it has no page for the window the block needs (#305).
    starved: Option[Word],
}

// A power cut to come: the disk as the block writes since `cut_after`
// have left it, and how many of them it takes.
struct Cut {
    disk: Vec[Box[[Word; W]]],
    // Block writes the disk takes in all; the next one is torn.
    budget: Word,
    // Words of that torn write that reach the disk.
    torn: Word,
    // Block writes the disk has taken.
    writes: Word,
    // Whether the power has gone.
    off: bool,
}

impl Cut {
    // Write `block` over disk block `s`, if the power holds: whether it
    // did.
    fn put(inout self, s: Word, block: [Word; W]) -> bool {
        if self.off {
            return false;
        }
        if self.writes == self.budget {
            for i in 0..self.torn {
                (*self.disk[s])[i] = block[i];
            }
            self.off = true;
            return false;
        }
        *self.disk[s] = block;
        self.writes += 1;
        true
    }
}

// The word of three trytes, low first.
pub fn join(t: [Tryte; 3]) -> Word {
    t[0] as Word + DIGIT * (t[1] as Word + DIGIT * t[2] as Word)
}

// A copy of a disk's blocks.
fn copy_of(blocks: [Box[[Word; W]]]) -> Vec[Box[[Word; W]]] {
    let mut out: Vec[Box[[Word; W]]] = Vec::new();
    for b in 0..blocks.len() {
        out.push(Box::new(*blocks[b]));
    }
    out
}

impl MemStore {
    // A disk of `n` blocks of zeros.
    pub fn new(n: Word) -> MemStore {
        let mut blocks: Vec[Box[[Word; W]]] = Vec::new();
        for _ in 0..n {
            blocks.push(Box::new([0; W]));
        }
        MemStore::of(blocks)
    }

    fn of(sink blocks: Vec[Box[[Word; W]]]) -> MemStore {
        let mut undo: Vec[Option[Box[[Word; W]]]] = Vec::new();
        let mut dirty: Vec[bool] = Vec::new();
        let mut checked: Vec[bool] = Vec::new();
        for _ in 0..blocks.len() {
            undo.push(None);
            dirty.push(false);
            checked.push(false);
        }
        MemStore {
            blocks: blocks,
            undo: undo,
            kept: Vec::new(),
            dirty: dirty,
            checked: checked,
            cut: None,
            starved: None,
        }
    }

    // Make this store a new one of `n` blocks of zeros.
    pub fn renew(inout self, n: Word) {
        self = MemStore::new(n);
    }

    // A store of its own holding a copy of this one's blocks as they are
    // now, nothing dirty: the Rust's `MemStore::from_image(&st.image())`.
    pub fn image(self) -> MemStore {
        MemStore::of(copy_of(self.blocks[..]))
    }

    // Whether two stores hold the same blocks: the Rust's comparison of
    // two images.
    pub fn same(self, other: MemStore) -> bool {
        if other.len() != self.len() {
            return false;
        }
        for b in 0..self.len() {
            if !(*self.blocks[b])[..].same((*other.blocks[b])[..]) {
                return false;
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
        let w = t / 3;
        let mut ts = trytes((*self.blocks[b])[w]);
        let x = ts[t % 3] as Word;
        let y = if x % 2 == 0 { x + 1 } else { x - 1 };
        if y < -9841 {
            panic("tryfs: a flip past a tryte's range, which the Rust's image refuses");
        }
        ts[t % 3] = y as Tryte;
        (*self.blocks[b])[w] = join(ts);
    }

    // Damage word `word` of block `b`: its low tryte flipped.
    pub fn flip(inout self, b: Word, word: Word) {
        self.flip_tryte(b, 3 * word);
    }

    // Make block `b` what it is in `other`, on the disk as it is: for a
    // test that puts an image's blocks back, as the Rust's copies a slice
    // of one image into another.
    pub fn take_block(inout self, b: Word, other: MemStore) {
        *self.blocks[b] = *other.blocks[b];
    }

    // Tryte `t` of block `b`.
    pub fn tryte(self, b: Word, t: Word) -> Tryte {
        trytes((*self.blocks[b])[t / 3])[t % 3]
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

    pub fn len(self) -> Word {
        self.blocks.len()
    }

    pub fn is_empty(self) -> bool {
        self.blocks.is_empty()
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
            let mut old = trytes((*self.blocks[s])[w]);
            for m in 0..n {
                old[j + m] = ts[k + m];
            }
            (*self.blocks[s])[w] = join(old);
            k += n;
        }
        self.dirty[s] = true;
    }

    // Write `n` trytes `t` into the block in slot `s` from its tryte `at`,
    // the rest left as it was: set_trytes_at with every tryte the same,
    // as the Rust's tests write `&[t; n]`, without the slice.
    pub fn fill_trytes(inout self, s: Word, at: Word, n: Word, t: Tryte) {
        self.keep(s);
        let mut k = at;
        while k < at + n {
            let w = k / 3;
            let mut old = trytes((*self.blocks[s])[w]);
            let mut j = k % 3;
            while j < 3 && k < at + n {
                old[j] = t;
                j += 1;
                k += 1;
            }
            (*self.blocks[s])[w] = join(old);
        }
        self.dirty[s] = true;
    }

    // Make this store `other`'s image.
    pub fn assign(inout self, other: MemStore) {
        self = other.image();
    }

    // Forget that slot `s` was checked, as for a block read again from
    // the disk: what the file server's windows do, and a MemStore never.
    pub fn uncheck(inout self, s: Word) {
        self.checked[s] = false;
    }

    // Make the load of block `b` fail with E_NOMEM, until `feed`.
    pub fn starve(inout self, b: Word) {
        self.starved = Some(b);
    }

    pub fn feed(inout self) {
        self.starved = None;
    }

    // Lose power after `writes` more block writes: the one after writes
    // only its first `torn` words (0: none of it), and every flush from
    // then on fails, E_IO. NO_CUT writes is no cut, only a count. Called
    // with nothing dirty, as right after a mount.
    pub fn cut_after(inout self, writes: Word, torn: Word) {
        for b in 0..self.len() {
            if self.dirty[b] {
                panic("tryfs: a cut starts with nothing dirty");
            }
        }
        if torn < 0 || torn > W {
            panic("tryfs: a torn write of more words than a block's");
        }
        let disk = copy_of(self.blocks[..]);
        self.cut = Some(Cut { disk: disk, budget: writes, torn: torn, writes: 0, off: false });
    }

    // The block writes that reached the disk since `cut_after`, a torn
    // one not counted.
    pub fn writes(self) -> Word {
        match self.cut {
            Some(c) => c.writes,
            None => 0,
        }
    }

    // A store holding the disk as the writes since `cut_after` left it;
    // without a cut, `image`.
    pub fn disk_image(self) -> MemStore {
        match self.cut {
            Some(c) => MemStore::of(copy_of(c.disk[..])),
            None => self.image(),
        }
    }

    // Make this store `other`'s disk_image.
    pub fn assign_disk_image(inout self, other: MemStore) {
        self = other.disk_image();
    }

    // Save how block `s` was before this flush's first change to it.
    fn keep(inout self, s: Word) {
        if self.undo[s].is_none() {
            self.undo[s] = Some(Box::new(*self.blocks[s]));
            self.kept.push(s);
        }
    }
}

impl Store for MemStore {
    fn load(inout self, b: Word) -> Result[Word, Word] {
        if self.starved == Some(b) {
            return Err(E_NOMEM);
        }
        if b >= 0 && b < self.len() { Ok(b) } else { Err(E_IO) }
    }

    fn zeros(inout self, b: Word) -> Result[Word, Word] {
        let s = self.load(b)?;
        self.keep(s);
        *self.blocks[s] = [0; W];
        self.dirty[s] = true;
        self.checked[s] = true;
        Ok(s)
    }

    fn word(self, s: Word, i: Word) -> Word {
        (*self.blocks[s])[i]
    }

    fn set_word(inout self, s: Word, i: Word, w: Word) {
        self.keep(s);
        (*self.blocks[s])[i] = w;
        self.dirty[s] = true;
    }

    fn copy_to(inout self, s: Word, to: Word) -> Result[Word, Word] {
        let t = self.load(to)?;
        self.keep(t);
        *self.blocks[t] = *self.blocks[s];
        self.dirty[t] = true;
        self.checked[t] = true;
        Ok(t)
    }

    fn forget(inout self, b: Word) {
        if b >= 0 && b < self.len() {
            self.dirty[b] = false;
        }
    }

    fn checked(self, s: Word) -> bool {
        self.checked[s]
    }

    fn set_checked(inout self, s: Word) {
        self.checked[s] = true;
    }

    // Nothing is written before a flush, so no node is sealed here.
    fn set_node(inout self, _s: Word) {}

    fn set_seq(inout self, _seq: Word) {}

    fn flush(inout self) -> Result[(), Word] {
        if let Some(c) = self.cut {
            if c.off {
                return Err(E_IO);
            }
        }
        // Every dirty block is clean from here, as the Rust's flush has
        // them, written in ascending order, so that a power cut after k
        // writes is one disk, the same each run. Which order is the
        // caller's to choose: Fs::commit flushes the tree, then the
        // superblock on its own.
        self.kept[..].sort_by(fn(a, b) a <=> b);
        let mut held = true;
        for k in 0..self.kept.len() {
            let s = self.kept[k];
            if self.dirty[s] {
                self.dirty[s] = false;
                if let Some(c) = self.cut {
                    held = held && c.put(s, *self.blocks[s]);
                }
            }
        }
        if !held {
            return Err(E_IO); // the undo stays, for discard
        }
        for k in 0..self.kept.len() {
            self.undo[self.kept[k]] = None;
        }
        self.kept.truncate(0);
        Ok(())
    }

    fn discard(inout self) {
        while let Some(s) = self.kept.pop() {
            if let Some(old) = self.undo[s].take() {
                self.blocks[s] = old;
            }
            self.checked[s] = false;
            self.dirty[s] = false;
        }
    }
}
