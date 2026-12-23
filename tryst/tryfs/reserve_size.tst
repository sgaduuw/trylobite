// crates/tryfs/src/reserve_tests.rs, its longest test: the reserve's
// sizing, on a 7,000-block disk. A module and an image of its own
// (reserve_image.tst), run beside the others, for its steps and for the
// memory its disks take.
//
// What differs from the Rust:
// - The records and leaves of a file are counted in a walk of the tree
//   (`spread`), not from a list of every leaf's keys.
// - The blocks `peak` takes are marked as it finds them, not listed
//   first.

use layout::PAGE;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::T_DIR;
use layout::MODE_FILE;
use layout::MODE_DIR;
use layout::EXT_MAX;
use layout::INLINE_MAX;
use layout::RESERVE_BLOCKS;
use layout::K_EXTENT;
use layout::CH_BLOCK;
use layout::E_NOSPC;
use common::new;
use common::put;
use common::set_size;
use common::inline_of;
use common::VALUE_WORDS;
use fs::Fs;
use fs::Time;
use mem::MemStore;
use node;

// The fewest free blocks with which `call` succeeds on the committed
// disk `image`, every other free block taken: the blocks its copies
// allocate before the commit gives back what it frees, which is what
// the reserve must cover. The call gets the store as it is after a
// mount; a refusal at k free is E_NOSPC, and the search stops at 60.
fn peak[F: Fn(inout Fs[MemStore]) -> Result[(), Word]](image: MemStore, call: F) -> Word {
    for k in 0..61 {
        let mut fs = Fs::new(image.image());
        fs.mount().unwrap();
        let mut free = 0;
        for b in 0..fs.blocks {
            if !fs.in_use(b) {
                free += 1;
                if free > k {
                    fs.used.set(b);
                }
            }
        }
        assert_eq(fs.free_blocks(), k); // precondition: k blocks free
        match call(inout fs) {
            Ok(_) => return k,
            Err(e) => assert_eq(e, E_NOSPC),
        }
    }
    panic("the call needs more than 60 blocks")
}

// The levels of the tree, its leaves counted as one.
fn depth(inout fs: Fs[MemStore]) -> Word {
    let root = fs.root;
    let s = fs.node(root).unwrap();
    node::level(fs.store, s) + 1
}

// How many extents inode `ino` has in the tree under block `b`, and over
// how many leaves.
fn spread(inout fs: Fs[MemStore], b: Word, ino: Word) -> (Word, Word) {
    // A MemStore's slot is its block, so `s` stays b's as the walk goes on.
    let s = fs.node(b).unwrap();
    let leaf = node::level(fs.store, s) == 0;
    let mut records = 0;
    let mut leaves = 0;
    let mut pos = node::ITEMS;
    while pos < node::end(fs.store, s) {
        if leaf {
            let k = node::key(fs.store, s, pos);
            if k.ino() == ino && k.kind() == K_EXTENT {
                records += 1;
                leaves = 1;
            }
        } else {
            let kid = node::value(fs.store, s, pos, CH_BLOCK);
            let (r, l) = spread(inout fs, kid, ino);
            records += r;
            leaves += l;
        }
        pos += node::size(fs.store, s, pos);
    }
    (records, leaves)
}

fn extents(inout fs: Fs[MemStore], ino: Word) -> (Word, Word) {
    let root = fs.root;
    spread(inout fs, root, ino)
}

// A name of 59 code points, `d` and then `i`.
fn long(d: [Tryte], i: Word) -> String {
    format("{}{:058}", d, i)
}

const DISK: Word = 7000;
const FULL_EXTENTS: Word = 400;

// The reserve's sizing, re-runnable: each call that may take the
// reserve, on a three-level tree, needs no more than RESERVE_BLOCKS
// free blocks. include/layout.s and CONTEXT.md cite what the Rust's run
// prints, and this prints the same. DISK blocks keep the full reserve of
// 27 (a 27th of the disk is 259) and hold the files below. Two
// directories of 59-code-point names grow the tree to three levels. Then
// two files get one-block extents that cannot merge, every other file
// block written: one in db with 1,000, over two leaves, and one in da
// with 400. A third, in da, is written block after block so that its
// extents are full (EXT_MAX blocks: 20 words a record with its key, the
// fewest words per block and the most per record); it has FULL_EXTENTS
// of them, over at least 3 leaves. The calls: a rename replacing the
// 1,000-extent file from the other directory, and one replacing the
// full-extent file; an unlink of an empty file, of the 400-extent one
// and of the full-extent one; an rmdir; a truncation of the 1,000-extent
// file and of the full-extent one; and an access time. A fourth file, in
// da, is inline at INLINE_MAX trytes, the largest value an item carries,
// and is unlinked, truncated and replaced by a rename: its value lives
// in a leaf, so freeing it copies that leaf's path and frees no data
// block.
#[test]
fn every_call_that_frees_space_fits_the_reserve_on_a_three_level_tree() {
    let mut fs = new(DISK);
    assert_eq(fs.reserve(), RESERVE_BLOCKS); // precondition: the full reserve
    let da = fs.create(ROOT_INO, "da", T_DIR, MODE_DIR).unwrap().ino;
    let db = fs.create(ROOT_INO, "db", T_DIR, MODE_DIR).unwrap().ino;
    fs.create(ROOT_INO, "empty", T_DIR, MODE_DIR).unwrap();
    fs.commit().unwrap();
    let mut i = 0;
    while depth(inout fs) < 3 {
        for _ in 0..200 {
            if i % 2 == 0 {
                fs.create(da, long("a", i)[..], T_FILE, MODE_FILE).unwrap();
            } else {
                fs.create(db, long("b", i)[..], T_FILE, MODE_FILE).unwrap();
            }
            i += 1;
        }
        fs.commit().unwrap();
        assert(i < 60000); // no third level
    }
    // The first file of da and the last of db. A hole between each two
    // blocks keeps their extents apart, whichever disk blocks they get.
    let fa_name = long("a", 0);
    let fb_name = long("b", if (i - 1) % 2 == 1 { i - 1 } else { i - 2 });
    let fa = fs.resolve(da, fa_name[..]).unwrap();
    let fb = fs.resolve(db, fb_name[..]).unwrap();
    for k in 0..1000 {
        if k < 400 {
            put(inout fs, fa, 2 * k, 0, 0).unwrap();
            set_size(inout fs, fa, (2 * k + 1) * PAGE);
        }
        put(inout fs, fb, 2 * k, 0, 0).unwrap();
        set_size(inout fs, fb, (2 * k + 1) * PAGE);
        fs.commit().unwrap();
    }
    // The third file, in da: contiguous, so every extent is full (EXT_MAX
    // blocks): 20 words a record, the fewest words per block and the
    // most per record, over 3 leaves.
    let fc_name = long("a", 2);
    let fc = fs.resolve(da, fc_name[..]).unwrap();
    for k in 0..FULL_EXTENTS * EXT_MAX {
        put(inout fs, fc, k, 0, 0).unwrap();
        if k % EXT_MAX == EXT_MAX - 1 {
            set_size(inout fs, fc, (k + 1) * PAGE);
            fs.commit().unwrap();
        }
    }
    // The fourth file, in da: inline at INLINE_MAX trytes, written as
    // the file server writes.
    let fi_name = long("a", 4);
    let fi = fs.resolve(da, fi_name[..]).unwrap();
    let mut most: [Tryte; INLINE_MAX] = [0; INLINE_MAX];
    for t in 0..INLINE_MAX {
        most[t] = (t % 13 - 6) as Tryte;
    }
    let w = fs.write_at_begin(fi, 0, INLINE_MAX).unwrap();
    fs.store.set_trytes_at(w.slot, w.at, most[..]);
    fs.write_at_end(w).unwrap();
    set_size(inout fs, fi, INLINE_MAX);
    fs.commit().unwrap();
    // Preconditions: three levels; one-block extents that did not merge,
    // db's over more than one leaf; full extents that did not split, over
    // at least 3 leaves; and the fourth file inline, whole, with no
    // extent.
    assert_eq(depth(inout fs), 3);
    let (records, over) = extents(inout fs, fb);
    assert_eq(records, 1000);
    assert(over >= 2);
    let (records, _) = extents(inout fs, fa);
    assert_eq(records, 400);
    let (records, over) = extents(inout fs, fc);
    assert_eq(records, FULL_EXTENTS);
    println("the full-extent file: {} extents over {} leaves", records, over);
    assert(over >= 3);
    let mut words: [Word; VALUE_WORDS] = [0; VALUE_WORDS];
    assert_eq(inline_of(inout fs, fi, inout words), INLINE_MAX / 3);
    let (records, _) = extents(inout fs, fi);
    assert_eq(records, 0);

    let mid_a = long("a", i / 2 / 2 * 2);
    let mid_b = long("b", i / 2 / 2 * 2 + 1);
    let later = Time { secs: fs.now.secs + 1, nanos: 0 };
    let image = fs.store; // `peak` copies it
    fits("rename replacing the 1,000-extent file, across directories",
        peak(image, fn(fs) fs.rename(da, mid_a[..], db, fb_name[..])));
    fits("unlink of an empty file", peak(image, fn(fs) fs.unlink(da, mid_a[..])));
    fits("unlink of the 400-extent file", peak(image, fn(fs) fs.unlink(da, fa_name[..])));
    fits("rmdir", peak(image, fn(fs) fs.rmdir(ROOT_INO, "empty")));
    fits("rename replacing the full-extent file",
        peak(image, fn(fs) fs.rename(db, mid_b[..], da, fc_name[..])));
    fits("unlink of the full-extent file",
        peak(image, fn(fs) fs.unlink(da, fc_name[..])));
    fits("truncation of the full-extent file", peak(image, fn(fs) fs.truncate(fc)));
    fits("truncation of the 1,000-extent file", peak(image, fn(fs) fs.truncate(fb)));
    fits("unlink of the inline file", peak(image, fn(fs) fs.unlink(da, fi_name[..])));
    fits("truncation of the inline file", peak(image, fn(fs) fs.truncate(fi)));
    fits("rename replacing the inline file",
        peak(image, fn(fs) fs.rename(db, mid_b[..], da, fi_name[..])));
    fits("access time", peak(image, fn(fs) {
        fs.now = later;
        fs.accessed(fb)
    }));
}

// Print what a call needs, which must be within the reserve.
fn fits(what: [Tryte], blocks: Word) {
    println("{}: {} blocks", what, blocks);
    assert(blocks <= RESERVE_BLOCKS);
}
