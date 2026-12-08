//! Small files kept inline: written and read through write_at and
//! read_at, which hide whether a file is inline or in blocks, and moved
//! to a block when a write takes them past INLINE_MAX.

use trynum::Word;

use std::vec::Vec;

use crate::data_tests::{extents, Loads};
use crate::fs::Fs;
use crate::inline::Span;
use crate::key::Key;
use crate::consts::*;
use crate::layout;
use crate::mem::{join, MemStore};
use crate::store::{Slot, Store};
use crate::tests::{cps, inline_of, new, ok, remount, w, PAGE_LEN};
use crate::Result;

/// Write `trytes` at `pos` of file `ino` as a caller does: through
/// write_at, no further than a block's end a call, then its size.
pub(crate) fn write(fs: &mut Fs<MemStore>, ino: i64, pos: i64, trytes: &[i64]) -> Result<()> {
    let mut done = 0;
    while done < trytes.len() {
        let at = pos + done as i64;
        let n = ((layout::PAGE - at % layout::PAGE) as usize).min(trytes.len() - done);
        let chunk = &trytes[done..done + n];
        fs.write_at(w(ino), w(at), w(n as i64), |st, s, i| {
            st.set_trytes_at(s, i, chunk);
            Ok(())
        })?;
        done += n;
    }
    let mut node = fs.iget(w(ino))?;
    node.size = node.size.max(w(pos + trytes.len() as i64));
    fs.iput(&node)
}

/// File `ino`'s trytes, read through read_at as a caller reads: to the
/// end of a block, or of the file, a call.
pub(crate) fn read(fs: &mut Fs<MemStore>, ino: i64) -> Result<Vec<i64>> {
    let size = fs.iget(w(ino))?.size;
    let mut out = Vec::with_capacity(index(size));
    while (out.len() as i64) < size.to_i64() {
        let pos = out.len() as i64;
        let n = (layout::PAGE - pos % layout::PAGE).min(size.to_i64() - pos) as usize;
        match fs.read_at(w(ino), w(pos))? {
            Span::Zeros => out.extend(std::iter::repeat_n(0, n)),
            // A MemStore's slot is its block.
            Span::At(s, i) => out.extend_from_slice(&fs.store.trytes(s as i64)[i..i + n]),
        }
    }
    Ok(out)
}

/// `n` trytes that differ from one another, in the balanced range.
fn pattern(n: usize) -> Vec<i64> {
    (0..n as i64).map(|i| (i * 7919 + 13) % layout::PAGE - layout::PAGE / 2).collect()
}

fn file(fs: &mut Fs<MemStore>, name: &str) -> i64 {
    (fs.create(ROOT_INO, &cps(name), T_FILE, MODE_FILE).unwrap().ino).to_i64()
}

#[test]
fn a_small_file_is_inline_and_takes_no_block() {
    let data = pattern(100);
    // The same calls on two disks, one writing the trytes and one only
    // the size: what the data takes is the difference.
    let mut fs = new(40);
    let mut bare = new(40);
    let f = file(&mut fs, "f");
    assert_eq!(file(&mut bare, "f"), f);
    fs.commit().unwrap();
    bare.commit().unwrap();
    write(&mut fs, f, 0, &data).unwrap();
    let mut node = bare.iget(w(f)).unwrap();
    node.size = w(100);
    bare.iput(&node).unwrap();
    fs.commit().unwrap();
    bare.commit().unwrap();
    ok(&mut fs);

    let words = inline_of(&mut fs, f).expect("an inline item");
    assert_eq!(words.len(), 34, "ceil(100 / 3) words");
    assert_eq!(words[0], join([data[0], data[1], data[2]]), "word 0 holds trytes 0, 1, 2, low first");
    assert_eq!(words[33], join([data[99], 0, 0]), "the last word's spare trytes are 0");
    assert!(extents(&mut fs, f).is_empty(), "no extent beside it");
    assert_eq!(fs.free_blocks(), bare.free_blocks(), "the data took no block");
    assert_eq!(read(&mut fs, f).unwrap(), data);
    let mut fs = remount(&fs);
    assert_eq!(read(&mut fs, f).unwrap(), data, "it reads back after a remount");
}

#[test]
fn a_file_of_inline_max_is_inline_and_one_more_is_not() {
    let mut fs = new(40);
    let (a, b) = (file(&mut fs, "a"), file(&mut fs, "b"));
    let most = pattern(index(INLINE_MAX));
    let more = pattern(index(INLINE_MAX) + 1);
    write(&mut fs, a, 0, &most).unwrap();
    write(&mut fs, b, 0, &more).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(inline_of(&mut fs, a).map(|w| w.len()), Some(index(INLINE_MAX) / 3));
    assert!(extents(&mut fs, a).is_empty());
    assert_eq!(inline_of(&mut fs, b), None, "one tryte more is not inline");
    assert_eq!(extents(&mut fs, b).len(), 1);
    assert_eq!(extents(&mut fs, b)[0].1.len, Word::ONE, "but in one block");
    let mut fs = remount(&fs);
    assert_eq!(read(&mut fs, a).unwrap(), most);
    assert_eq!(read(&mut fs, b).unwrap(), more);
}

#[test]
fn a_write_past_inline_max_moves_the_file_to_a_block_and_keeps_it() {
    let mut fs = new(40);
    let f = file(&mut fs, "f");
    write(&mut fs, f, 0, &[1; 2000]).unwrap();
    fs.commit().unwrap();
    assert!(inline_of(&mut fs, f).is_some(), "precondition: the file is inline");
    // One call: the move and the write in the same transaction.
    fs.write_at(w(f), w(1900), w(300), |st, s, i| {
        st.set_trytes_at(s, i, &[2; 300]);
        Ok(())
    })
    .unwrap();
    let mut node = fs.iget(w(f)).unwrap();
    node.size = w(2200);
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(inline_of(&mut fs, f), None, "the inline item is gone");
    assert_eq!(extents(&mut fs, f).len(), 1);
    let (b, sum) = fs.bmap_sum(w(f), w(0)).unwrap();
    let s = fs.store.load(b).unwrap();
    assert_eq!(fs.data_sum(s), sum, "the block's recorded sum is its data's");
    let mut want = std::vec![1; 1900];
    want.extend([2; 300]);
    let mut fs = remount(&fs);
    assert_eq!(read(&mut fs, f).unwrap(), want);
}

#[test]
fn a_write_past_the_first_block_moves_the_file_and_keeps_both() {
    // The move writes block 0 and this write another, so the call writes
    // two blocks: the inline trytes must reach block 0 all the same.
    let mut fs = new(40);
    let f = file(&mut fs, "f");
    write(&mut fs, f, 0, &[1; 50]).unwrap();
    fs.commit().unwrap();
    write(&mut fs, f, (PAGE + w(3)).to_i64(), &[2; 4]).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(inline_of(&mut fs, f), None);
    let mut want = std::vec![0; PAGE_LEN + 7];
    want[..50].fill(1);
    want[PAGE_LEN + 3..].fill(2);
    assert_eq!(read(&mut remount(&fs), f).unwrap(), want);
}

#[test]
fn a_gap_in_an_inline_file_reads_as_zeros() {
    let mut fs = new(40);
    let f = file(&mut fs, "f");
    write(&mut fs, f, 0, &[3; 10]).unwrap();
    write(&mut fs, f, 500, &[4; 10]).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(inline_of(&mut fs, f).map(|w| w.len()), Some(170), "inline, of ceil(510 / 3) words");
    let data = read(&mut fs, f).unwrap();
    assert!(data[..10].iter().all(|&t| t == 3));
    assert!(data[10..500].iter().all(|&t| t == 0), "the gap reads as zeros");
    assert!(data[500..].iter().all(|&t| t == 4));
    assert!(matches!(fs.read_at(w(f), w(600)), Ok(Span::Zeros)), "past the inline words: zeros");
}

#[test]
fn truncating_an_inline_file_frees_its_item() {
    let mut fs = new(40);
    let f = file(&mut fs, "f");
    write(&mut fs, f, 0, &[5; 100]).unwrap();
    fs.commit().unwrap();
    fs.truncate(w(f)).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(inline_of(&mut fs, f), None, "the item went with the data");
    assert_eq!(fs.iget(w(f)).unwrap().size, w(0));

    // A file in blocks, emptied, is in neither, and its next small write
    // goes inline.
    let g = file(&mut fs, "g");
    write(&mut fs, g, 0, &[6; PAGE_LEN]).unwrap();
    fs.commit().unwrap();
    assert_eq!(extents(&mut fs, g).len(), 1, "precondition: a file in a block");
    fs.truncate(w(g)).unwrap();
    fs.commit().unwrap();
    assert!(extents(&mut fs, g).is_empty() && inline_of(&mut fs, g).is_none());
    write(&mut fs, g, 0, &[7; 10]).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(inline_of(&mut fs, g).map(|w| w.len()), Some(4));
    assert!(extents(&mut fs, g).is_empty());
    assert_eq!(read(&mut fs, g).unwrap(), [7; 10]);
}

#[test]
fn removing_an_inline_file_frees_its_item() {
    let mut fs = new(40);
    let f = file(&mut fs, "f");
    write(&mut fs, f, 0, &[5; 100]).unwrap();
    fs.commit().unwrap();
    fs.unlink(ROOT_INO, &cps("f")).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(inline_of(&mut fs, f), None);
}

#[test]
fn a_damaged_leaf_with_inline_data_reads_as_e_io() {
    let mut fs = new(40);
    let f = file(&mut fs, "f");
    write(&mut fs, f, 0, &pattern(100)).unwrap();
    fs.commit().unwrap();
    let (leaf, at, n) = fs.find_value(&Key::inline(trynum::Word::new(f))).unwrap().map(|(b, at, n)| (b.to_i64(), at, n)).expect("an inline item");
    assert_eq!(n, 34);

    // On the disk: the leaf's own sum covers its inline data, so a mount
    // finds the leaf damaged.
    let mut image = fs.store.image();
    crate::tests::flip(&mut image, leaf as usize, at + 5);
    let mut again = Fs::new(MemStore::from_image(&image).unwrap());
    let _ = again.mount(); // it may fall back to the older tree
    assert_eq!(again.bad_block, w(leaf), "the mount names the leaf");

    // Mounted, and the leaf read again from a disk that changed since, as
    // a window the file server dropped is: the read checks it again.
    let mut fs = remount(&fs);
    assert_eq!(read(&mut fs, f).unwrap(), pattern(100), "precondition: it reads whole");
    let s = fs.node(w(leaf)).unwrap();
    let was = fs.store.word(s, at + 5);
    fs.store.set_word(s, at + 5, was + w(1));
    fs.store.uncheck(s);
    assert_eq!(fs.bad_block, NO_BLOCK, "precondition: nothing is wrong yet");
    assert!(matches!(fs.read_at(w(f), w(0)), Err(E_IO)));
    assert_eq!(fs.bad_block, w(leaf), "the leaf is named");
}

#[test]
fn a_fresh_block_written_again_is_checked_first() {
    // A block this call wrote, read again from the disk (the file server
    // writes a fresh window early to make room) must be what was written
    // before it is written again: summing it as it is would bless trytes
    // the disk changed. The move to a block writes block 0 and the write
    // that caused it may write it again, in one call.
    let mut fs = new(40);
    let f = file(&mut fs, "f");
    let b = crate::data_tests::put(&mut fs, f, 0, &[1; 30]).unwrap();
    let s = fs.store.load(b).unwrap();
    let was = fs.store.word(s, 3);
    fs.store.set_word(s, 3, was + w(1));
    fs.store.uncheck(s);
    assert_eq!(fs.bad_block, NO_BLOCK, "precondition: nothing is wrong yet");
    assert_eq!(crate::data_tests::put(&mut fs, f, 0, &[2; 5]), Err(E_IO));
    assert_eq!(fs.bad_block, b, "the block is named");
}

/// A store that, when it next zeroes a block, drops a leaf and reads it
/// back from a disk that gave one word wrong, and right again at the
/// read after: what the file server's windows may do to a leaf between
/// finding an inline value and copying it out, on a disk with a
/// passing fault.
struct Drops {
    disk: MemStore,
    /// The leaf and the word of it that reads wrong, until it does.
    leaf: Option<(Word, usize)>,
    /// Then the leaf, the word, its right value, and whether the wrong
    /// read was loaded yet, until the leaf reads right again.
    fault: Option<(Word, usize, Word, bool)>,
}

impl Drops {
    /// The leaf's slot as read from the disk afresh, its word `word` now
    /// `w`: unchecked, as a block just read is.
    fn reread(&mut self, leaf: Word, word: usize, w: Word) -> Result<Slot> {
        let l = self.disk.load(leaf)?;
        self.disk.set_word(l, word, w);
        self.disk.uncheck(l);
        Ok(l)
    }
}

impl Store for Drops {
    fn load(&mut self, b: Word) -> Result<Slot> {
        match &mut self.fault {
            Some((leaf, word, good, seen)) if *leaf == b => {
                if !*seen {
                    *seen = true;
                    return self.disk.load(b);
                }
                let (word, good) = (*word, *good);
                self.fault = None;
                self.reread(b, word, good)
            }
            _ => self.disk.load(b),
        }
    }
    fn zero(&mut self, b: Word) -> Result<Slot> {
        let s = self.disk.zero(b)?;
        if let Some((leaf, word)) = self.leaf.take() {
            let l = self.disk.load(leaf)?;
            let good = self.disk.word(l, word);
            self.reread(leaf, word, good + Word::ONE)?;
            self.fault = Some((leaf, word, good, false));
        }
        Ok(s)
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
fn a_move_checks_the_leaf_it_copies_from() {
    // The walks later in the call (the extent's put, the inline item's
    // delete) read the leaf again and find it right: only a check of the
    // slot the words are copied from sees the wrong read.
    let mut fs = new(40);
    let f = file(&mut fs, "f");
    write(&mut fs, f, 0, &[1; 2000]).unwrap();
    fs.commit().unwrap();
    let (leaf, at, _) = fs.find_value(&Key::inline(trynum::Word::new(f))).unwrap().map(|(b, at, n)| (b.to_i64(), at, n)).unwrap();
    let image = fs.store.image();
    let mut fs = Fs::new(Drops { disk: MemStore::from_image(&image).unwrap(), leaf: None, fault: None });
    fs.mount().unwrap();
    fs.store.leaf = Some((Word::new(leaf), at + 5));
    assert_eq!(fs.bad_block, NO_BLOCK, "precondition: nothing is wrong yet");
    let wrote = fs.write_at(w(f), w(1900), w(300), |_, _, _| Ok(()));
    assert!(fs.store.leaf.is_none(), "precondition: the leaf was dropped during the move");
    assert_eq!(wrote, Err(E_IO), "the wrong trytes are not copied under a good sum");
    assert_eq!(fs.bad_block, w(leaf), "the leaf is named");
}

#[test]
fn a_position_past_the_largest_file_is_e_fbig() {
    // Not wrapped into a small one: 2^32 + 5 as a u32 is 5.
    let mut fs = new(40);
    let f = file(&mut fs, "f");
    // Committed, so that the abort below leaves the file there to read.
    fs.commit().unwrap();
    for pos in [FS_MAX_BLOCKS * PAGE, w((1 << 32) + 5), w(-1)] {
        assert!(matches!(fs.read_at(w(f), pos), Err(E_FBIG)), "read at {}", pos.to_i64());
        assert_eq!(fs.write_at(w(f), pos, w(1), |_, _, _| Ok(())), Err(E_FBIG), "write at {}", pos.to_i64());
    }
    fs.abort();
    let last = FS_MAX_BLOCKS * PAGE - w(1);
    assert!(matches!(fs.read_at(w(f), last), Ok(Span::Zeros)), "the last position is a hole");
}

#[test]
fn a_small_write_to_a_file_in_blocks_stays_in_blocks() {
    // A file already in a block, though small (as the file server and the
    // host tool write one before they switch to write_at): a write that
    // ends under INLINE_MAX keeps it in its block, never inline beside it.
    let mut fs = new(40);
    let f = file(&mut fs, "f");
    crate::data_tests::put(&mut fs, f, 0, &[1; 30]).unwrap();
    let mut node = fs.iget(w(f)).unwrap();
    node.size = w(30);
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    assert_eq!(extents(&mut fs, f).len(), 1, "precondition: the file is in a block");
    write(&mut fs, f, 10, &[2; 5]).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(inline_of(&mut fs, f), None, "no inline item beside the extent");
    assert_eq!(extents(&mut fs, f).len(), 1);
    let mut want = std::vec![1; 30];
    want[10..15].fill(2);
    assert_eq!(read(&mut remount(&fs), f).unwrap(), want);
}

/// `image` mounted on a store that counts loads, with file `ino`'s inode
/// cached, as the file server has it when it reads or writes.
fn counted(image: &[u8], ino: i64) -> Fs<Loads> {
    let mut fs = Fs::new(Loads { disk: MemStore::from_image(image).unwrap(), n: 0 });
    fs.mount().unwrap();
    fs.iget(w(ino)).unwrap();
    fs
}

/// The loads `call` makes.
fn loads(fs: &mut Fs<Loads>, call: impl FnOnce(&mut Fs<Loads>)) -> usize {
    let before = fs.store.n;
    call(fs);
    fs.store.n - before
}

#[test]
fn a_write_to_a_file_past_inline_max_asks_the_tree_nothing_more() {
    // A file in blocks, past INLINE_MAX, cannot be inline, so write_at
    // costs what write_block does: no lookup to learn whether it is.
    let mut fs = new(40);
    let a = file(&mut fs, "a");
    write(&mut fs, a, 0, &pattern(3000)).unwrap();
    fs.commit().unwrap();
    let image = fs.store.image();
    let fill = |st: &mut Loads, s: Slot, i: usize| {
        st.disk.set_trytes_at(s, i, &[1, 2, 3]);
        Ok(())
    };
    let mut twin = counted(&image, a);
    assert!(twin.read_block(w(a), w(0)).unwrap().is_some(), "precondition: in a block");
    let by_block = loads(&mut twin, |fs| {
        fs.write_block(w(a), w(0), false, |st, s| fill(st, s, 2990)).unwrap();
    });
    let mut fs = counted(&image, a);
    assert!(fs.read_block(w(a), w(0)).unwrap().is_some());
    let by_at = loads(&mut fs, |fs| fs.write_at(w(a), w(2990), w(3), fill).unwrap());
    assert_eq!(by_at, by_block, "write_at looked in the tree for an inline value");
}

#[test]
fn a_first_read_of_an_inline_file_takes_one_lookup() {
    // An inline file's first read asks for its value and nothing else:
    // no search for an extent first, which no cache could answer.
    let mut fs = new(40);
    let a = file(&mut fs, "a");
    write(&mut fs, a, 0, &pattern(243)).unwrap();
    fs.commit().unwrap();
    let image = fs.store.image();
    let mut twin = counted(&image, a);
    let value = loads(&mut twin, |fs| {
        let (b, _, n) = fs.find_value(&Key::inline(trynum::Word::new(a))).unwrap().map(|(b, at, n)| (b.to_i64(), at, n)).unwrap();
        assert_eq!(n, 81, "precondition: inline, 243 trytes");
        fs.node(w(b)).unwrap();
    });
    let mut fs = counted(&image, a);
    let first = loads(&mut fs, |fs| assert!(matches!(fs.read_at(w(a), w(0)).unwrap(), Span::At(..))));
    assert_eq!(first, value, "read_at did more than find the value");
}

#[test]
fn a_repeat_read_of_an_inline_file_loads_only_its_leaf() {
    // As a block read is while its extent is cached: the leaf is where
    // the first read found the value, since nothing changed the tree.
    let data = pattern(243);
    let mut fs = new(40);
    let a = file(&mut fs, "a");
    write(&mut fs, a, 0, &data).unwrap();
    fs.commit().unwrap();
    let mut fs = counted(&fs.store.image(), a);
    let first = loads(&mut fs, |fs| assert!(matches!(fs.read_at(w(a), w(0)).unwrap(), Span::At(..))));
    assert!(first > 1, "precondition: the first read walked the tree");
    let mut got = None;
    let again = loads(&mut fs, |fs| {
        if let Span::At(s, t) = fs.read_at(w(a), w(100)).unwrap() {
            got = Some(fs.store.disk.trytes(s as i64)[t..t + 143].to_vec());
        }
    });
    assert_eq!(again, 1, "a repeat read walked the tree");
    assert_eq!(got.as_deref(), Some(&data[100..]), "and found the value's trytes");
}

#[test]
fn a_read_after_the_leaf_changes_finds_the_value_where_it_is_now() {
    // Each create puts a directory entry before a's value in the same
    // leaf, this call's own and so changed in place: the value moves
    // under a place the last read found, until the leaf splits and it
    // goes to another block. Every read must find it where it is.
    let data = pattern(243);
    let mut fs = new(100);
    let a = file(&mut fs, "a");
    write(&mut fs, a, 0, &data).unwrap();
    fs.commit().unwrap();
    file(&mut fs, "b");
    let place = |fs: &mut Fs<MemStore>| fs.find_value(&Key::inline(trynum::Word::new(a))).unwrap().map(|(b, at, n)| (b.to_i64(), at, n)).unwrap();
    let (leaf, _, _) = place(&mut fs);
    assert!(fs.is_fresh(w(leaf)), "precondition: the leaf is this call's");
    let (mut moved, mut split) = (0, false);
    for k in 0..200 {
        assert_eq!(read(&mut fs, a).unwrap(), data);
        let (b, at, _) = place(&mut fs);
        let name = std::format!("{k:0>40}");
        file(&mut fs, &name);
        let (nb, nat, _) = place(&mut fs);
        moved += usize::from(nb == b && nat != at);
        assert_eq!(read(&mut fs, a).unwrap(), data, "a read after create {k}");
        if nb != b {
            split = true;
            break;
        }
    }
    assert!(moved > 0, "precondition: the value moved within its leaf");
    assert!(split, "precondition: a split took the value to another block");
}

#[test]
fn a_read_after_an_abort_finds_the_value_as_committed() {
    let data = pattern(243);
    let mut fs = new(40);
    let a = file(&mut fs, "a");
    write(&mut fs, a, 0, &data).unwrap();
    fs.commit().unwrap();
    file(&mut fs, "b");
    assert_eq!(read(&mut fs, a).unwrap(), data);
    let (leaf, _, _) = fs.find_value(&Key::inline(trynum::Word::new(a))).unwrap().map(|(b, at, n)| (b.to_i64(), at, n)).unwrap();
    assert!(fs.is_fresh(w(leaf)), "precondition: the read found the value in this call's leaf");
    fs.abort();
    assert!(!fs.is_fresh(w(leaf)), "precondition: the abort let that leaf go");
    assert_eq!(read(&mut fs, a).unwrap(), data);
}

#[test]
fn a_move_to_a_block_on_a_full_disk_is_e_nospc_and_changes_nothing() {
    use crate::data_tests::{extents, put};
    use crate::fs::Time;
    let mut fs = new(40);
    let s = file(&mut fs, "s");
    let data: Vec<i64> = (0..100).map(|i| i % 9 - 4).collect();
    write(&mut fs, s, 0, &data).unwrap();
    fs.commit().unwrap();
    let big = file(&mut fs, "big");
    fs.commit().unwrap();
    let mut n = 0;
    loop {
        let wrote = put(&mut fs, big, n, &[]).and_then(|_| {
            let mut node = fs.iget(w(big))?;
            node.size = w((n + 1) * layout::PAGE);
            fs.iput(&node)
        });
        if let Err(e) = wrote {
            assert_eq!(e, E_NOSPC);
            fs.abort();
            break;
        }
        fs.commit().unwrap();
        n += 1;
    }
    let before = fs.iget(w(s)).unwrap();
    let value = inline_of(&mut fs, s);
    assert!(value.is_some(), "precondition: inline");
    let counts = (fs.free_blocks(), fs.used.len().to_i64(), fs.held_count());
    fs.now = Time { secs: w(1_900_000_000), nanos: w(0) };
    let more: Vec<i64> = (0..3000).map(|i| i % 5 - 2).collect();
    assert_eq!(write(&mut fs, s, 100, &more), Err(E_NOSPC), "the move found no block");
    fs.abort();
    assert_eq!(fs.iget(w(s)).unwrap().size, before.size);
    assert_eq!(fs.iget(w(s)).unwrap().mtime, before.mtime);
    assert_eq!(read(&mut fs, s).unwrap(), data);
    assert_eq!(inline_of(&mut fs, s), value);
    assert!(extents(&mut fs, s).is_empty(), "no extent");
    assert_eq!((fs.free_blocks(), fs.used.len().to_i64(), fs.held_count()), counts, "no orphan block");
    ok(&mut fs);
    let mut again = remount(&fs);
    assert_eq!(read(&mut again, s).unwrap(), data);
    ok(&mut again);
}
