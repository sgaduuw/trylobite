// crates/tryfs/src/inline_tests.rs: small files kept inline, written and
// read through write_at and read_at, which hide whether a file is inline
// or in blocks, and moved to a block when a write takes them past
// INLINE_MAX.
//
// The Rust's trytes are Vecs; here what a file holds is described, not
// stored: a `Data` gives tryte i of a run, and `Seg`s say which run is
// where in a file, zeros elsewhere. write_at's closure is the fill
// written out between write_at_begin and write_at_end (inline.tst).

use layout::PAGE;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
use layout::NO_BLOCK;
use layout::INLINE_MAX;
use layout::FS_MAX_BLOCKS;
use layout::E_IO;
use layout::E_FBIG;
use layout::E_NOSPC;
use data_tests::Loads;
use fs::Fs;
use fs::Time;
use inline::Span;
use key::Key;
use mem::MemStore;
use mem::join;
use store::Store;
use common::new;
use common::ok;
use common::remount;
use common::put;
use common::count_extents;
use common::extents;
use common::no_extent;
use common::inline_of;
use common::numbered;
use common::err_of;
use common::EXTENTS;
use common::VALUE_WORDS;
use key::NAME_LEN;

// A run of trytes, tryte i of it `at(i)`: `t` each (Same), the Rust's
// `pattern` (Pattern), or i % t - t / 2 (Cycle).
#[derive(Copy, Clone)]
struct Data {
    kind: Word,
    t: Word,
}

const SAME: Word = 0;
const PATTERN: Word = 1;
const CYCLE: Word = 2;

impl Data {
    fn at(self, i: Word) -> Tryte {
        if self.kind == SAME {
            self.t as Tryte
        } else if self.kind == PATTERN {
            // `n` trytes that differ from one another, in the balanced
            // range.
            ((i * 7919 + 13) % PAGE - PAGE / 2) as Tryte
        } else {
            (i % self.t - self.t / 2) as Tryte
        }
    }
}

fn same(t: Word) -> Data {
    Data { kind: SAME, t: t }
}

fn pattern() -> Data {
    Data { kind: PATTERN, t: 0 }
}

// Run `d` in a file from position `lo` to `hi`, its tryte 0 at `lo`.
#[derive(Copy, Clone)]
struct Seg {
    lo: Word,
    hi: Word,
    d: Data,
}

// Write `n` trytes of `d` at `pos` of file `ino` as a caller does: through
// write_at, no further than a block's end a call, then its size.
fn write(inout fs: Fs[MemStore], ino: Word, pos: Word, d: Data, n: Word) -> Result[(), Word] {
    let mut buf: [Tryte; PAGE] = [0; PAGE];
    let mut done = 0;
    while done < n {
        let at = pos + done;
        let m = (PAGE - at % PAGE).min(n - done);
        for k in 0..m {
            buf[k] = d.at(done + k);
        }
        let w = fs.write_at_begin(ino, at, m)?;
        fs.store.set_trytes_at(w.slot, w.at, buf[0..m]);
        fs.write_at_end(w)?;
        done += m;
    }
    let mut node = fs.iget(ino)?;
    node.size = node.size.max(pos + n);
    fs.iput(node)
}

// What file position `i` should hold, by the segments.
fn want_at(segs: [Seg], i: Word) -> Tryte {
    for k in 0..segs.len() {
        if segs[k].lo <= i && i < segs[k].hi {
            return segs[k].d.at(i - segs[k].lo);
        }
    }
    0
}

// Whether file `ino`'s trytes, read through read_at as a caller reads (to
// the end of a block, or of the file, a call), are `size` of them and
// what `segs` say. The Rust's `read(..).unwrap() == want`.
fn reads_as(inout fs: Fs[MemStore], ino: Word, segs: [Seg], size: Word) -> bool {
    let got = fs.iget(ino).unwrap().size;
    if got != size {
        return false;
    }
    let mut pos = 0;
    while pos < size {
        let n = (PAGE - pos % PAGE).min(size - pos);
        match fs.read_at(ino, pos).unwrap() {
            Span::Zeros => {
                for k in 0..n {
                    if want_at(segs, pos + k) != 0 {
                        return false;
                    }
                }
            }
            // A MemStore's slot is its block.
            Span::At(s, i) => {
                for k in 0..n {
                    if fs.store.tryte(s, i + k) != want_at(segs, pos + k) {
                        return false;
                    }
                }
            }
        }
        pos += n;
    }
    true
}

// Whether file `ino` reads as `n` trytes of `d`.
fn reads(inout fs: Fs[MemStore], ino: Word, d: Data, n: Word) -> bool {
    let segs = [Seg { lo: 0, hi: n, d: d }];
    reads_as(inout fs, ino, segs[..], n)
}

fn file(inout fs: Fs[MemStore], name: [Tryte]) -> Word {
    fs.create(ROOT_INO, name, T_FILE, MODE_FILE).unwrap().ino
}

// How many words inode `ino`'s inline value has, -1 for none.
fn inline_words(inout fs: Fs[MemStore], ino: Word) -> Word {
    let mut v = [0; VALUE_WORDS];
    inline_of(inout fs, ino, inout v)
}

#[test]
fn a_small_file_is_inline_and_takes_no_block() {
    let data = pattern();
    // The same calls on two disks, one writing the trytes and one only
    // the size: what the data takes is the difference.
    let mut fs = new(40);
    let mut bare = new(40);
    let f = file(inout fs, "f");
    assert_eq(file(inout bare, "f"), f);
    fs.commit().unwrap();
    bare.commit().unwrap();
    write(inout fs, f, 0, data, 100).unwrap();
    let mut node = bare.iget(f).unwrap();
    node.size = 100;
    bare.iput(node).unwrap();
    fs.commit().unwrap();
    bare.commit().unwrap();
    ok(inout fs);

    let mut words = [0; VALUE_WORDS];
    assert_eq(inline_of(inout fs, f, inout words), 34); // ceil(100 / 3) words
    // Word 0 holds trytes 0, 1, 2, low first.
    assert_eq(words[0], join([data.at(0), data.at(1), data.at(2)]));
    // The last word's spare trytes are 0.
    assert_eq(words[33], join([data.at(99), 0, 0]));
    assert_eq(count_extents(inout fs, f), 0); // no extent beside it
    assert_eq(fs.free_blocks(), bare.free_blocks()); // the data took no block
    assert(reads(inout fs, f, data, 100));
    let mut fs = remount(fs);
    assert(reads(inout fs, f, data, 100)); // it reads back after a remount
}

#[test]
fn a_file_of_inline_max_is_inline_and_one_more_is_not() {
    let mut fs = new(40);
    let a = file(inout fs, "a");
    let b = file(inout fs, "b");
    write(inout fs, a, 0, pattern(), INLINE_MAX).unwrap();
    write(inout fs, b, 0, pattern(), INLINE_MAX + 1).unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(inline_words(inout fs, a), INLINE_MAX / 3);
    assert_eq(count_extents(inout fs, a), 0);
    assert_eq(inline_words(inout fs, b), -1); // one tryte more is not inline
    let mut firsts = [0; EXTENTS];
    let mut es = [no_extent(); EXTENTS];
    assert_eq(extents(inout fs, b, inout firsts, inout es), 1);
    assert_eq(es[0].len, 1); // but in one block
    let mut fs = remount(fs);
    assert(reads(inout fs, a, pattern(), INLINE_MAX));
    assert(reads(inout fs, b, pattern(), INLINE_MAX + 1));
}

#[test]
fn a_write_past_inline_max_moves_the_file_to_a_block_and_keeps_it() {
    let mut fs = new(40);
    let f = file(inout fs, "f");
    write(inout fs, f, 0, same(1), 2000).unwrap();
    fs.commit().unwrap();
    assert(inline_words(inout fs, f) >= 0); // precondition: the file is inline
    // One call: the move and the write in the same transaction.
    let w = fs.write_at_begin(f, 1900, 300).unwrap();
    fs.store.fill_trytes(w.slot, w.at, 300, 2);
    fs.write_at_end(w).unwrap();
    let mut node = fs.iget(f).unwrap();
    node.size = 2200;
    fs.iput(node).unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(inline_words(inout fs, f), -1); // the inline item is gone
    assert_eq(count_extents(inout fs, f), 1);
    let (b, sum) = fs.bmap_sum(f, 0).unwrap();
    let s = fs.store.load(b).unwrap();
    assert_eq(fs.data_sum(s), sum); // the block's recorded sum is its data's
    let want = [Seg { lo: 0, hi: 1900, d: same(1) }, Seg { lo: 1900, hi: 2200, d: same(2) }];
    let mut fs = remount(fs);
    assert(reads_as(inout fs, f, want[..], 2200));
}

#[test]
fn a_write_past_the_first_block_moves_the_file_and_keeps_both() {
    // The move writes block 0 and this write another, so the call writes
    // two blocks: the inline trytes must reach block 0 all the same.
    let mut fs = new(40);
    let f = file(inout fs, "f");
    write(inout fs, f, 0, same(1), 50).unwrap();
    fs.commit().unwrap();
    write(inout fs, f, PAGE + 3, same(2), 4).unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(inline_words(inout fs, f), -1);
    let want = [Seg { lo: 0, hi: 50, d: same(1) }, Seg { lo: PAGE + 3, hi: PAGE + 7, d: same(2) }];
    let mut again = remount(fs);
    assert(reads_as(inout again, f, want[..], PAGE + 7));
}

#[test]
fn a_gap_in_an_inline_file_reads_as_zeros() {
    let mut fs = new(40);
    let f = file(inout fs, "f");
    write(inout fs, f, 0, same(3), 10).unwrap();
    write(inout fs, f, 500, same(4), 10).unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(inline_words(inout fs, f), 170); // inline, of ceil(510 / 3) words
    // The gap reads as zeros.
    let want = [Seg { lo: 0, hi: 10, d: same(3) }, Seg { lo: 500, hi: 510, d: same(4) }];
    assert(reads_as(inout fs, f, want[..], 510));
    // Past the inline words: zeros.
    assert(fs.read_at(f, 600) == Ok(Span::Zeros));
}

#[test]
fn truncating_an_inline_file_frees_its_item() {
    let mut fs = new(40);
    let f = file(inout fs, "f");
    write(inout fs, f, 0, same(5), 100).unwrap();
    fs.commit().unwrap();
    fs.truncate(f).unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(inline_words(inout fs, f), -1); // the item went with the data
    assert_eq(fs.iget(f).unwrap().size, 0);

    // A file in blocks, emptied, is in neither, and its next small write
    // goes inline.
    let g = file(inout fs, "g");
    write(inout fs, g, 0, same(6), PAGE).unwrap();
    fs.commit().unwrap();
    assert_eq(count_extents(inout fs, g), 1); // precondition: a file in a block
    fs.truncate(g).unwrap();
    fs.commit().unwrap();
    assert(count_extents(inout fs, g) == 0 && inline_words(inout fs, g) == -1);
    write(inout fs, g, 0, same(7), 10).unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(inline_words(inout fs, g), 4);
    assert_eq(count_extents(inout fs, g), 0);
    assert(reads(inout fs, g, same(7), 10));
}

#[test]
fn removing_an_inline_file_frees_its_item() {
    let mut fs = new(40);
    let f = file(inout fs, "f");
    write(inout fs, f, 0, same(5), 100).unwrap();
    fs.commit().unwrap();
    fs.unlink(ROOT_INO, "f").unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(inline_words(inout fs, f), -1);
}

#[test]
fn a_damaged_leaf_with_inline_data_reads_as_e_io() {
    let mut fs = new(40);
    let f = file(inout fs, "f");
    write(inout fs, f, 0, pattern(), 100).unwrap();
    fs.commit().unwrap();
    let (leaf, at, n) = fs.find_value(Key::inline(f)).unwrap().expect("an inline item");
    assert_eq(n, 34);

    // On the disk: the leaf's own sum covers its inline data, so a mount
    // finds the leaf damaged.
    let mut image = fs.store.image();
    image.flip(leaf, at + 5);
    let mut again = Fs::new(image);
    let _ = again.mount(); // it may fall back to the older tree
    assert_eq(again.bad_block, leaf); // the mount names the leaf

    // Mounted, and the leaf read again from a disk that changed since, as
    // a window the file server dropped is: the read checks it again.
    let mut fs = remount(fs);
    assert(reads(inout fs, f, pattern(), 100)); // precondition: it reads whole
    let s = fs.node(leaf).unwrap();
    let was = fs.store.word(s, at + 5);
    fs.store.set_word(s, at + 5, was + 1);
    fs.store.uncheck(s);
    assert_eq(fs.bad_block, NO_BLOCK); // precondition: nothing is wrong yet
    assert(fs.read_at(f, 0) == Err(E_IO));
    assert_eq(fs.bad_block, leaf); // the leaf is named
}

#[test]
fn a_fresh_block_written_again_is_checked_first() {
    // A block this call wrote, read again from the disk (the file server
    // writes a fresh window early to make room) must be what was written
    // before it is written again: summing it as it is would bless trytes
    // the disk changed. The move to a block writes block 0 and the write
    // that caused it may write it again, in one call.
    let mut fs = new(40);
    let f = file(inout fs, "f");
    let b = put(inout fs, f, 0, 1, 30).unwrap();
    let s = fs.store.load(b).unwrap();
    let was = fs.store.word(s, 3);
    fs.store.set_word(s, 3, was + 1);
    fs.store.uncheck(s);
    assert_eq(fs.bad_block, NO_BLOCK); // precondition: nothing is wrong yet
    assert(put(inout fs, f, 0, 2, 5) == Err(E_IO));
    assert_eq(fs.bad_block, b); // the block is named
}

// A store that, when it next zeroes a block, drops a leaf and reads it
// back from a disk that gave one word wrong, and right again at the read
// after: what the file server's windows may do to a leaf between finding
// an inline value and copying it out, on a disk with a passing fault.
struct Drops {
    disk: MemStore,
    // The leaf and the word of it that reads wrong, until it does.
    leaf: Option[(Word, Word)],
    // Then the leaf, the word, its right value, and whether the wrong read
    // was loaded yet, until the leaf reads right again.
    fault: Option[(Word, Word, Word, bool)],
}

impl Drops {
    // The leaf's slot as read from the disk afresh, its word `word` now
    // `w`: unchecked, as a block just read is.
    fn reread(inout self, leaf: Word, word: Word, w: Word) -> Result[Word, Word] {
        let l = self.disk.load(leaf)?;
        self.disk.set_word(l, word, w);
        self.disk.uncheck(l);
        Ok(l)
    }
}

impl Store for Drops {
    fn load(inout self, b: Word) -> Result[Word, Word] {
        let fault = self.fault; // a copy: the bindings would borrow the field
        if let Some((leaf, word, good, seen)) = fault {
            if leaf == b {
                if !seen {
                    self.fault = Some((leaf, word, good, true));
                    return self.disk.load(b);
                }
                self.fault = None;
                return self.reread(b, word, good);
            }
        }
        self.disk.load(b)
    }
    fn zeros(inout self, b: Word) -> Result[Word, Word] {
        let s = self.disk.zeros(b)?;
        let dropping = self.leaf; // a copy, as in load
        if let Some((leaf, word)) = dropping {
            self.leaf = None;
            let l = self.disk.load(leaf)?;
            let good = self.disk.word(l, word);
            self.reread(leaf, word, good + 1)?;
            self.fault = Some((leaf, word, good, false));
        }
        Ok(s)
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
fn a_move_checks_the_leaf_it_copies_from() {
    // The walks later in the call (the extent's put, the inline item's
    // delete) read the leaf again and find it right: only a check of the
    // slot the words are copied from sees the wrong read.
    let mut fs = new(40);
    let f = file(inout fs, "f");
    write(inout fs, f, 0, same(1), 2000).unwrap();
    fs.commit().unwrap();
    let (leaf, at, _) = fs.find_value(Key::inline(f)).unwrap().unwrap();
    let mut fs = Fs::new(Drops { disk: fs.store.image(), leaf: None, fault: None });
    fs.mount().unwrap();
    fs.store.leaf = Some((leaf, at + 5));
    assert_eq(fs.bad_block, NO_BLOCK); // precondition: nothing is wrong yet
    // The Rust's write_at with a fill that writes nothing: the move comes
    // first, in write_at_begin.
    let wrote = err_of(fs.write_at_begin(f, 1900, 300));
    // Precondition: the leaf was dropped during the move.
    assert(fs.store.leaf.is_none());
    // The wrong trytes are not copied under a good sum.
    assert_eq(wrote, E_IO);
    assert_eq(fs.bad_block, leaf); // the leaf is named
}

#[test]
fn a_position_past_the_largest_file_is_e_fbig() {
    // Not wrapped into a small one: 2^32 + 5 as a u32 is 5.
    let mut fs = new(40);
    let f = file(inout fs, "f");
    // Committed, so that the abort below leaves the file there to read.
    fs.commit().unwrap();
    let positions = [FS_MAX_BLOCKS * PAGE, 4294967301, -1];
    for i in 0..3 {
        let pos = positions[i];
        assert(fs.read_at(f, pos) == Err(E_FBIG)); // read at pos
        assert_eq(err_of(fs.write_at_begin(f, pos, 1)), E_FBIG); // write at pos
    }
    fs.abort();
    let last = FS_MAX_BLOCKS * PAGE - 1;
    assert(fs.read_at(f, last) == Ok(Span::Zeros)); // the last position is a hole
}

#[test]
fn a_small_write_to_a_file_in_blocks_stays_in_blocks() {
    // A file already in a block, though small (as the file server and the
    // host tool write one before they switch to write_at): a write that
    // ends under INLINE_MAX keeps it in its block, never inline beside it.
    let mut fs = new(40);
    let f = file(inout fs, "f");
    put(inout fs, f, 0, 1, 30).unwrap();
    let mut node = fs.iget(f).unwrap();
    node.size = 30;
    fs.iput(node).unwrap();
    fs.commit().unwrap();
    assert_eq(count_extents(inout fs, f), 1); // precondition: the file is in a block
    write(inout fs, f, 10, same(2), 5).unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(inline_words(inout fs, f), -1); // no inline item beside the extent
    assert_eq(count_extents(inout fs, f), 1);
    let want = [Seg { lo: 10, hi: 15, d: same(2) }, Seg { lo: 0, hi: 30, d: same(1) }];
    let mut again = remount(fs);
    assert(reads_as(inout again, f, want[..], 30));
}

// `image` mounted on a store that counts loads, with file `ino`'s inode
// cached, as the file server has it when it reads or writes.
fn counted(image: MemStore, ino: Word) -> Fs[Loads] {
    let mut fs = Fs::new(Loads { disk: image.image(), n: 0 });
    fs.mount().unwrap();
    fs.iget(ino).unwrap();
    fs
}

#[test]
fn a_write_to_a_file_past_inline_max_asks_the_tree_nothing_more() {
    // A file in blocks, past INLINE_MAX, cannot be inline, so write_at
    // costs what write_block does: no lookup to learn whether it is.
    let mut fs = new(40);
    let a = file(inout fs, "a");
    write(inout fs, a, 0, pattern(), 3000).unwrap();
    fs.commit().unwrap();
    let image = fs.store.image();
    let three: [Tryte; 3] = [1, 2, 3];
    let mut twin = counted(image, a);
    assert(twin.read_block(a, 0).unwrap().is_some()); // precondition: in a block
    let before = twin.store.n;
    let w = twin.write_begin(a, 0, false).unwrap();
    twin.store.disk.set_trytes_at(w.slot, 2990, three[..]);
    twin.write_end(w).unwrap();
    let by_block = twin.store.n - before;
    let mut fs = counted(image, a);
    assert(fs.read_block(a, 0).unwrap().is_some());
    let before = fs.store.n;
    let w = fs.write_at_begin(a, 2990, 3).unwrap();
    fs.store.disk.set_trytes_at(w.slot, w.at, three[..]);
    fs.write_at_end(w).unwrap();
    let by_at = fs.store.n - before;
    // write_at looked in the tree for an inline value?
    assert_eq(by_at, by_block);
}

// Whether read_at at `pos` gives a span in a slot.
fn at_a_slot[S: Store](inout fs: Fs[S], ino: Word, pos: Word) -> bool {
    match fs.read_at(ino, pos).unwrap() {
        Span::At(_, _) => true,
        Span::Zeros => false,
    }
}

#[test]
fn a_first_read_of_an_inline_file_takes_one_lookup() {
    // An inline file's first read asks for its value and nothing else: no
    // search for an extent first, which no cache could answer.
    let mut fs = new(40);
    let a = file(inout fs, "a");
    write(inout fs, a, 0, pattern(), 243).unwrap();
    fs.commit().unwrap();
    let image = fs.store.image();
    let mut twin = counted(image, a);
    let before = twin.store.n;
    let (b, _, n) = twin.find_value(Key::inline(a)).unwrap().unwrap();
    assert_eq(n, 81); // precondition: inline, 243 trytes
    twin.node(b).unwrap();
    let value = twin.store.n - before;
    let mut fs = counted(image, a);
    let before = fs.store.n;
    assert(at_a_slot(inout fs, a, 0));
    let first = fs.store.n - before;
    assert_eq(first, value); // read_at did more than find the value?
}

#[test]
fn a_repeat_read_of_an_inline_file_loads_only_its_leaf() {
    // As a block read is while its extent is cached: the leaf is where the
    // first read found the value, since nothing changed the tree.
    let data = pattern();
    let mut fs = new(40);
    let a = file(inout fs, "a");
    write(inout fs, a, 0, data, 243).unwrap();
    fs.commit().unwrap();
    let mut fs = counted(fs.store.image(), a);
    let before = fs.store.n;
    assert(at_a_slot(inout fs, a, 0));
    let first = fs.store.n - before;
    assert(first > 1); // precondition: the first read walked the tree
    let before = fs.store.n;
    let found = match fs.read_at(a, 100).unwrap() {
        Span::At(s, t) => {
            let mut all = true;
            for k in 0..143 {
                if fs.store.disk.tryte(s, t + k) != data.at(100 + k) {
                    all = false;
                }
            }
            all
        }
        Span::Zeros => false,
    };
    let again = fs.store.n - before;
    assert_eq(again, 1); // a repeat read walked the tree?
    assert(found); // and found the value's trytes
}

#[test]
fn a_read_after_the_leaf_changes_finds_the_value_where_it_is_now() {
    // Each create puts a directory entry before a's value in the same
    // leaf, this call's own and so changed in place: the value moves
    // under a place the last read found, until the leaf splits and it
    // goes to another block. Every read must find it where it is.
    let data = pattern();
    let mut fs = new(100);
    let a = file(inout fs, "a");
    write(inout fs, a, 0, data, 243).unwrap();
    fs.commit().unwrap();
    file(inout fs, "b");
    let (leaf, _, _) = fs.find_value(Key::inline(a)).unwrap().unwrap();
    assert(fs.is_fresh(leaf)); // precondition: the leaf is this call's
    let mut moved = 0;
    let mut split = false;
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for k in 0..200 {
        assert(reads(inout fs, a, data, 243));
        let (b, at, _) = fs.find_value(Key::inline(a)).unwrap().unwrap();
        let m = numbered(inout name, "", k, 40, "");
        file(inout fs, name[0..m]);
        let (nb, nat, _) = fs.find_value(Key::inline(a)).unwrap().unwrap();
        if nb == b && nat != at {
            moved += 1;
        }
        assert(reads(inout fs, a, data, 243)); // a read after create k
        if nb != b {
            split = true;
            break;
        }
    }
    assert(moved > 0); // precondition: the value moved within its leaf
    assert(split); // precondition: a split took the value to another block
}

#[test]
fn a_read_after_an_abort_finds_the_value_as_committed() {
    let data = pattern();
    let mut fs = new(40);
    let a = file(inout fs, "a");
    write(inout fs, a, 0, data, 243).unwrap();
    fs.commit().unwrap();
    file(inout fs, "b");
    assert(reads(inout fs, a, data, 243));
    let (leaf, _, _) = fs.find_value(Key::inline(a)).unwrap().unwrap();
    // Precondition: the read found the value in this call's leaf.
    assert(fs.is_fresh(leaf));
    fs.abort();
    assert(!fs.is_fresh(leaf)); // precondition: the abort let that leaf go
    assert(reads(inout fs, a, data, 243));
}

#[test]
fn a_move_to_a_block_on_a_full_disk_is_e_nospc_and_changes_nothing() {
    let mut fs = new(40);
    let s = file(inout fs, "s");
    let data = Data { kind: CYCLE, t: 9 };
    write(inout fs, s, 0, data, 100).unwrap();
    fs.commit().unwrap();
    let big = file(inout fs, "big");
    fs.commit().unwrap();
    let mut n = 0;
    loop {
        let wrote = match put(inout fs, big, n, 0, 0) {
            Ok(_) => {
                let mut node = fs.iget(big).unwrap();
                node.size = (n + 1) * PAGE;
                fs.iput(node)
            }
            Err(e) => Err(e),
        };
        if let Err(e) = wrote {
            assert_eq(e, E_NOSPC);
            fs.abort();
            break;
        }
        fs.commit().unwrap();
        n += 1;
    }
    let before = fs.iget(s).unwrap();
    let mut value = [0; VALUE_WORDS];
    let words = inline_of(inout fs, s, inout value);
    assert(words >= 0); // precondition: inline
    let free = fs.free_blocks();
    let used = fs.used.len();
    let held = fs.held_count();
    fs.now = Time { secs: 1900000000, nanos: 0 };
    let more = Data { kind: CYCLE, t: 5 };
    // The move found no block.
    assert(write(inout fs, s, 100, more, 3000) == Err(E_NOSPC));
    fs.abort();
    assert_eq(fs.iget(s).unwrap().size, before.size);
    assert(fs.iget(s).unwrap().mtime == before.mtime);
    assert(reads(inout fs, s, data, 100));
    let mut now = [0; VALUE_WORDS];
    assert_eq(inline_of(inout fs, s, inout now), words);
    for i in 0..words {
        assert_eq(now[i], value[i]);
    }
    assert_eq(count_extents(inout fs, s), 0); // no extent
    // No orphan block.
    assert_eq(fs.free_blocks(), free);
    assert_eq(fs.used.len(), used);
    assert_eq(fs.held_count(), held);
    ok(inout fs);
    let mut again = remount(fs);
    assert(reads(inout again, s, data, 100));
    ok(inout again);
}
