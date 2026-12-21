// crates/tryfs/src/data_tests.rs: file data. Every write of a committed
// block goes to a fresh one, and each block's sum is recorded in its
// extent.
//
// The Rust's write_block takes a closure that fills the block; here the
// fill is written out between write_begin and write_end (data.tst), and
// a fill that fails is one after which write_end is not called. A
// block's trytes, a Vec in the Rust, are asked of the store in place
// (MemStore::all), a slot being its block.

use layout::PAGE;
use layout::BLOCK_WORDS;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
use layout::NO_BLOCK;
use layout::EXT_MAX;
use layout::N_ITEMS;
use layout::N_SUM;
use layout::E_IO;
use layout::E_NOMEM;
use extent::Extent;
use fs::Fs;
use inline::Span;
use mem::MemStore;
use store::Store;
use sum::step;
use common::new;
use common::ok;
use common::remount;
use common::put;
use common::extents;
use common::count_extents;
use common::no_extent;
use common::set_size;
use common::EXTENTS;

// A new file `name` of `blocks` blocks, block `fb` all trytes `fb + 1`,
// uncommitted: its inode.
fn file(inout fs: Fs[MemStore], name: [Tryte], blocks: Word) -> Word {
    let ino = fs.create(ROOT_INO, name, T_FILE, MODE_FILE).unwrap().ino;
    for fb in 0..blocks {
        put(inout fs, ino, fb, (fb + 1) as Tryte, PAGE).unwrap();
    }
    set_size(inout fs, ino, blocks * PAGE);
    ino
}

// The sum of disk block `b`, worked out here over every word.
fn sum_of(inout fs: Fs[MemStore], b: Word) -> Word {
    let s = fs.store.load(b).unwrap();
    let mut sum = 0;
    for i in 0..BLOCK_WORDS {
        sum = step(sum, fs.store.word(s, i));
    }
    sum
}

// The sum inode `ino`'s first extent records for its first block.
fn first_sum(inout fs: Fs[MemStore], ino: Word) -> Word {
    let mut firsts = [0; EXTENTS];
    let mut es = [no_extent(); EXTENTS];
    assert(extents(inout fs, ino, inout firsts, inout es) > 0);
    es[0].sums[0]
}

// Write `n` trytes `t` from tryte `at` of file block `fb`, the rest of the
// block kept: the Rust's `write_block(.., false, |st, s| set_at(st, s,
// at, &[t; n]))`.
fn write_part(inout fs: Fs[MemStore], ino: Word, fb: Word, at: Word, n: Word, t: Tryte) -> Result[Word, Word] {
    let w = fs.write_begin(ino, fb, false)?;
    fs.store.fill_trytes(w.slot, at, n, t);
    fs.write_end(w)
}

#[test]
fn a_written_block_carries_its_sum() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 1);
    fs.commit().unwrap();
    let b = fs.bmap(f, 0).unwrap();
    let s = fs.store.load(b).unwrap();
    let sum = fs.data_sum(s);
    assert_eq(sum, sum_of(inout fs, b)); // data_sum counts every word
    assert(sum != 0); // precondition: a block of 1s does not sum to 0
    assert_eq(first_sum(inout fs, f), sum);
    ok(inout fs);
}

// A block the store has no room for, as the file server has no page for
// its window, fails the read with E_NOMEM, which the file server answers
// and httpd turns into a 503 (#305), not E_IO; and leaves nothing behind,
// so that it reads once there is room.
#[test]
fn a_block_the_store_has_no_room_for_fails_its_read_with_e_nomem() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 1);
    fs.commit().unwrap();
    let b = fs.bmap(f, 0).unwrap();
    fs.store.starve(b);
    assert(fs.read_at(f, 0) == Err(E_NOMEM));
    fs.store.feed();
    let at0 = match fs.read_at(f, 0) {
        Ok(Span::At(_, at)) => at == 0,
        _ => false,
    };
    assert(at0);
    ok(inout fs);
}

#[test]
fn an_overwrite_goes_to_a_fresh_block_and_frees_the_old() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 1);
    fs.commit().unwrap();
    let old = fs.bmap(f, 0).unwrap();
    put(inout fs, f, 0, 2, PAGE).unwrap();
    fs.commit().unwrap();
    let new = fs.bmap(f, 0).unwrap();
    assert(new != old); // the committed block is not written over
    assert(fs.store.all(old, 0, PAGE, 1)); // the old block keeps the old data
    assert(fs.store.all(new, 0, PAGE, 2));
    // The older superblock's tree still has the old block.
    assert(fs.is_held(old) && fs.in_use(old));
    fs.create(ROOT_INO, "g", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert(!fs.in_use(old)); // free once no superblock names a tree that has it
    ok(inout fs);
}

#[test]
fn a_block_written_twice_in_one_call_stays_where_it_is() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 1);
    fs.commit().unwrap();
    let old = fs.bmap(f, 0).unwrap();
    let first = put(inout fs, f, 0, 2, PAGE).unwrap();
    let second = put(inout fs, f, 0, 3, PAGE).unwrap();
    assert(first != old); // precondition: the first write copies
    assert_eq(second, first); // a block of this call is written in place
    fs.commit().unwrap();
    assert(fs.store.all(second, 0, PAGE, 3));
    let want = sum_of(inout fs, second);
    assert_eq(first_sum(inout fs, f), want); // the sum is the last write's
    ok(inout fs);
}

#[test]
fn a_partial_write_keeps_the_rest_of_the_block() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 1);
    fs.commit().unwrap();
    let b = write_part(inout fs, f, 0, 100, 10, 2).unwrap();
    fs.commit().unwrap();
    assert(fs.store.all(b, 0, 100, 1));
    assert(fs.store.all(b, 100, 110, 2));
    assert(fs.store.all(b, 110, PAGE, 1));
    let want = sum_of(inout fs, b);
    assert_eq(first_sum(inout fs, f), want);
    ok(inout fs);
}

#[test]
fn a_file_rewritten_from_the_start_lies_in_one_run() {
    let mut fs = new(200);
    let f = file(inout fs, "f", 30);
    fs.commit().unwrap();
    let mut was = [0; 30];
    for fb in 0..30 {
        was[fb] = fs.bmap(f, fb).unwrap();
    }
    for fb in 0..30 {
        put(inout fs, f, fb, -1, PAGE).unwrap();
        fs.commit().unwrap();
    }
    let first = fs.bmap(f, 0).unwrap();
    for fb in 0..30 {
        let b = fs.bmap(f, fb).unwrap();
        assert(b != was[fb]); // file block fb moved
        assert_eq(b, first + fb); // and follows the one before it
    }
    assert_eq(count_extents(inout fs, f), (30 + EXT_MAX - 1) / EXT_MAX);
    ok(inout fs);
}

#[test]
fn a_split_keeps_each_pieces_birth_and_sums() {
    let mut fs = new(60);
    let c = fs.this_commit();
    let f = file(inout fs, "f", 5);
    fs.commit().unwrap();
    assert_eq(fs.this_commit(), c + 1);
    put(inout fs, f, 2, 9, PAGE).unwrap();
    fs.commit().unwrap();
    let mut firsts = [0; EXTENTS];
    let mut es = [no_extent(); EXTENTS];
    let n = extents(inout fs, f, inout firsts, inout es);
    // (first, len, birth): (0, 2, c), (2, 1, c + 1), (3, 2, c).
    assert_eq(n, 3);
    let shape = [(0, 2, c), (2, 1, c + 1), (3, 2, c)];
    for i in 0..3 {
        assert_eq(firsts[i], shape[i].0);
        assert_eq(es[i].len, shape[i].1);
        assert_eq(es[i].birth, shape[i].2);
    }
    for k in 0..n {
        let e = es[k];
        for i in 0..e.len {
            let b = e.start + i;
            assert_eq(e.sums[i], sum_of(inout fs, b)); // file block firsts[k] + i
            assert_eq(fs.bmap(f, firsts[k] + i).unwrap(), b);
        }
    }
    let after = fs.bmap(f, 3).unwrap();
    assert(fs.store.all(after, 0, PAGE, 4)); // the piece after keeps its data
    ok(inout fs);
}

#[test]
fn a_partial_write_over_damaged_data_fails_and_changes_nothing() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 1);
    fs.commit().unwrap();
    let b = fs.bmap(f, 0).unwrap();
    let mut image = fs.store.image();
    image.flip(b, 5);
    let mut fs = Fs::new(image);
    fs.mount().unwrap(); // a mount reads no data
    let written = write_part(inout fs, f, 0, 0, 10, 2);
    // Copying it would give damaged data a good sum.
    assert(written == Err(E_IO));
    assert(!fs.changed()); // nothing changed before the check
    // A whole block reads nothing of the old one, so has nothing to check.
    let b2 = put(inout fs, f, 0, 2, PAGE).unwrap();
    assert(b2 != b);
}

// A disk that answers a second read of one block with other data: a read
// gone wrong after the first, good one.
struct Flaky {
    disk: MemStore,
    block: Word,
    loads: Word,
}

impl Store for Flaky {
    fn load(inout self, b: Word) -> Result[Word, Word] {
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
    fn zeros(inout self, b: Word) -> Result[Word, Word] {
        self.disk.zeros(b)
    }
    fn word(self, s: Word, i: Word) -> Word {
        self.disk.word(s, i)
    }
    fn set_word(inout self, s: Word, i: Word, w: Word) {
        self.disk.set_word(s, i, w)
    }
    fn copy_to(inout self, s: Word, to: Word) -> Result[Word, Word] {
        self.disk.copy_to(s, to)
    }
    fn forget(inout self, b: Word) {
        self.disk.forget(b)
    }
    fn checked(self, s: Word) -> bool {
        self.disk.checked(s)
    }
    fn set_checked(inout self, s: Word) {
        self.disk.set_checked(s)
    }
    fn set_node(inout self, s: Word) {
        self.disk.set_node(s)
    }
    fn set_seq(inout self, seq: Word) {
        self.disk.set_seq(seq)
    }
    fn flush(inout self) -> Result[(), Word] {
        self.disk.flush()
    }
    fn discard(inout self) {
        self.disk.discard()
    }
}

#[test]
fn a_partial_write_copies_the_data_it_checked() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 3);
    fs.commit().unwrap();
    let old = fs.bmap(f, 1).unwrap();
    let mut fs = Fs::new(Flaky { disk: fs.store.image(), block: old, loads: 0 });
    fs.mount().unwrap();
    let w = fs.write_begin(f, 1, false).unwrap();
    fs.store.disk.fill_trytes(w.slot, 0, 3, 5);
    let b = fs.write_end(w).unwrap();
    assert(fs.store.disk.all(b, 0, 3, 5));
    // The copy is of the block as its sum was checked, read once.
    assert(fs.store.disk.all(b, 3, PAGE, 2));
}

// `fs`'s disk with word `word` of disk block `b` damaged, mounted afresh:
// a mount reads no data block, so nothing has checked it.
fn damaged(fs: Fs[MemStore], b: Word, word: Word) -> Fs[MemStore] {
    let mut image = fs.store.image();
    image.flip(b, word);
    let mut again = Fs::new(image);
    again.mount().unwrap();
    again
}

#[test]
fn a_damaged_data_block_reads_as_e_io() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 3);
    fs.commit().unwrap();
    let b = fs.bmap(f, 1).unwrap();
    let mut fs = damaged(fs, b, 5);
    assert_eq(fs.bad_block, NO_BLOCK); // precondition: nothing is wrong yet
    assert(fs.read_block(f, 1) == Err(E_IO));
    assert_eq(fs.bad_block, b); // the block that failed is named
    let fbs = [0, 2];
    for i in 0..2 {
        let fb = fbs[i];
        let s = fs.read_block(f, fb).unwrap().expect("a block of the file");
        let b = fs.bmap(f, fb).unwrap();
        assert(fs.store.all(b, 0, PAGE, (fb + 1) as Tryte));
        assert(fs.store.checked(s));
    }
    // It does not read as good the second time.
    assert(fs.read_block(f, 1) == Err(E_IO));
}

#[test]
fn a_partial_write_over_damage_fails_and_a_whole_one_replaces_it() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 2);
    fs.commit().unwrap();
    let b = fs.bmap(f, 0).unwrap();
    let mut fs = damaged(fs, b, 5);
    let partial = write_part(inout fs, f, 0, 0, 3, 7);
    assert(partial == Err(E_IO));
    assert_eq(fs.bad_block, b); // the copy's check names the block too
    fs.abort();
    // After the abort the old block is still the file's.
    assert_eq(fs.bmap(f, 0).unwrap(), b);
    let new = put(inout fs, f, 0, 2, PAGE).unwrap();
    assert(new != b);
    fs.commit().unwrap();
    // Read from the disk, not from a slot the write left checked.
    let mut again = remount(fs);
    // The replacement's sum is recorded.
    assert(again.read_block(f, 0).unwrap().is_some());
    assert(again.store.all(new, 0, PAGE, 2));
    ok(inout fs);
}

#[test]
fn a_fill_that_fails_changes_no_extent() {
    // The block is filled and summed before its extent changes, so that
    // one tree update carries the sum. A fill that fails must then leave
    // the extents as they were, for a block of this call (written again
    // in place), a committed one (copied) and a hole (a new extent), and
    // the abort the call ends with leaves the file as committed. Here a
    // fill that fails is a write_begin, a fill, and no write_end.
    let mut fs = new(40);
    let f = file(inout fs, "f", 2);
    fs.commit().unwrap();
    put(inout fs, f, 1, 5, PAGE).unwrap(); // block 1 is fresh now
    let mut firsts = [0; EXTENTS];
    let mut es = [no_extent(); EXTENTS];
    let n = extents(inout fs, f, inout firsts, inout es);
    // A block of this call, a committed block, a hole.
    let fbs = [1, 0, 4];
    for i in 0..3 {
        let w = fs.write_begin(f, fbs[i], false).unwrap();
        fs.store.fill_trytes(w.slot, 0, 3, 9);
        // The fill fails, as the Rust's does with E_FAULT: write_end is
        // not called.
        let mut now_firsts = [0; EXTENTS];
        let mut now_es = [no_extent(); EXTENTS];
        let m = extents(inout fs, f, inout now_firsts, inout now_es);
        // A failed fill changed no extent.
        assert_eq(m, n);
        for k in 0..n {
            assert_eq(now_firsts[k], firsts[k]);
            assert(now_es[k] == es[k]);
        }
    }
    fs.abort();
    for fb in 0..2 {
        let s = fs.read_block(f, fb).unwrap().expect("a block of the file");
        let b = fs.bmap(f, fb).unwrap();
        assert(fs.store.all(b, 0, PAGE, (fb + 1) as Tryte)); // block fb as committed
        assert(fs.store.checked(s));
    }
    assert(fs.read_block(f, 4) == Ok(None)); // still a hole
    ok(inout fs);
}

#[test]
fn a_hole_reads_as_zeros_and_has_no_sum() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 0);
    put(inout fs, f, 3, 1, PAGE).unwrap();
    fs.commit().unwrap();
    for fb in 0..3 {
        assert(fs.read_block(f, fb) == Ok(None)); // block fb is a hole
        let (b, sum) = fs.bmap_sum(f, fb).unwrap();
        assert_eq(b, NO_BLOCK);
        assert_eq(sum, 0);
    }
    let (b, sum) = fs.bmap_sum(f, 3).unwrap();
    assert_eq(b, fs.bmap(f, 3).unwrap());
    assert_eq(sum, sum_of(inout fs, b));
    assert(fs.read_block(f, 3).unwrap().is_some());
    assert_eq(fs.bad_block, NO_BLOCK);
}

// What block `fb` should be, and its sum, from the extents as the tree
// has them: the Rust's `want` closure.
fn want_of(firsts: [Word], es: [Extent], fb: Word) -> (Word, Word) {
    for k in 0..firsts.len() {
        if firsts[k] <= fb && fb < firsts[k] + es[k].len {
            return (es[k].start + fb - firsts[k], es[k].sums[fb - firsts[k]]);
        }
    }
    (NO_BLOCK, 0)
}

#[test]
fn bmap_sums_answers_a_run_of_blocks_across_extents_and_holes() {
    // Extents [0, 1), [1, 2) and [2, 4) side by side (a rewrite of block 1
    // splits the first file's one), holes at 4 and 5, then [6, 7) and a
    // hole past the end: every way a run can start, end and cross.
    let mut fs = new(60);
    let f = file(inout fs, "f", 4);
    fs.commit().unwrap();
    put(inout fs, f, 1, 7, PAGE).unwrap();
    put(inout fs, f, 6, 8, PAGE).unwrap();
    set_size(inout fs, f, 7 * PAGE);
    fs.commit().unwrap();
    let mut firsts = [0; EXTENTS];
    let mut es = [no_extent(); EXTENTS];
    let n = extents(inout fs, f, inout firsts, inout es);
    // Precondition: the extents the test is about.
    assert_eq(n, 4);
    let want_firsts = [0, 1, 2, 6];
    for k in 0..4 {
        assert_eq(firsts[k], want_firsts[k]);
    }
    let runs = [(0, 9), (1, 3), (3, 4), (4, 2), (5, 2), (7, 3), (2, 1)];
    for r in 0..7 {
        let (fb, m) = runs[r];
        let mut blocks = [-77; 9];
        let mut sums = [-77; 9];
        fs.bmap_sums(f, fb, inout blocks[0..m], inout sums[0..m]).unwrap();
        for j in 0..m {
            let (b, sum) = want_of(firsts[0..n], es[0..n], fb + j);
            assert_eq(blocks[j], b); // m blocks from fb
            assert_eq(sums[j], sum);
        }
    }
    ok(inout fs);
}

// A store that counts the sums of whole data blocks, the way data_sum
// asks for them: skipping no word.
struct Counting {
    disk: MemStore,
    sums: UnsafeCell[Word],
}

impl Store for Counting {
    fn load(inout self, b: Word) -> Result[Word, Word] {
        self.disk.load(b)
    }
    fn zeros(inout self, b: Word) -> Result[Word, Word] {
        self.disk.zeros(b)
    }
    fn word(self, s: Word, i: Word) -> Word {
        self.disk.word(s, i)
    }
    fn set_word(inout self, s: Word, i: Word, w: Word) {
        self.disk.set_word(s, i, w)
    }
    fn sum_words(self, s: Word, n: Word, skip: Word) -> Word {
        if n == BLOCK_WORDS && skip == BLOCK_WORDS {
            // SAFETY: one hart, and the count is this store's own.
            unsafe {
                *self.sums.get() += 1;
            }
        }
        self.disk.sum_words(s, n, skip)
    }
    fn copy_to(inout self, s: Word, to: Word) -> Result[Word, Word] {
        self.disk.copy_to(s, to)
    }
    fn forget(inout self, b: Word) {
        self.disk.forget(b)
    }
    fn checked(self, s: Word) -> bool {
        self.disk.checked(s)
    }
    fn set_checked(inout self, s: Word) {
        self.disk.set_checked(s)
    }
    fn set_node(inout self, s: Word) {
        self.disk.set_node(s)
    }
    fn set_seq(inout self, seq: Word) {
        self.disk.set_seq(seq)
    }
    fn flush(inout self) -> Result[(), Word] {
        self.disk.flush()
    }
    fn discard(inout self) {
        self.disk.discard()
    }
}

fn sums_of(fs: Fs[Counting]) -> Word {
    // SAFETY: as in Counting::sum_words.
    unsafe { *fs.store.sums.get() }
}

#[test]
fn a_data_block_is_summed_once_per_load() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 2);
    fs.commit().unwrap();
    let mut fs = Fs::new(Counting { disk: fs.store.image(), sums: UnsafeCell::new(0) });
    fs.mount().unwrap();
    for _ in 0..3 {
        assert(fs.read_block(f, 1).unwrap().is_some());
    }
    assert_eq(sums_of(fs), 1); // three reads of one block, one sum
    assert(fs.read_block(f, 0).unwrap().is_some());
    assert_eq(sums_of(fs), 2); // another block is another sum
    // A partial write of a block read and checked checks nothing again:
    // the one sum it takes is the new block's, for its extent.
    let w = fs.write_begin(f, 1, false).unwrap();
    fs.store.disk.fill_trytes(w.slot, 0, 3, 5);
    fs.write_end(w).unwrap();
    // The old block, checked already, is not summed again.
    assert_eq(sums_of(fs), 3);
}

#[test]
fn a_node_that_fails_its_sum_names_its_block() {
    let mut fs = new(40);
    file(inout fs, "f", 1);
    fs.commit().unwrap();
    let root = fs.root;
    // A word of the root's first item's key, as tests/test_fs.py damages it.
    let mut image = fs.store.image();
    image.flip(root, N_ITEMS + 2);
    let mut again = Fs::new(image);
    assert_eq(again.bad_block, NO_BLOCK); // precondition: nothing is wrong yet
    // The mount may fall back to the older superblock's tree and succeed;
    // it has found the root damaged on the way.
    let _ = again.mount();
    assert_eq(again.bad_block, root); // a node that fails its own sum is named
}

// A store that counts loads, node or data, to see what a read costs.
pub struct Loads {
    pub disk: MemStore,
    pub n: Word,
}

impl Store for Loads {
    fn load(inout self, b: Word) -> Result[Word, Word] {
        self.n += 1;
        self.disk.load(b)
    }
    fn zeros(inout self, b: Word) -> Result[Word, Word] {
        self.disk.zeros(b)
    }
    fn word(self, s: Word, i: Word) -> Word {
        self.disk.word(s, i)
    }
    fn set_word(inout self, s: Word, i: Word, w: Word) {
        self.disk.set_word(s, i, w)
    }
    fn sum_words(self, s: Word, n: Word, skip: Word) -> Word {
        self.disk.sum_words(s, n, skip)
    }
    fn copy_to(inout self, s: Word, to: Word) -> Result[Word, Word] {
        self.disk.copy_to(s, to)
    }
    fn forget(inout self, b: Word) {
        self.disk.forget(b)
    }
    fn checked(self, s: Word) -> bool {
        self.disk.checked(s)
    }
    fn set_checked(inout self, s: Word) {
        self.disk.set_checked(s)
    }
    fn set_node(inout self, s: Word) {
        self.disk.set_node(s)
    }
    fn set_seq(inout self, seq: Word) {
        self.disk.set_seq(seq)
    }
    fn flush(inout self) -> Result[(), Word] {
        self.disk.flush()
    }
    fn discard(inout self) {
        self.disk.discard()
    }
}

#[test]
fn a_checked_block_read_again_takes_no_tree_lookup() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 2);
    fs.commit().unwrap();
    let mut fs = Fs::new(Loads { disk: fs.store.image(), n: 0 });
    fs.mount().unwrap();
    let before = fs.store.n;
    assert(fs.read_block(f, 1).unwrap().is_some());
    assert(fs.store.n - before >= 2); // precondition: the first read looked in the tree
    let before = fs.store.n;
    assert(fs.read_block(f, 1).unwrap().is_some());
    // A checked block is loaded, and no node with it.
    assert_eq(fs.store.n - before, 1);
}

#[test]
fn a_node_not_the_one_its_parent_names_is_named() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 1);
    fs.commit().unwrap();
    let mut fs = remount(fs);
    let root = fs.root;
    // Precondition: the root table records this root's sum.
    assert_eq(root, fs.live.root);
    // Read and checked at the mount, so its own sum is not asked again:
    // what is left to find is a sound node that is not the one the root
    // table names, as a misplaced write leaves it.
    let s = fs.node(root).unwrap();
    let sum = fs.store.word(s, N_SUM);
    fs.store.set_word(s, N_SUM, if sum > 0 { sum - 1 } else { sum + 1 });
    assert_eq(fs.bad_block, NO_BLOCK); // precondition: nothing is wrong yet
    assert(fs.bmap_sum(f, 0) == Err(E_IO));
    // The node that is not its parent's is named.
    assert_eq(fs.bad_block, root);
}

// File block `fb` of inode `ino` as a read finds it once the windows
// holding the file's blocks were taken and read again: each of them
// unchecked first (the extents as the tree has them say which), so that
// the read checks what it loads against the sum it is given, from the
// tree or from the extent cache. Its slot, which is its block, or None
// for a hole; the Rust's gives its trytes.
pub fn read_afresh(inout fs: Fs[MemStore], ino: Word, fb: Word) -> Result[Option[Word], Word] {
    let mut firsts = [0; EXTENTS];
    let mut es = [no_extent(); EXTENTS];
    let n = extents(inout fs, ino, inout firsts, inout es);
    for k in 0..n {
        for b in es[k].start..es[k].start + es[k].len {
            fs.store.uncheck(b);
        }
    }
    fs.read_block(ino, fb)
}

// Whether read_afresh finds block `fb` all trytes `t`.
fn afresh_all(inout fs: Fs[MemStore], ino: Word, fb: Word, t: Tryte) -> bool {
    match read_afresh(inout fs, ino, fb) {
        Ok(Some(s)) => fs.store.all(s, 0, PAGE, t),
        _ => false,
    }
}

#[test]
fn a_block_not_read_yet_in_a_cached_extent_takes_no_tree_lookup() {
    // The extent a read found keeps its blocks' sums, so the next block
    // of it, loaded for the first time, is checked with no walk down the
    // tree for its sum.
    let mut fs = new(40);
    let f = file(inout fs, "f", 3);
    fs.commit().unwrap();
    assert_eq(count_extents(inout fs, f), 1); // precondition: one extent
    let mut fs = Fs::new(Loads { disk: fs.store.image(), n: 0 });
    fs.mount().unwrap();
    assert(fs.read_block(f, 0).unwrap().is_some());
    let b1 = fs.bmap(f, 1).unwrap();
    assert(!fs.store.disk.checked(b1)); // precondition: block 1 not read yet
    let before = fs.store.n;
    assert(fs.read_block(f, 1).unwrap().is_some());
    // The block is loaded, and no node with it.
    assert_eq(fs.store.n - before, 1);
}

#[test]
fn a_block_found_through_the_extent_cache_is_still_checked() {
    let mut fs = new(40);
    let f = file(inout fs, "f", 3);
    fs.commit().unwrap();
    let b = fs.bmap(f, 1).unwrap();
    let mut fs = damaged(fs, b, 5);
    // Block 0 is sound, and its extent cached.
    assert(fs.read_block(f, 0).unwrap().is_some());
    assert(fs.read_block(f, 1) == Err(E_IO)); // the cached sum is the extent's
    assert_eq(fs.bad_block, b);
}

#[test]
fn a_cached_extent_is_forgotten_when_its_blocks_or_sums_change() {
    // Each change leaves a block's number or its sum other than a read
    // before it cached. The read after it, the block unchecked, must find
    // the new trytes and check them against the new sum: a sum kept from
    // before would fail them, a block kept from before would be the old.
    let mut fs = new(40);
    let f = file(inout fs, "f", 3); // uncommitted: its blocks are this call's
    assert(afresh_all(inout fs, f, 1, 2));
    let b = fs.bmap(f, 1).unwrap();
    // Precondition: written again in place.
    assert(put(inout fs, f, 1, 7, PAGE) == Ok(b));
    assert(afresh_all(inout fs, f, 1, 7)); // a block of this call written again

    fs.commit().unwrap();
    assert(afresh_all(inout fs, f, 0, 1));
    // Precondition: copied to a fresh block.
    assert(put(inout fs, f, 1, 8, PAGE) != Ok(b));
    let split = [(0, 1), (1, 8), (2, 3)];
    for i in 0..3 {
        // An overwrite's split: block fb.
        assert(afresh_all(inout fs, f, split[i].0, split[i].1 as Tryte));
    }

    fs.commit().unwrap();
    assert(read_afresh(inout fs, f, 2).unwrap().is_some());
    write_part(inout fs, f, 2, 0, 3, 5).unwrap();
    // A partial write.
    let s = read_afresh(inout fs, f, 2).unwrap().expect("a block of the file");
    assert(fs.store.all(s, 0, 3, 5) && fs.store.all(s, 3, PAGE, 3));

    fs.commit().unwrap();
    put(inout fs, f, 0, 9, PAGE).unwrap();
    assert(afresh_all(inout fs, f, 0, 9));
    fs.abort();
    assert(afresh_all(inout fs, f, 0, 1)); // an abort

    assert(read_afresh(inout fs, f, 1).unwrap().is_some());
    fs.truncate(f).unwrap();
    for fb in 0..3 {
        assert(read_afresh(inout fs, f, fb) == Ok(None)); // a truncation: block fb
    }
    fs.commit().unwrap();
    ok(inout fs);
}

const RUNS: Word = 15;

// Every run of blocks of file `f` from 0 to 5, of 1 to 6 - fb blocks: the
// blocks and sums bmap_sums gives, into `out`, 5 a run. The Rust's
// `runs` closure.
fn runs(inout fs: Fs[MemStore], f: Word, inout out: [Word; 150]) {
    let mut r = 0;
    for fb in 0..6 {
        for n in 1..6 - fb {
            let mut blocks = [-77; 5];
            let mut sums = [-77; 5];
            fs.bmap_sums(f, fb, inout blocks[0..n], inout sums[0..n]).unwrap();
            for j in 0..5 {
                out[10 * r + j] = blocks[j];
                out[10 * r + 5 + j] = sums[j];
            }
            r += 1;
        }
    }
    assert_eq(r, RUNS);
}

#[test]
fn bmap_sums_answers_the_same_from_the_extent_cache() {
    // One file of three extents, asked for every run of blocks twice: the
    // first time on a fresh mount, so from the tree, the second with each
    // extent cached by the first.
    let mut fs = new(60);
    let f = file(inout fs, "f", 4);
    fs.commit().unwrap();
    put(inout fs, f, 1, 7, PAGE).unwrap();
    fs.commit().unwrap();
    assert_eq(count_extents(inout fs, f), 3); // precondition: three extents
    let mut fs = remount(fs);
    let mut cold = [0; 150];
    let mut fresh = remount(fs);
    runs(inout fresh, f, inout cold);
    fs.read_block(f, 0).unwrap();
    fs.read_block(f, 1).unwrap();
    fs.read_block(f, 3).unwrap();
    let mut warm = [0; 150];
    runs(inout fs, f, inout warm);
    for i in 0..150 {
        assert_eq(warm[i], cold[i]);
    }
}
