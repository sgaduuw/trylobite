//! File data: every write of a committed block goes to a fresh one, and
//! each block's sum is recorded in its extent.

use trynum::Word;

use std::cell::Cell;
use std::vec::Vec;

use crate::extent::Extent;
use crate::fs::Fs;
use crate::inline::Span;
use crate::key::Key;
use crate::consts::*;
use crate::mem::{join, split, MemStore};
use crate::store::{Slot, Store};
use crate::tests::{cps, new, ok, remount, w, PAGE_LEN};
use crate::tree::Item;
use crate::Result;

/// Write `trytes` into the block in slot `s` from its tryte `at`, the
/// rest of it left as it was.
fn set_at(st: &mut MemStore, s: Slot, at: usize, trytes: &[i64]) {
    for (k, &t) in trytes.iter().enumerate() {
        let (w, j) = ((at + k) / 3, (at + k) % 3);
        let mut ts = split(st.word(s, w).to_i64());
        ts[j] = t;
        st.set_word(s, w, Word::new(join(ts)));
    }
}

/// Write `trytes` into file block `fb` of inode `ino` from its first
/// tryte, the rest of the block kept, as the host tool writes a file: a
/// whole block when they fill it. The disk block it went to.
pub(crate) fn put(fs: &mut Fs<MemStore>, ino: i64, fb: i64, trytes: &[i64]) -> Result<Word> {
    fs.write_block(w(ino), w(fb), trytes.len() == PAGE_LEN, |st, s| {
        st.set_trytes(s, trytes);
        Ok(())
    })
}

/// Inode `ino`'s extents in file order: each one's first file block and
/// the extent.
pub(crate) fn extents(fs: &mut Fs<MemStore>, ino: i64) -> Vec<(i64, Extent)> {
    let mut out = Vec::new();
    let mut it = Item::new();
    let mut k = Key::extent(trynum::Word::new(ino), trynum::Word::new(-1));
    while fs.seek(&k, true, &mut it).unwrap() && it.key.ino().to_i64() == ino && it.key.kind() == K_EXTENT {
        let e = Extent::from_value(it.value()).expect("a sound extent");
        out.push((e.first(it.key.w[2]).to_i64(), e));
        k = it.key;
    }
    out
}

/// A new file `name` of `blocks` blocks, block `fb` all trytes `fb + 1`,
/// uncommitted: its inode.
fn file(fs: &mut Fs<MemStore>, name: &str, blocks: i64) -> i64 {
    let ino = fs.create(ROOT_INO, &cps(name), T_FILE, MODE_FILE).unwrap().ino;
    for fb in 0..blocks {
        put(fs, ino.to_i64(), fb, &[fb + 1; PAGE_LEN]).unwrap();
    }
    let mut node = fs.iget(ino).unwrap();
    node.size = w(blocks) * PAGE;
    fs.iput(&node).unwrap();
    ino.to_i64()
}

/// The sum of disk block `b`, worked out here over every word.
fn sum_of(fs: &mut Fs<MemStore>, b: i64) -> i64 {
    let s = fs.store.load(Word::new(b)).unwrap();
    (0..BLOCK_WORDS as usize).fold(Word::ZERO, |sum, i| crate::sum::step(sum, fs.store.word(s, i))).to_i64()
}

#[test]
fn a_written_block_carries_its_sum() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let b = fs.bmap(w(f), w(0)).unwrap();
    let s = fs.store.load(b).unwrap();
    let sum = fs.data_sum(s);
    assert_eq!(sum, w(sum_of(&mut fs, b.to_i64())), "data_sum counts every word");
    assert_ne!(sum, Word::ZERO, "precondition: a block of 1s does not sum to 0");
    assert_eq!(extents(&mut fs, f)[0].1.sums[0].to_i64(), sum.to_i64());
    ok(&mut fs);
}

/// A block the store has no room for, as the file server has no page
/// for its window, fails the read with E_NOMEM, which the file server
/// answers and httpd turns into a 503 (#305), not E_IO; and leaves
/// nothing behind, so that it reads once there is room.
#[test]
fn a_block_the_store_has_no_room_for_fails_its_read_with_e_nomem() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let b = fs.bmap(w(f), w(0)).unwrap();
    fs.store.starved = Some(b);
    assert!(matches!(fs.read_at(w(f), w(0)), Err(E_NOMEM)));
    fs.store.starved = None;
    assert!(matches!(fs.read_at(w(f), w(0)), Ok(Span::At(_, 0))));
    ok(&mut fs);
}

#[test]
fn an_overwrite_goes_to_a_fresh_block_and_frees_the_old() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let old = fs.bmap(w(f), w(0)).unwrap();
    put(&mut fs, f, 0, &[2; PAGE_LEN]).unwrap();
    fs.commit().unwrap();
    let new = fs.bmap(w(f), w(0)).unwrap();
    assert_ne!(new, old, "the committed block is not written over");
    assert_eq!(fs.store.trytes(old.to_i64()), [1; PAGE_LEN], "the old block keeps the old data");
    assert_eq!(fs.store.trytes(new.to_i64()), [2; PAGE_LEN]);
    assert!(fs.is_held(old) && fs.in_use(old), "the older superblock's tree still has the old block");
    fs.create(ROOT_INO, &cps("g"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert!(!fs.in_use(old), "free once no superblock names a tree that has it");
    ok(&mut fs);
}

#[test]
fn a_block_written_twice_in_one_call_stays_where_it_is() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let old = fs.bmap(w(f), w(0)).unwrap();
    let first = put(&mut fs, f, 0, &[2; PAGE_LEN]).unwrap();
    let second = put(&mut fs, f, 0, &[3; PAGE_LEN]).unwrap();
    assert_ne!(first, old, "precondition: the first write copies");
    assert_eq!(second, first, "a block of this call is written in place");
    fs.commit().unwrap();
    assert_eq!(fs.store.trytes(second.to_i64()), [3; PAGE_LEN]);
    assert_eq!(extents(&mut fs, f)[0].1.sums[0].to_i64(), sum_of(&mut fs, second.to_i64()), "the sum is the last write's");
    ok(&mut fs);
}

#[test]
fn a_partial_write_keeps_the_rest_of_the_block() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let b = fs
        .write_block(w(f), w(0), false, |st, s| {
            set_at(st, s, 100, &[2; 10]);
            Ok(())
        })
        .unwrap();
    fs.commit().unwrap();
    let t = fs.store.trytes(b.to_i64());
    assert!(t[..100].iter().all(|&x| x == 1));
    assert!(t[100..110].iter().all(|&x| x == 2));
    assert!(t[110..].iter().all(|&x| x == 1));
    assert_eq!(extents(&mut fs, f)[0].1.sums[0].to_i64(), sum_of(&mut fs, b.to_i64()));
    ok(&mut fs);
}

#[test]
fn a_file_rewritten_from_the_start_lies_in_one_run() {
    let mut fs = new(200);
    let f = file(&mut fs, "f", 30);
    fs.commit().unwrap();
    let was: Vec<Word> = (0..30).map(|fb| fs.bmap(w(f), w(fb)).unwrap()).collect();
    for fb in 0..30 {
        put(&mut fs, f, fb, &[-1; PAGE_LEN]).unwrap();
        fs.commit().unwrap();
    }
    let first = fs.bmap(w(f), w(0)).unwrap();
    for fb in 0..30 {
        let b = fs.bmap(w(f), w(fb)).unwrap();
        assert_ne!(b, was[fb as usize], "file block {fb} moved");
        assert_eq!(b, first + w(fb), "file block {fb} follows the one before it");
    }
    assert_eq!(extents(&mut fs, f).len(), (30 + EXT_MAX - 1) / EXT_MAX);
    ok(&mut fs);
}

#[test]
fn a_split_keeps_each_pieces_birth_and_sums() {
    let mut fs = new(60);
    let c = fs.this_commit();
    let f = file(&mut fs, "f", 5);
    fs.commit().unwrap();
    assert_eq!(fs.this_commit(), c + w(1));
    put(&mut fs, f, 2, &[9; PAGE_LEN]).unwrap();
    fs.commit().unwrap();
    let got = extents(&mut fs, f);
    let shape: Vec<(i64, i64, Word)> = got.iter().map(|(first, e)| (*first, e.len.to_i64(), e.birth)).collect();
    assert_eq!(shape, [(0, 2, c), (2, 1, c + w(1)), (3, 2, c)]);
    for (first, e) in got {
        for i in 0..e.len.to_i64() {
            let b = e.start.to_i64() + i;
            assert_eq!(e.sums[i as usize].to_i64(), sum_of(&mut fs, b), "file block {}", first + i);
            assert_eq!(fs.bmap(w(f), w(first + i)).unwrap(), w(b));
        }
    }
    let after = fs.bmap(w(f), w(3)).unwrap();
    assert!(fs.store.trytes(after.to_i64()).iter().all(|&t| t == 4), "the piece after keeps its data");
    ok(&mut fs);
}

#[test]
fn a_partial_write_over_damaged_data_fails_and_changes_nothing() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let b = fs.bmap(w(f), w(0)).unwrap();
    let mut image = fs.store.image();
    crate::tests::flip(&mut image, index(b), 5);
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap(); // a mount reads no data
    let written = fs.write_block(w(f), w(0), false, |st, s| {
        set_at(st, s, 0, &[2; 10]);
        Ok(())
    });
    assert_eq!(written, Err(E_IO), "copying it would give damaged data a good sum");
    assert!(!fs.changed(), "nothing changed before the check");
    // A whole block reads nothing of the old one, so has nothing to check.
    let b2 = put(&mut fs, f, 0, &[2; PAGE_LEN]).unwrap();
    assert_ne!(b2, b);
}

/// A disk that answers a second read of one block with other data: a
/// read gone wrong after the first, good one.
struct Flaky {
    disk: MemStore,
    block: i64,
    loads: usize,
}

impl Store for Flaky {
    fn load(&mut self, b: Word) -> Result<Slot> {
        if b.to_i64() == self.block {
            self.loads += 1;
            if self.loads == 2 {
                let s = self.disk.load(b)?;
                let w = self.disk.word(s, 7);
                self.disk.set_word(s, 7, w + Word::ONE);
                self.disk.flush()?; // as the disk had it, not a change of this call
            }
        }
        self.disk.load(b)
    }
    fn zero(&mut self, b: Word) -> Result<Slot> {
        self.disk.zero(b)
    }
    fn word(&self, s: Slot, i: usize) -> Word {
        self.disk.word(s, i)
    }
    fn set_word(&mut self, s: Slot, i: usize, w: Word) {
        self.disk.set_word(s, i, w)
    }
    fn copy_to(&mut self, s: Slot, to: Word) -> Result<Slot> {
        self.disk.copy_to(s, to)
    }
    fn forget(&mut self, b: Word) {
        self.disk.forget(b)
    }
    fn checked(&self, s: Slot) -> bool {
        self.disk.checked(s)
    }
    fn set_checked(&mut self, s: Slot) {
        self.disk.set_checked(s)
    }
    fn set_node(&mut self, s: Slot) {
        self.disk.set_node(s)
    }
    fn set_seq(&mut self, seq: Word) {
        self.disk.set_seq(seq)
    }
    fn flush(&mut self) -> Result<()> {
        self.disk.flush()
    }
    fn discard(&mut self) {
        self.disk.discard()
    }
}

#[test]
fn a_partial_write_copies_the_data_it_checked() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 3);
    fs.commit().unwrap();
    let old = fs.bmap(w(f), w(1)).unwrap();
    let image = fs.store.image();
    let mut fs = Fs::new(Flaky { disk: MemStore::from_image(&image).unwrap(), block: old.to_i64(), loads: 0 });
    fs.mount().unwrap();
    let b = fs
        .write_block(w(f), w(1), false, |st, s| {
            set_at(&mut st.disk, s, 0, &[5; 3]);
            Ok(())
        })
        .unwrap();
    let t = fs.store.disk.trytes(b.to_i64());
    assert_eq!(&t[..3], &[5; 3]);
    assert!(t[3..].iter().all(|&x| x == 2), "the copy is of the block as its sum was checked, read once");
}

/// `fs`'s disk with word `word` of disk block `b` damaged, mounted
/// afresh: a mount reads no data block, so nothing has checked it.
fn damaged(fs: &Fs<MemStore>, b: i64, word: usize) -> Fs<MemStore> {
    let mut image = fs.store.image();
    crate::tests::flip(&mut image, b as usize, word);
    let mut again = Fs::new(MemStore::from_image(&image).unwrap());
    again.mount().unwrap();
    again
}

#[test]
fn a_damaged_data_block_reads_as_e_io() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 3);
    fs.commit().unwrap();
    let b = fs.bmap(w(f), w(1)).unwrap();
    let mut fs = damaged(&fs, b.to_i64(), 5);
    assert_eq!(fs.bad_block, NO_BLOCK, "precondition: nothing is wrong yet");
    assert_eq!(fs.read_block(w(f), w(1)), Err(E_IO));
    assert_eq!(fs.bad_block, b, "the block that failed is named");
    for fb in [0, 2] {
        let s = fs.read_block(w(f), w(fb)).unwrap().expect("a block of the file");
        let b = fs.bmap(w(f), w(fb)).unwrap();
        assert!(fs.store.trytes(b.to_i64()).iter().all(|&t| t == fb + 1));
        assert!(fs.store.checked(s));
    }
    assert_eq!(fs.read_block(w(f), w(1)), Err(E_IO), "it does not read as good the second time");
}

#[test]
fn a_partial_write_over_damage_fails_and_a_whole_one_replaces_it() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 2);
    fs.commit().unwrap();
    let b = fs.bmap(w(f), w(0)).unwrap();
    let mut fs = damaged(&fs, b.to_i64(), 5);
    let partial = fs.write_block(w(f), w(0), false, |st, s| {
        set_at(st, s, 0, &[7; 3]);
        Ok(())
    });
    assert_eq!(partial, Err(E_IO));
    assert_eq!(fs.bad_block, b, "the copy's check names the block too");
    fs.abort();
    assert_eq!(fs.bmap(w(f), w(0)).unwrap(), b, "after the abort the old block is still the file's");
    let new = put(&mut fs, f, 0, &[2; PAGE_LEN]).unwrap();
    assert_ne!(new, b);
    fs.commit().unwrap();
    // Read from the disk, not from a slot the write left checked.
    let mut again = remount(&fs);
    assert!(again.read_block(w(f), w(0)).unwrap().is_some(), "the replacement's sum is recorded");
    assert!(again.store.trytes(new.to_i64()).iter().all(|&t| t == 2));
    ok(&mut fs);
}

#[test]
fn a_fill_that_fails_changes_no_extent() {
    // The block is filled and summed before its extent changes, so that
    // one tree update carries the sum. A fill that fails must then leave
    // the extents as they were, for a block of this call (written again
    // in place), a committed one (copied) and a hole (a new extent), and
    // the abort the call ends with leaves the file as committed.
    let mut fs = new(40);
    let f = file(&mut fs, "f", 2);
    fs.commit().unwrap();
    put(&mut fs, f, 1, &[5; PAGE_LEN]).unwrap(); // block 1 is fresh now
    let before = extents(&mut fs, f);
    for (fb, what) in [(1, "a block of this call"), (0, "a committed block"), (4, "a hole")] {
        let r = fs.write_block(w(f), w(fb), false, |st, s| {
            set_at(st, s, 0, &[9; 3]);
            Err(E_FAULT)
        });
        assert_eq!(r, Err(E_FAULT), "{what}");
        assert_eq!(extents(&mut fs, f), before, "{what}: a failed fill changed an extent");
    }
    fs.abort();
    for fb in 0..2 {
        let s = fs.read_block(w(f), w(fb)).unwrap().expect("a block of the file");
        let b = fs.bmap(w(f), w(fb)).unwrap();
        assert!(fs.store.trytes(b.to_i64()).iter().all(|&t| t == fb + 1), "block {fb} as committed");
        assert!(fs.store.checked(s));
    }
    assert_eq!(fs.read_block(w(f), w(4)), Ok(None), "still a hole");
    ok(&mut fs);
}

#[test]
fn a_hole_reads_as_zeros_and_has_no_sum() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 0);
    put(&mut fs, f, 3, &[1; PAGE_LEN]).unwrap();
    fs.commit().unwrap();
    for fb in 0..3 {
        assert_eq!(fs.read_block(w(f), w(fb)), Ok(None), "block {fb} is a hole");
        assert_eq!(fs.bmap_sum(w(f), w(fb)), Ok((NO_BLOCK, Word::ZERO)));
    }
    let (b, sum) = fs.bmap_sum(w(f), w(3)).unwrap();
    assert_eq!(b, fs.bmap(w(f), w(3)).unwrap());
    assert_eq!(sum, w(sum_of(&mut fs, b.to_i64())));
    assert!(fs.read_block(w(f), w(3)).unwrap().is_some());
    assert_eq!(fs.bad_block, NO_BLOCK);
}

#[test]
fn bmap_sums_answers_a_run_of_blocks_across_extents_and_holes() {
    // Extents [0, 1), [1, 2) and [2, 4) side by side (a rewrite of block 1
    // splits the first file's one), holes at 4 and 5, then [6, 7) and a
    // hole past the end: every way a run can start, end and cross.
    let mut fs = new(60);
    let f = file(&mut fs, "f", 4);
    fs.commit().unwrap();
    put(&mut fs, f, 1, &[7; PAGE_LEN]).unwrap();
    put(&mut fs, f, 6, &[8; PAGE_LEN]).unwrap();
    let mut node = fs.iget(w(f)).unwrap();
    node.size = w(7) * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    let all = extents(&mut fs, f);
    let firsts: Vec<i64> = all.iter().map(|(first, _)| *first).collect();
    assert_eq!(firsts, [0, 1, 2, 6], "precondition: the extents the test is about");
    // What each block should be, from the extents as the tree has them.
    let want = |fb: i64| {
        all.iter()
            .find(|(first, e)| *first <= fb && fb < first + e.len.to_i64())
            .map_or((NO_BLOCK, Word::ZERO), |(first, e)| (e.start + w(fb - first), e.sums[(fb - first) as usize]))
    };
    for (fb, n) in [(0, 9), (1, 3), (3, 4), (4, 2), (5, 2), (7, 3), (2, 1)] {
        let mut blocks = std::vec![w(-77); n];
        let mut sums = std::vec![w(-77); n];
        fs.bmap_sums(w(f), w(fb), &mut blocks, &mut sums).unwrap();
        let got: Vec<(Word, Word)> = blocks.into_iter().zip(sums).collect();
        let expected: Vec<(Word, Word)> = (fb..fb + n as i64).map(want).collect();
        assert_eq!(got, expected, "{n} blocks from {fb}");
    }
    ok(&mut fs);
}

/// A store that counts the sums of whole data blocks, the way
/// data_sum asks for them: skipping no word.
struct Counting {
    disk: MemStore,
    sums: Cell<usize>,
}

impl Store for Counting {
    fn load(&mut self, b: Word) -> Result<Slot> {
        self.disk.load(b)
    }
    fn zero(&mut self, b: Word) -> Result<Slot> {
        self.disk.zero(b)
    }
    fn word(&self, s: Slot, i: usize) -> Word {
        self.disk.word(s, i)
    }
    fn set_word(&mut self, s: Slot, i: usize, w: Word) {
        self.disk.set_word(s, i, w)
    }
    fn sum_words(&self, s: Slot, n: usize, skip: usize) -> Word {
        if n == BLOCK_WORDS as usize && skip == BLOCK_WORDS as usize {
            self.sums.set(self.sums.get() + 1);
        }
        self.disk.sum_words(s, n, skip)
    }
    fn copy_to(&mut self, s: Slot, to: Word) -> Result<Slot> {
        self.disk.copy_to(s, to)
    }
    fn forget(&mut self, b: Word) {
        self.disk.forget(b)
    }
    fn checked(&self, s: Slot) -> bool {
        self.disk.checked(s)
    }
    fn set_checked(&mut self, s: Slot) {
        self.disk.set_checked(s)
    }
    fn set_node(&mut self, s: Slot) {
        self.disk.set_node(s)
    }
    fn set_seq(&mut self, seq: Word) {
        self.disk.set_seq(seq)
    }
    fn flush(&mut self) -> Result<()> {
        self.disk.flush()
    }
    fn discard(&mut self) {
        self.disk.discard()
    }
}

#[test]
fn a_data_block_is_summed_once_per_load() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 2);
    fs.commit().unwrap();
    let image = fs.store.image();
    let mut fs = Fs::new(Counting { disk: MemStore::from_image(&image).unwrap(), sums: Cell::new(0) });
    fs.mount().unwrap();
    for _ in 0..3 {
        assert!(fs.read_block(w(f), w(1)).unwrap().is_some());
    }
    assert_eq!(fs.store.sums.get(), 1, "three reads of one block, one sum");
    assert!(fs.read_block(w(f), w(0)).unwrap().is_some());
    assert_eq!(fs.store.sums.get(), 2, "another block is another sum");
    // A partial write of a block read and checked checks nothing again:
    // the one sum it takes is the new block's, for its extent.
    fs.write_block(w(f), w(1), false, |st, s| {
        set_at(&mut st.disk, s, 0, &[5; 3]);
        Ok(())
    })
    .unwrap();
    assert_eq!(fs.store.sums.get(), 3, "the old block, checked already, is not summed again");
}

#[test]
fn a_node_that_fails_its_sum_names_its_block() {
    let mut fs = new(40);
    file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let root = fs.root;
    // A word of the root's first item's key, as tests/test_fs.py damages it.
    let mut image = fs.store.image();
    crate::tests::flip(&mut image, index(root), N_ITEMS + 2);
    let mut again = Fs::new(MemStore::from_image(&image).unwrap());
    assert_eq!(again.bad_block, NO_BLOCK, "precondition: nothing is wrong yet");
    // The mount may fall back to the older superblock's tree and succeed;
    // it has found the root damaged on the way.
    let _ = again.mount();
    assert_eq!(again.bad_block, root, "a node that fails its own sum is named");
}

/// A store that counts loads, node or data, to see what a read costs.
pub(crate) struct Loads {
    pub(crate) disk: MemStore,
    pub(crate) n: usize,
}

impl Store for Loads {
    fn load(&mut self, b: Word) -> Result<Slot> {
        self.n += 1;
        self.disk.load(b)
    }
    fn zero(&mut self, b: Word) -> Result<Slot> {
        self.disk.zero(b)
    }
    fn word(&self, s: Slot, i: usize) -> Word {
        self.disk.word(s, i)
    }
    fn set_word(&mut self, s: Slot, i: usize, w: Word) {
        self.disk.set_word(s, i, w)
    }
    fn sum_words(&self, s: Slot, n: usize, skip: usize) -> Word {
        self.disk.sum_words(s, n, skip)
    }
    fn copy_to(&mut self, s: Slot, to: Word) -> Result<Slot> {
        self.disk.copy_to(s, to)
    }
    fn forget(&mut self, b: Word) {
        self.disk.forget(b)
    }
    fn checked(&self, s: Slot) -> bool {
        self.disk.checked(s)
    }
    fn set_checked(&mut self, s: Slot) {
        self.disk.set_checked(s)
    }
    fn set_node(&mut self, s: Slot) {
        self.disk.set_node(s)
    }
    fn set_seq(&mut self, seq: Word) {
        self.disk.set_seq(seq)
    }
    fn flush(&mut self) -> Result<()> {
        self.disk.flush()
    }
    fn discard(&mut self) {
        self.disk.discard()
    }
}

#[test]
fn a_checked_block_read_again_takes_no_tree_lookup() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 2);
    fs.commit().unwrap();
    let image = fs.store.image();
    let mut fs = Fs::new(Loads { disk: MemStore::from_image(&image).unwrap(), n: 0 });
    fs.mount().unwrap();
    let before = fs.store.n;
    assert!(fs.read_block(w(f), w(1)).unwrap().is_some());
    assert!(fs.store.n - before >= 2, "precondition: the first read looked in the tree");
    let before = fs.store.n;
    assert!(fs.read_block(w(f), w(1)).unwrap().is_some());
    assert_eq!(fs.store.n - before, 1, "a checked block is loaded, and no node with it");
}

#[test]
fn a_node_not_the_one_its_parent_names_is_named() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let mut fs = remount(&fs);
    let root = fs.root;
    assert_eq!(root, fs.live.root, "precondition: the root table records this root's sum");
    // Read and checked at the mount, so its own sum is not asked again:
    // what is left to find is a sound node that is not the one the root
    // table names, as a misplaced write leaves it.
    let s = fs.node(root).unwrap();
    let sum = fs.store.word(s, N_SUM as usize).to_i64();
    fs.store.set_word(s, N_SUM as usize, Word::new(if sum > 0 { sum - 1 } else { sum + 1 }));
    assert_eq!(fs.bad_block, NO_BLOCK, "precondition: nothing is wrong yet");
    assert_eq!(fs.bmap_sum(w(f), w(0)), Err(E_IO));
    assert_eq!(fs.bad_block, root, "the node that is not its parent's is named");
}

/// File block `fb` of inode `ino` as a read finds it once the windows
/// holding the file's blocks were taken and read again: each of them
/// unchecked first (the extents as the tree has them say which), so that
/// the read checks what it loads against the sum it is given, from the
/// tree or from the extent cache. Its trytes, or None for a hole.
pub(crate) fn read_afresh(fs: &mut Fs<MemStore>, ino: i64, fb: i64) -> Result<Option<Vec<i64>>> {
    for (_, e) in extents(fs, ino) {
        for b in e.start.to_i64()..(e.start + e.len).to_i64() {
            fs.store.uncheck(b as usize);
        }
    }
    // A MemStore's slot is its block.
    Ok(fs.read_block(w(ino), w(fb))?.map(|s| fs.store.trytes(s as i64)))
}

#[test]
fn a_block_not_read_yet_in_a_cached_extent_takes_no_tree_lookup() {
    // The extent a read found keeps its blocks' sums, so the next block
    // of it, loaded for the first time, is checked with no walk down the
    // tree for its sum.
    let mut fs = new(40);
    let f = file(&mut fs, "f", 3);
    fs.commit().unwrap();
    assert_eq!(extents(&mut fs, f).len(), 1, "precondition: one extent");
    let image = fs.store.image();
    let mut fs = Fs::new(Loads { disk: MemStore::from_image(&image).unwrap(), n: 0 });
    fs.mount().unwrap();
    assert!(fs.read_block(w(f), w(0)).unwrap().is_some());
    let b1: Slot = index(fs.bmap(w(f), w(1)).unwrap());
    assert!(!fs.store.disk.checked(b1), "precondition: block 1 not read yet");
    let before = fs.store.n;
    assert!(fs.read_block(w(f), w(1)).unwrap().is_some());
    assert_eq!(fs.store.n - before, 1, "the block is loaded, and no node with it");
}

#[test]
fn a_block_found_through_the_extent_cache_is_still_checked() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 3);
    fs.commit().unwrap();
    let b = fs.bmap(w(f), w(1)).unwrap();
    let mut fs = damaged(&fs, b.to_i64(), 5);
    assert!(fs.read_block(w(f), w(0)).unwrap().is_some(), "block 0 is sound, and its extent cached");
    assert_eq!(fs.read_block(w(f), w(1)), Err(E_IO), "the cached sum is the extent's");
    assert_eq!(fs.bad_block, b);
}

#[test]
fn a_cached_extent_is_forgotten_when_its_blocks_or_sums_change() {
    // Each change leaves a block's number or its sum other than a read
    // before it cached. The read after it, the block unchecked, must find
    // the new trytes and check them against the new sum: a sum kept from
    // before would fail them, a block kept from before would be the old.
    let page = PAGE_LEN;
    let mut fs = new(40);
    let f = file(&mut fs, "f", 3); // uncommitted: its blocks are this call's
    assert_eq!(read_afresh(&mut fs, f, 1), Ok(Some(std::vec![2; page])));
    let b = fs.bmap(w(f), w(1)).unwrap();
    assert_eq!(put(&mut fs, f, 1, &[7; PAGE_LEN]), Ok(b), "precondition: written again in place");
    assert_eq!(read_afresh(&mut fs, f, 1), Ok(Some(std::vec![7; page])), "a block of this call written again");

    fs.commit().unwrap();
    assert_eq!(read_afresh(&mut fs, f, 0), Ok(Some(std::vec![1; page])));
    assert_ne!(put(&mut fs, f, 1, &[8; PAGE_LEN]), Ok(b), "precondition: copied to a fresh block");
    for (fb, t) in [(0, 1), (1, 8), (2, 3)] {
        assert_eq!(read_afresh(&mut fs, f, fb), Ok(Some(std::vec![t; page])), "an overwrite's split: block {fb}");
    }

    fs.commit().unwrap();
    assert!(read_afresh(&mut fs, f, 2).unwrap().is_some());
    fs.write_block(w(f), w(2), false, |st, s| {
        set_at(st, s, 0, &[5; 3]);
        Ok(())
    })
    .unwrap();
    let mut want = std::vec![3; page];
    want[..3].fill(5);
    assert_eq!(read_afresh(&mut fs, f, 2), Ok(Some(want)), "a partial write");

    fs.commit().unwrap();
    put(&mut fs, f, 0, &[9; PAGE_LEN]).unwrap();
    assert_eq!(read_afresh(&mut fs, f, 0), Ok(Some(std::vec![9; page])));
    fs.abort();
    assert_eq!(read_afresh(&mut fs, f, 0), Ok(Some(std::vec![1; page])), "an abort");

    assert!(read_afresh(&mut fs, f, 1).unwrap().is_some());
    fs.truncate(w(f)).unwrap();
    for fb in 0..3 {
        assert_eq!(read_afresh(&mut fs, f, fb), Ok(None), "a truncation: block {fb}");
    }
    fs.commit().unwrap();
    ok(&mut fs);
}

#[test]
fn bmap_sums_answers_the_same_from_the_extent_cache() {
    // One file of three extents, asked for every run of blocks twice: the
    // first time on a fresh mount, so from the tree, the second with each
    // extent cached by the first.
    let mut fs = new(60);
    let f = file(&mut fs, "f", 4);
    fs.commit().unwrap();
    put(&mut fs, f, 1, &[7; PAGE_LEN]).unwrap();
    fs.commit().unwrap();
    assert_eq!(extents(&mut fs, f).len(), 3, "precondition: three extents");
    let mut fs = remount(&fs);
    let runs = |fs: &mut Fs<MemStore>| {
        let mut all = Vec::new();
        for fb in 0..6 {
            for n in 1..6 - fb as usize {
                let (mut blocks, mut sums) = (std::vec![w(-77); n], std::vec![w(-77); n]);
                fs.bmap_sums(w(f), w(fb), &mut blocks, &mut sums).unwrap();
                all.push((blocks, sums));
            }
        }
        all
    };
    let cold = runs(&mut remount(&fs));
    fs.read_block(w(f), w(0)).unwrap();
    fs.read_block(w(f), w(1)).unwrap();
    fs.read_block(w(f), w(3)).unwrap();
    assert_eq!(runs(&mut fs), cold);
}
