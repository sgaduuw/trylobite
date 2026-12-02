//! File data: every write of a committed block goes to a fresh one, and
//! each block's sum is recorded in its extent.

use std::vec::Vec;

use crate::extent::Extent;
use crate::fs::Fs;
use crate::key::Key;
use crate::layout::*;
use crate::mem::{join, split, MemStore};
use crate::store::{Slot, Store};
use crate::tests::{cps, new, ok};
use crate::tree::Item;
use crate::Result;

/// Write `trytes` into the block in slot `s` from its tryte `at`, the
/// rest of it left as it was.
fn set_at(st: &mut MemStore, s: Slot, at: usize, trytes: &[i64]) {
    for (k, &t) in trytes.iter().enumerate() {
        let (w, j) = ((at + k) / 3, (at + k) % 3);
        let mut ts = split(st.word(s, w));
        ts[j] = t;
        st.set_word(s, w, join(ts));
    }
}

/// Write `trytes` into file block `fb` of inode `ino` from its first
/// tryte, the rest of the block kept, as the host tool writes a file: a
/// whole block when they fill it. The disk block it went to.
pub(crate) fn put(fs: &mut Fs<MemStore>, ino: i64, fb: i64, trytes: &[i64]) -> Result<i64> {
    fs.write_block(ino, fb, trytes.len() == PAGE as usize, |st, s| {
        st.set_trytes(s, trytes);
        Ok(())
    })
}

/// Inode `ino`'s extents in file order: each one's first file block and
/// the extent.
fn extents(fs: &mut Fs<MemStore>, ino: i64) -> Vec<(i64, Extent)> {
    let mut out = Vec::new();
    let mut it = Item::new();
    let mut k = Key::extent(ino, -1);
    while fs.seek(&k, true, &mut it).unwrap() && it.key.ino() == ino && it.key.kind() == K_EXTENT {
        let e = Extent::from_value(it.value()).expect("a sound extent");
        out.push((e.first(it.key.w[2]), e));
        k = it.key;
    }
    out
}

/// A new file `name` of `blocks` blocks, block `fb` all trytes `fb + 1`,
/// uncommitted: its inode.
fn file(fs: &mut Fs<MemStore>, name: &str, blocks: i64) -> i64 {
    let ino = fs.create(ROOT_INO, &cps(name), T_FILE, MODE_FILE).unwrap().ino;
    for fb in 0..blocks {
        put(fs, ino, fb, &[fb + 1; PAGE as usize]).unwrap();
    }
    let mut node = fs.iget(ino).unwrap();
    node.size = blocks * PAGE;
    fs.iput(&node).unwrap();
    ino
}

/// The sum of disk block `b`, worked out here over every word.
fn sum_of(fs: &mut Fs<MemStore>, b: i64) -> i64 {
    let s = fs.store.load(b).unwrap();
    (0..BLOCK_WORDS as usize).fold(0, |sum, i| crate::sum::step(sum, fs.store.word(s, i)))
}

#[test]
fn a_written_block_carries_its_sum() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let b = fs.bmap(f, 0).unwrap();
    let s = fs.store.load(b).unwrap();
    let sum = fs.data_sum(s);
    assert_eq!(sum, sum_of(&mut fs, b), "data_sum counts every word");
    assert_ne!(sum, 0, "precondition: a block of 1s does not sum to 0");
    assert_eq!(extents(&mut fs, f)[0].1.sums[0], sum);
    ok(&mut fs);
}

#[test]
fn an_overwrite_goes_to_a_fresh_block_and_frees_the_old() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let old = fs.bmap(f, 0).unwrap();
    put(&mut fs, f, 0, &[2; PAGE as usize]).unwrap();
    fs.commit().unwrap();
    let new = fs.bmap(f, 0).unwrap();
    assert_ne!(new, old, "the committed block is not written over");
    assert_eq!(fs.store.trytes(old), [1; PAGE as usize], "the old block keeps the old data");
    assert_eq!(fs.store.trytes(new), [2; PAGE as usize]);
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
    let old = fs.bmap(f, 0).unwrap();
    let first = put(&mut fs, f, 0, &[2; PAGE as usize]).unwrap();
    let second = put(&mut fs, f, 0, &[3; PAGE as usize]).unwrap();
    assert_ne!(first, old, "precondition: the first write copies");
    assert_eq!(second, first, "a block of this call is written in place");
    fs.commit().unwrap();
    assert_eq!(fs.store.trytes(second), [3; PAGE as usize]);
    assert_eq!(extents(&mut fs, f)[0].1.sums[0], sum_of(&mut fs, second), "the sum is the last write's");
    ok(&mut fs);
}

#[test]
fn a_partial_write_keeps_the_rest_of_the_block() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let b = fs
        .write_block(f, 0, false, |st, s| {
            set_at(st, s, 100, &[2; 10]);
            Ok(())
        })
        .unwrap();
    fs.commit().unwrap();
    let t = fs.store.trytes(b);
    assert!(t[..100].iter().all(|&x| x == 1));
    assert!(t[100..110].iter().all(|&x| x == 2));
    assert!(t[110..].iter().all(|&x| x == 1));
    assert_eq!(extents(&mut fs, f)[0].1.sums[0], sum_of(&mut fs, b));
    ok(&mut fs);
}

#[test]
fn a_file_rewritten_from_the_start_lies_in_one_run() {
    let mut fs = new(200);
    let f = file(&mut fs, "f", 30);
    fs.commit().unwrap();
    let was: Vec<i64> = (0..30).map(|fb| fs.bmap(f, fb).unwrap()).collect();
    for fb in 0..30 {
        put(&mut fs, f, fb, &[-1; PAGE as usize]).unwrap();
        fs.commit().unwrap();
    }
    let first = fs.bmap(f, 0).unwrap();
    for fb in 0..30 {
        let b = fs.bmap(f, fb).unwrap();
        assert_ne!(b, was[fb as usize], "file block {fb} moved");
        assert_eq!(b, first + fb, "file block {fb} follows the one before it");
    }
    assert_eq!(extents(&mut fs, f).len() as i64, (30 + EXT_MAX - 1) / EXT_MAX);
    ok(&mut fs);
}

#[test]
fn a_split_keeps_each_pieces_birth_and_sums() {
    let mut fs = new(60);
    let c = fs.this_commit();
    let f = file(&mut fs, "f", 5);
    fs.commit().unwrap();
    assert_eq!(fs.this_commit(), c + 1);
    put(&mut fs, f, 2, &[9; PAGE as usize]).unwrap();
    fs.commit().unwrap();
    let got = extents(&mut fs, f);
    let shape: Vec<(i64, i64, i64)> = got.iter().map(|(first, e)| (*first, e.len, e.birth)).collect();
    assert_eq!(shape, [(0, 2, c), (2, 1, c + 1), (3, 2, c)]);
    for (first, e) in got {
        for i in 0..e.len {
            let b = e.start + i;
            assert_eq!(e.sums[i as usize], sum_of(&mut fs, b), "file block {}", first + i);
            assert_eq!(fs.bmap(f, first + i).unwrap(), b);
        }
    }
    let after = fs.bmap(f, 3).unwrap();
    assert!(fs.store.trytes(after).iter().all(|&t| t == 4), "the piece after keeps its data");
    ok(&mut fs);
}

#[test]
fn a_partial_write_over_damaged_data_fails_and_changes_nothing() {
    let mut fs = new(40);
    let f = file(&mut fs, "f", 1);
    fs.commit().unwrap();
    let b = fs.bmap(f, 0).unwrap();
    let mut image = fs.store.image();
    crate::tests::flip(&mut image, b as usize, 5);
    let mut fs = Fs::new(MemStore::from_image(&image));
    fs.mount().unwrap(); // a mount reads no data
    let written = fs.write_block(f, 0, false, |st, s| {
        set_at(st, s, 0, &[2; 10]);
        Ok(())
    });
    assert_eq!(written, Err(E_IO), "copying it would give damaged data a good sum");
    assert!(!fs.changed(), "nothing changed before the check");
    // A whole block reads nothing of the old one, so has nothing to check.
    let b2 = put(&mut fs, f, 0, &[2; PAGE as usize]).unwrap();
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
    fn load(&mut self, b: i64) -> Result<Slot> {
        if b == self.block {
            self.loads += 1;
            if self.loads == 2 {
                let s = self.disk.load(b)?;
                let w = self.disk.word(s, 7);
                self.disk.set_word(s, 7, w + 1);
                self.disk.flush()?; // as the disk had it, not a change of this call
            }
        }
        self.disk.load(b)
    }
    fn zero(&mut self, b: i64) -> Result<Slot> {
        self.disk.zero(b)
    }
    fn word(&self, s: Slot, i: usize) -> i64 {
        self.disk.word(s, i)
    }
    fn set_word(&mut self, s: Slot, i: usize, w: i64) {
        self.disk.set_word(s, i, w)
    }
    fn copy_to(&mut self, s: Slot, to: i64) -> Result<Slot> {
        self.disk.copy_to(s, to)
    }
    fn forget(&mut self, b: i64) {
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
    fn set_seq(&mut self, seq: i64) {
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
    let old = fs.bmap(f, 1).unwrap();
    let image = fs.store.image();
    let mut fs = Fs::new(Flaky { disk: MemStore::from_image(&image), block: old, loads: 0 });
    fs.mount().unwrap();
    let b = fs
        .write_block(f, 1, false, |st, s| {
            set_at(&mut st.disk, s, 0, &[5; 3]);
            Ok(())
        })
        .unwrap();
    let t = fs.store.disk.trytes(b);
    assert_eq!(&t[..3], &[5; 3]);
    assert!(t[3..].iter().all(|&x| x == 2), "the copy is of the block as its sum was checked, read once");
}
