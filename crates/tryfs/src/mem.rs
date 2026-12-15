//! The host's store: a whole disk image in memory, as the disk tool and
//! the tests use it. A disk image file is detrytus' (docs/platform.md):
//! each tryte a little-endian i16, PAGE of them to a block.
//!
//! The blocks change in place, so the disk is them, and a flush writes
//! nothing (Fs::commit has sealed the nodes). For the power-cut tests
//! ([`MemStore::cut_after`]) it also keeps a disk of its own, which gets
//! each flushed block in the order a disk would, until the power goes.

use std::vec::Vec;

use trynum::Word;

use crate::layout::*;
use crate::consts::E_IO;
use crate::store::{Slot, Store};
use crate::Result;

const W: usize = BLOCK_WORDS as usize;
const DIGIT: i64 = 19683; // 3^9

pub struct MemStore {
    blocks: Vec<Vec<Word>>,
    /// Each block changed since the last flush, as it was before.
    undo: Vec<Option<Vec<Word>>>,
    /// The blocks `undo` holds, so that a flush or a discard need not
    /// walk the disk. Every change keeps its block first, so the dirty
    /// blocks are among them.
    kept: Vec<usize>,
    dirty: Vec<bool>,
    checked: Vec<bool>,
    cut: Option<Cut>,
    /// A block whose load fails with E_NOMEM, as the file server's does
    /// when it has no page for the window the block needs (#305).
    #[cfg(test)]
    pub(crate) starved: Option<Word>,
}

/// A power cut to come: the disk as the block writes since
/// [`MemStore::cut_after`] have left it, and how many of them it takes.
struct Cut {
    disk: Vec<Vec<Word>>,
    /// Block writes the disk takes in all; the next one is torn.
    budget: usize,
    /// Words of that torn write that reach the disk.
    torn: usize,
    /// Block writes the disk has taken.
    writes: usize,
    /// Whether the power has gone.
    off: bool,
}

impl Cut {
    /// Write `block` over disk block `s`, if the power holds: whether it
    /// did.
    fn write(&mut self, s: usize, block: &[Word]) -> bool {
        if self.off {
            return false;
        }
        if self.writes == self.budget {
            self.disk[s][..self.torn].copy_from_slice(&block[..self.torn]);
            self.off = true;
            return false;
        }
        self.disk[s].copy_from_slice(block);
        self.writes += 1;
        true
    }
}

/// The disk image file of `blocks`.
fn image_of(blocks: &[Vec<Word>]) -> Vec<u8> {
    let mut out = Vec::with_capacity(blocks.len() * W * 6);
    for block in blocks {
        for &w in block {
            for t in split(w.to_i64()) {
                out.extend_from_slice(&(t as i16).to_le_bytes());
            }
        }
    }
    out
}

/// A balanced digit of base 3^9 and what is left above it.
fn digit(w: i64) -> (i64, i64) {
    let mut d = w.rem_euclid(DIGIT);
    if d > DIGIT / 2 {
        d -= DIGIT;
    }
    (d, (w - d) / DIGIT)
}

/// A word's three trytes, low first.
pub fn split(w: i64) -> [i64; 3] {
    let (t0, rest) = digit(w);
    let (t1, rest) = digit(rest);
    [t0, t1, rest]
}

/// The word of three trytes, low first.
pub fn join(t: [i64; 3]) -> i64 {
    t[0] + DIGIT * (t[1] + DIGIT * t[2])
}

impl MemStore {
    /// A disk of `n` blocks of zeros.
    pub fn new(n: usize) -> MemStore {
        MemStore::from_blocks(std::vec![std::vec![Word::ZERO; W]; n])
    }

    fn from_blocks(blocks: Vec<Vec<Word>>) -> MemStore {
        let n = blocks.len();
        MemStore {
            blocks,
            undo: std::vec![None; n],
            kept: Vec::new(),
            dirty: std::vec![false; n],
            checked: std::vec![false; n],
            cut: None,
            #[cfg(test)]
            starved: None,
        }
    }

    /// A disk image file's blocks; a last part block is padded with zeros.
    /// E_IO if the file holds a tryte outside ±9,841, which no disk holds:
    /// joined, it could make a number outside a word.
    pub fn from_image(data: &[u8]) -> crate::Result<MemStore> {
        let trytes: Vec<i64> = data.chunks_exact(2).map(|c| i16::from_le_bytes([c[0], c[1]]) as i64).collect();
        if trytes.iter().any(|t| t.abs() > DIGIT / 2) {
            return Err(E_IO);
        }
        let n = trytes.len().div_ceil(3 * W);
        let mut blocks = std::vec![std::vec![Word::ZERO; W]; n];
        for (i, t) in trytes.chunks(3).enumerate() {
            let get = |k: usize| t.get(k).copied().unwrap_or(0);
            blocks[i / W][i % W] = Word::new(join([get(0), get(1), get(2)]));
        }
        Ok(MemStore::from_blocks(blocks))
    }

    /// The disk image file of these blocks.
    pub fn image(&self) -> Vec<u8> {
        image_of(&self.blocks)
    }

    /// Lose power after `writes` more block writes: the one after writes
    /// only its first `torn` words (0: none of it), and every flush from
    /// then on fails, E_IO. `usize::MAX` writes is no cut, only a count.
    /// Called with nothing dirty, as right after a mount.
    pub fn cut_after(&mut self, writes: usize, torn: usize) {
        assert!(!self.dirty.contains(&true), "a cut starts with nothing dirty");
        assert!(torn <= W, "a torn write of {torn} words, in a block of {W}");
        self.cut = Some(Cut { disk: self.blocks.clone(), budget: writes, torn, writes: 0, off: false });
    }

    /// The block writes that reached the disk since [`MemStore::cut_after`],
    /// a torn one not counted.
    pub fn writes(&self) -> usize {
        self.cut.as_ref().map_or(0, |c| c.writes)
    }

    /// The disk image file of the disk as the writes since
    /// [`MemStore::cut_after`] left it; without a cut, [`MemStore::image`].
    pub fn disk_image(&self) -> Vec<u8> {
        match &self.cut {
            Some(c) => image_of(&c.disk),
            None => self.image(),
        }
    }

    pub fn len(&self) -> usize {
        self.blocks.len()
    }

    pub fn is_empty(&self) -> bool {
        self.blocks.is_empty()
    }

    /// Block `b`'s trytes, PAGE of them.
    pub fn trytes(&self, b: i64) -> Vec<i64> {
        self.blocks[b as usize].iter().flat_map(|&w| split(w.to_i64())).collect()
    }

    /// Write trytes into the block in slot `s` from its first, the rest
    /// left as it was.
    pub fn set_trytes(&mut self, s: Slot, trytes: &[i64]) {
        self.set_trytes_at(s, 0, trytes);
    }

    /// Write trytes into the block in slot `s` from its tryte `at`, the
    /// rest left as it was: where a file's trytes are, in a data block or
    /// inline in a leaf (Fs::write_at), a word's three at a time. Each
    /// tryte is within ±9,841, or this aborts: the caller checks what it
    /// reads from a file.
    pub fn set_trytes_at(&mut self, s: Slot, at: usize, trytes: &[i64]) {
        self.keep(s);
        let block = &mut self.blocks[s];
        let mut k = 0;
        while k < trytes.len() {
            let (w, j) = ((at + k) / 3, (at + k) % 3);
            let n = (3 - j).min(trytes.len() - k);
            let mut old = split(block[w].to_i64());
            old[j..j + n].copy_from_slice(&trytes[k..k + n]);
            assert!(old.iter().all(|t| t.abs() <= DIGIT / 2), "a tryte outside ±9,841");
            block[w] = Word::new(join(old));
            k += n;
        }
        self.dirty[s] = true;
    }

    /// Forget that slot `s` was checked, as for a block read again from
    /// the disk: what the file server's windows do, and a MemStore never.
    #[cfg(test)]
    pub(crate) fn uncheck(&mut self, s: Slot) {
        self.checked[s] = false;
    }

    /// Save how block `s` was before this flush's first change to it.
    fn keep(&mut self, s: usize) {
        if self.undo[s].is_none() {
            self.undo[s] = Some(self.blocks[s].clone());
            self.kept.push(s);
        }
    }
}

impl Store for MemStore {
    fn load(&mut self, b: Word) -> Result<Slot> {
        #[cfg(test)]
        if self.starved == Some(b) {
            return Err(crate::consts::E_NOMEM);
        }
        match b.to_usize() {
            Some(s) if s < self.blocks.len() => Ok(s),
            _ => Err(E_IO),
        }
    }

    fn zero(&mut self, b: Word) -> Result<Slot> {
        let s = self.load(b)?;
        self.keep(s);
        self.blocks[s].iter_mut().for_each(|w| *w = Word::ZERO);
        self.dirty[s] = true;
        self.checked[s] = true;
        Ok(s)
    }

    fn word(&self, s: Slot, i: usize) -> Word {
        self.blocks[s][i]
    }

    fn set_word(&mut self, s: Slot, i: usize, w: Word) {
        self.keep(s);
        self.blocks[s][i] = w;
        self.dirty[s] = true;
    }

    fn copy_to(&mut self, s: Slot, to: Word) -> Result<Slot> {
        let t = self.load(to)?;
        self.keep(t);
        self.blocks[t] = self.blocks[s].clone();
        self.dirty[t] = true;
        self.checked[t] = true;
        Ok(t)
    }

    fn forget(&mut self, b: Word) {
        if let Some(d) = b.to_usize().and_then(|b| self.dirty.get_mut(b)) {
            *d = false;
        }
    }

    fn checked(&self, s: Slot) -> bool {
        self.checked[s]
    }

    fn set_checked(&mut self, s: Slot) {
        self.checked[s] = true;
    }

    // Nothing is written before a flush, so no node is sealed here.
    fn set_node(&mut self, _s: Slot) {}

    fn set_seq(&mut self, _seq: Word) {}

    fn flush(&mut self) -> Result<()> {
        if self.cut.as_ref().is_some_and(|c| c.off) {
            return Err(E_IO);
        }
        let mut dirty: Vec<usize> = self.kept.iter().copied().filter(|&s| self.dirty[s]).collect();
        dirty.iter().for_each(|&s| self.dirty[s] = false);
        // In ascending order, so that a power cut after k writes is one
        // disk, the same each run. Which order is the caller's to choose:
        // Fs::commit flushes the tree, then the superblock on its own.
        dirty.sort();
        if let Some(cut) = &mut self.cut {
            for &s in &dirty {
                if !cut.write(s, &self.blocks[s]) {
                    return Err(E_IO); // the undo stays, for discard
                }
            }
        }
        for s in self.kept.drain(..) {
            self.undo[s] = None;
        }
        Ok(())
    }

    fn discard(&mut self) {
        for s in self.kept.drain(..) {
            if let Some(old) = self.undo[s].take() {
                self.blocks[s] = old;
            }
            self.checked[s] = false;
            self.dirty[s] = false;
        }
    }
}
