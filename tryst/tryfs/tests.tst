// crates/tryfs/src/tests.rs: the filesystem on a disk in memory, checked
// after every change.
//
// What differs from the Rust, throughout:
// - A string is a slice of code points, so `cps("a")` is `"a"`; a name
//   made with `format!` is made by `numbered`; a list of names is
//   compared as one string, each name followed by a comma (`names`).
// - A Vec is a fixed array and a count.
// - The checker's messages are each a `check::Text` (check.tst),
//   where the Rust's are Strings.
// - an_image_with_a_tryte_past_its_range_is_refused is not carried: it
//   loads the host's binary image (little-endian i16s), which a MemStore
//   has no form for (mem.tst).
// - put_refuses_an_inline_key, a #[should_panic] test, is the program
//   panic_put_inline.tst, since a panic ends the test image.
// - An image is a MemStore holding a copy of a disk (mem.tst): `image`
//   and `same` for the Rust's image and its comparison, `flip` for its
//   damage.
// - A closure is a struct implementing the trait the function takes, or
//   the code it ran, written out where it was called.
// - The Rust's binary generators are ternary ones (`Rand`, as bits.tst's
//   tests have it): the draws differ, their kinds and the checks do not.
// - The helpers the test modules share are in common.tst, and tests.rs's
//   two sweeps are in sweeps.tst, a test image of their own
//   (sweeps_image.tst), so that the two images run side by side.

use layout::PAGE;
use layout::BLOCK_WORDS;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::T_DIR;
use layout::MODE_FILE;
use layout::MODE_DIR;
use layout::NAME_MAX;
use layout::KEY_MAX;
use layout::NO_BLOCK;
use layout::EXT_MAX;
use layout::EX_SUMS;
use layout::INLINE_MAX;
use layout::FS_SUPERS;
use layout::FS_MAX_BLOCKS;
use layout::FS_HEAD_VERSION;
use layout::SB_WORDS;
use layout::SB_SUM;
use layout::N_ITEMS;
use layout::N_SUM;
use layout::N_SEQ;
use layout::N_USED;
use layout::N_COUNT;
use layout::N_LEVEL;
use layout::IT_KEY;
use layout::IT_KLEN;
use layout::IT_VLEN;
use layout::CH_BLOCK;
use layout::K_INLINE;
use layout::E_IO;
use layout::E_NOFS;
use layout::E_NOENT;
use layout::E_NOTDIR;
use layout::E_ISDIR;
use layout::E_INVAL;
use layout::E_NAMETOOLONG;
use layout::E_EXIST;
use layout::E_NOTEMPTY;
use layout::E_NOSPC;
use layout::E_ACCES;
use check;
use extent::Extent;
use fs::Fs;
use fs::Inode;
use fs::Time;
use fs::Super;
use fs::CACHED;
use fs::SUPERS;
use fs::word_of;
use key::Key;
use key::NAME_LEN;
use key::cmp;
use mem::MemStore;
use node;
use ops::Search;
use ops::Clock;
use store::Store;
use tree::Item;
use tree::VALUE_MAX;
use inline::Span;
use common::when;
use common::new;
use common::ok;
use common::counts_ok;
use common::remount;
use common::remount_onto;
use common::err_of;
use common::same_key;
use common::same;
use common::earlier;
use common::numbered;
use common::names_are;
use common::count_names;
use common::put;
use common::EXTENTS;
use common::no_extent;
use common::extents;
use common::count_extents;
use common::set_size;
use common::VALUE_WORDS;
use common::inline_of;
use common::set_inline;
use common::Rand;
use common::INLINE_WORDS;
use common::KEYS;
use common::PROBES;
use common::all_keys;
use common::around;
use common::files_with_extents;
use common::saying;
use check::Text;

// Tests.

#[test]
fn a_new_filesystem_is_an_empty_root() {
    let mut fs = new(10);
    ok(inout fs);
    let root = fs.iget(ROOT_INO).unwrap();
    assert(root.is_dir());
    assert_eq(root.links, 2);
    assert_eq(root.size, 2);
    assert_eq(root.parent, ROOT_INO);
    assert(root.mtime == when());
    assert_eq(fs.free_blocks(), 10 - 3); // two superblocks and the leaf
    let mut fs = remount(fs);
    ok(inout fs);
    assert_eq(fs.inodes, 1);
}

#[test]
fn a_blank_disk_is_no_filesystem() {
    let mut fs = Fs::new(MemStore::new(4));
    assert(fs.mount() == Err(E_NOFS));
}

#[test]
fn a_damaged_node_is_noticed() {
    let fs = new(10);
    let mut image = fs.store.image();
    image.flip_tryte(fs.root, 3 * N_ITEMS + 5); // inside the root's item
    let mut bad = Fs::new(image);
    assert(bad.mount() == Err(E_IO));
}

// Only the root may be searched.
struct OnlyRoot {}

impl Search for OnlyRoot {
    fn may(self, d: Inode) -> bool {
        d.ino == ROOT_INO
    }
}

// No directory may be.
struct NoOne {}

impl Search for NoOne {
    fn may(self, _d: Inode) -> bool {
        false
    }
}

#[test]
fn a_walk_asks_each_directory_it_searches_and_new_files_are_the_owners() {
    let mut fs = new(20);
    fs.owner = (7, 8);
    let a = fs.create(ROOT_INO, "a", T_DIR, MODE_DIR).unwrap();
    let f = fs.create(a.ino, "f", T_FILE, MODE_FILE).unwrap();
    assert_eq(a.uid, 7);
    assert_eq(a.gid, 8);
    assert_eq(f.uid, 7);
    assert_eq(f.gid, 8);
    // Only the root may be searched: a/f is out of reach, a itself not.
    assert_eq(err_of(fs.walk_path_with(ROOT_INO, "a/f", OnlyRoot {})), E_ACCES);
    let last = fs.walk_path_with(ROOT_INO, "a", OnlyRoot {}).unwrap();
    assert_eq(last.dir, ROOT_INO);
    // A path with no last name searches nothing.
    assert(fs.walk_path_with(ROOT_INO, "/", NoOne {}).is_ok());
}

#[test]
fn files_and_directories_come_and_go() {
    let mut fs = new(20);
    let a = fs.create(ROOT_INO, "a", T_DIR, MODE_DIR).unwrap();
    let f = fs.create(a.ino, "notes", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(fs.resolve(ROOT_INO, "/a/notes").unwrap(), f.ino);
    assert_eq(fs.resolve(a.ino, "../a/./notes").unwrap(), f.ino);
    assert(fs.resolve(ROOT_INO, "a/notes/x") == Err(E_NOTDIR));
    assert(fs.resolve(ROOT_INO, "b") == Err(E_NOENT));
    assert(fs.resolve(ROOT_INO, "") == Err(E_NOENT));
    assert_eq(fs.iget(ROOT_INO).unwrap().links, 3);
    assert_eq(err_of(fs.create(a.ino, "notes", T_FILE, MODE_FILE)), E_EXIST);
    assert_eq(err_of(fs.create(a.ino, "a b", T_FILE, MODE_FILE)), E_INVAL);
    let long: [Tryte; 61] = ['x'; 61];
    assert_eq(long.len(), NAME_MAX + 1);
    assert_eq(err_of(fs.create(a.ino, long[..], T_FILE, MODE_FILE)), E_NAMETOOLONG);
    assert(fs.rmdir(ROOT_INO, "a") == Err(E_NOTEMPTY));
    assert(fs.unlink(ROOT_INO, "a") == Err(E_ISDIR));
    fs.unlink(a.ino, "notes").unwrap();
    fs.rmdir(ROOT_INO, "a").unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(fs.inodes, 1);
    // Two superblocks and the leaf; what the last commit freed, the tree
    // before it, is held until the next.
    assert_eq(fs.free_blocks() + fs.held_count(), 20 - 3);
}

#[test]
fn a_directory_lists_in_name_order() {
    let mut fs = new(20);
    fs.create(ROOT_INO, "pear", T_FILE, MODE_FILE).unwrap();
    fs.create(ROOT_INO, "apple", T_FILE, MODE_FILE).unwrap();
    fs.create(ROOT_INO, "fig", T_FILE, MODE_FILE).unwrap();
    fs.create(ROOT_INO, "Banana", T_FILE, MODE_FILE).unwrap();
    fs.create(ROOT_INO, "apple2", T_FILE, MODE_FILE).unwrap();
    fs.create(ROOT_INO, "a", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert(names_are(inout fs, ROOT_INO, "Banana,a,apple,apple2,fig,pear,"));
}

// "file-{i:05}-with-a-longer-name" into `out`: its length.
fn longer_name(inout out: [Tryte; NAME_LEN], i: Word) -> Word {
    numbered(inout out, "file-", i, 5, "-with-a-longer-name")
}

#[test]
fn many_files_split_the_tree_and_go_again() {
    let mut fs = new(200);
    let n = 2000;
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for i in 0..n {
        let m = longer_name(inout name, i);
        fs.create(ROOT_INO, name[0..m], T_FILE, MODE_FILE).unwrap();
        if i % 500 == 0 {
            fs.commit().unwrap();
        }
    }
    fs.commit().unwrap();
    ok(inout fs);
    let root = fs.root;
    let s = fs.node(root).unwrap();
    assert(node::level(fs.store, s) >= 1); // 2000 files fit one leaf?
    let mut again = remount(fs);
    ok(inout again);
    assert_eq(count_names(inout again, ROOT_INO), n);
    let mut i = n - 1;
    while i >= 0 {
        let m = longer_name(inout name, i);
        fs.unlink(ROOT_INO, name[0..m]).unwrap();
        if i % 300 == 0 {
            fs.commit().unwrap();
            ok(inout fs);
        }
        i -= 1;
    }
    // Both superblocks: the settled count, nothing held.
    fs.commit_both().unwrap();
    ok(inout fs);
    // Two superblocks and the leaf: the tree shrank back to one leaf.
    assert_eq(fs.free_blocks(), 200 - 3);
}

#[test]
fn an_aborted_call_leaves_the_disk_as_it_was() {
    let mut fs = new(20);
    fs.create(ROOT_INO, "kept", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let image = fs.store.image();
    let free = fs.free_blocks();
    let held = fs.held_count();
    assert(held > 0); // the commit's old leaf is held
    fs.create(ROOT_INO, "lost", T_DIR, MODE_DIR).unwrap();
    let f = fs.resolve(ROOT_INO, "kept").unwrap();
    put(inout fs, f, 0, 0, 0).unwrap();
    fs.abort();
    assert(fs.store.same(image));
    // What the last commit freed stays held.
    assert_eq(fs.free_blocks(), free);
    assert_eq(fs.held_count(), held);
    assert(names_are(inout fs, ROOT_INO, "kept,"));
    ok(inout fs);
}

#[test]
fn the_old_tree_stays_on_the_disk_until_the_commit() {
    // Copy-on-write: a change never writes over a block the committed
    // tree uses, so the image as committed still mounts as it was.
    let mut fs = new(20);
    fs.create(ROOT_INO, "one", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let before = fs.store.image();
    let old_root = fs.root;
    fs.create(ROOT_INO, "two", T_FILE, MODE_FILE).unwrap();
    assert(fs.root != old_root);
    let mut mid = fs.store.image();
    // Everything but the superblocks may differ: put both old ones back,
    // as either may be the one a commit writes.
    for b in 0..SUPERS {
        mid.take_block(b, before);
    }
    let mut old = Fs::new(mid);
    old.mount().unwrap();
    assert(names_are(inout old, ROOT_INO, "one,"));
    ok(inout old);
}

#[test]
fn file_blocks_grow_extents_and_holes_read_as_none() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, "data", T_FILE, MODE_FILE).unwrap();
    for fb in 0..5 {
        put(inout fs, f.ino, fb, 0, 0).unwrap();
    }
    let b9 = put(inout fs, f.ino, 9, 0, 0).unwrap();
    set_size(inout fs, f.ino, 10 * PAGE);
    fs.commit().unwrap();
    ok(inout fs);
    let b0 = fs.bmap(f.ino, 0).unwrap();
    for fb in 0..5 {
        assert_eq(fs.bmap(f.ino, fb).unwrap(), b0 + fb); // one extent
    }
    assert_eq(fs.bmap(f.ino, 7).unwrap(), NO_BLOCK);
    assert_eq(fs.bmap(f.ino, 9).unwrap(), b9);
    // The Rust counts the tree's extent records; this file's are all of
    // them.
    assert_eq(count_extents(inout fs, f.ino), 2);
    fs.free_data(f.ino, 3).unwrap();
    set_size(inout fs, f.ino, 3 * PAGE);
    fs.commit().unwrap();
    ok(inout fs);
    assert_eq(fs.bmap(f.ino, 2).unwrap(), b0 + 2);
    assert_eq(fs.bmap(f.ino, 3).unwrap(), NO_BLOCK);
    assert_eq(fs.bmap(f.ino, 9).unwrap(), NO_BLOCK);
    // Settled counts, both superblocks naming the tree and nothing held,
    // so that the difference is the file's three blocks alone.
    fs.commit_both().unwrap();
    let free = fs.free_blocks();
    fs.unlink(ROOT_INO, "data").unwrap();
    fs.commit_both().unwrap();
    assert_eq(fs.free_blocks(), free + 3);
    ok(inout fs);
}

// The extent record of inode `ino` ending at file block `end` - 1.
fn extent_of(inout fs: Fs[MemStore], ino: Word, end: Word) -> Extent {
    let mut it = Item::new();
    assert(fs.get(Key::extent(ino, end), inout it).unwrap()); // an extent ends there
    Extent::from_value(it.value()).expect("a sound extent")
}

#[test]
fn an_extent_records_the_commit_that_wrote_it() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, "data", T_FILE, MODE_FILE).unwrap();
    put(inout fs, f.ino, 0, 0, 0).unwrap();
    fs.commit().unwrap();
    let c = fs.seq; // the commit that wrote block 0
    put(inout fs, f.ino, 1, 0, 0).unwrap(); // grows the extent, in the next commit
    set_size(inout fs, f.ino, 2 * PAGE);
    fs.commit().unwrap();
    assert_eq(fs.seq, c + 1); // block 1 went out in a later commit
    let e = extent_of(inout fs, f.ino, 2);
    // The extent keeps the commit of its first block.
    assert_eq(e.len, 2);
    assert_eq(e.birth, c);
    // A sum per block.
    assert_eq(e.sums[0], 0);
    assert_eq(e.sums[1], 0);
    ok(inout fs);
}

#[test]
fn an_extent_stops_at_ext_max() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, "data", T_FILE, MODE_FILE).unwrap();
    for fb in 0..EXT_MAX + 1 {
        put(inout fs, f.ino, fb, 0, 0).unwrap();
    }
    set_size(inout fs, f.ino, (EXT_MAX + 1) * PAGE);
    fs.commit().unwrap();
    ok(inout fs);
    let mut firsts = [0; EXTENTS];
    let mut es = [no_extent(); EXTENTS];
    let n = extents(inout fs, f.ino, inout firsts, inout es);
    assert_eq(n, 2);
    assert_eq(es[0].len, EXT_MAX);
    assert_eq(es[1].len, 1);
    let last = fs.bmap(f.ino, EXT_MAX - 1).unwrap();
    // The next block is free, so the new extent takes it.
    assert_eq(fs.bmap(f.ino, EXT_MAX).unwrap(), last + 1);
}

#[test]
fn a_mount_refuses_an_extent_born_after_its_leaf() {
    let mut fs = new(30);
    let birth = fs.this_commit() + 1; // one commit later than the leaf's
    let e = Extent { start: 10, len: 1, birth: birth, sums: [0; EXT_MAX] };
    let mut v = [0; VALUE_MAX];
    let n = e.value(inout v);
    fs.put(Key::extent(ROOT_INO + 1, 1), v[0..n]).unwrap();
    fs.commit_both().unwrap(); // both superblocks name the leaf
    let mut again = Fs::new(fs.store.image());
    assert(again.mount() == Err(E_IO));
}

// An extent of `len` blocks from `start` put with its first `words`
// words, on a new filesystem: what a mount of it afresh says. The Rust's
// `mount` closure.
fn mount_extent(start: Word, len: Word, words: Word) -> Result[(), Word] {
    let mut fs = new(30);
    let e = Extent { start: start, len: len, birth: fs.this_commit(), sums: [0; EXT_MAX] };
    let mut v = [0; VALUE_MAX];
    e.value(inout v);
    fs.put(Key::extent(ROOT_INO + 1, len), v[0..words]).unwrap();
    fs.commit_both().unwrap(); // both superblocks name the leaf
    let mut again = Fs::new(fs.store.image());
    again.mount()
}

#[test]
fn a_mount_refuses_an_extent_of_the_wrong_length_or_off_the_disk() {
    // The mount reads an extent's head and its value's length only
    // (ExtentHead), so the length must still be judged there: a value a
    // sum short or long, or blocks outside the disk, fails the mount. A
    // sound one, put the same way, mounts: the control.
    let n = EX_SUMS + 2;
    assert(mount_extent(10, 2, n) == Ok(())); // the control: a sound extent mounts
    assert(mount_extent(10, 2, n - 1) == Err(E_IO)); // a sum short
    assert(mount_extent(10, 2, n + 1) == Err(E_IO)); // a sum too many
    assert(mount_extent(10, 2, EX_SUMS - 1) == Err(E_IO)); // no room for a head
    assert(mount_extent(29, 2, n) == Err(E_IO)); // its last block off the disk
}

#[test]
fn giving_back_the_end_of_an_extent_keeps_its_birth_and_the_sums_before_it() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, "data", T_FILE, MODE_FILE).unwrap();
    for fb in 0..5 {
        put(inout fs, f.ino, fb, 0, 0).unwrap();
    }
    let mut e = extent_of(inout fs, f.ino, 5);
    assert_eq(e.len, 5); // the precondition: one extent of 5
    for i in 0..5 {
        e.sums[i] = i + 1;
    }
    let mut v = [0; VALUE_MAX];
    let n = e.value(inout v);
    fs.put(Key::extent(f.ino, 5), v[0..n]).unwrap();
    fs.free_data(f.ino, 3).unwrap();
    let kept = extent_of(inout fs, f.ino, 3);
    assert_eq(kept.start, e.start);
    assert_eq(kept.len, 3);
    assert_eq(kept.birth, e.birth);
    // The sums of the blocks given back go.
    let want = [1, 2, 3, 0];
    for i in 0..4 {
        assert_eq(kept.sums[i], want[i]);
    }
}

#[test]
fn giving_back_the_end_of_an_older_extent_keeps_the_commit_it_was_born_in() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, "data", T_FILE, MODE_FILE).unwrap();
    for fb in 0..5 {
        put(inout fs, f.ino, fb, 0, 0).unwrap();
    }
    set_size(inout fs, f.ino, 5 * PAGE);
    fs.commit().unwrap();
    let born = extent_of(inout fs, f.ino, 5).birth;
    assert(born < fs.this_commit()); // precondition: older than this call
    fs.free_data(f.ino, 3).unwrap();
    let kept = extent_of(inout fs, f.ino, 3);
    // What stays keeps its birth, not this call's commit.
    assert_eq(kept.len, 3);
    assert_eq(kept.birth, born);
}

#[test]
fn the_checker_reports_an_extent_born_after_its_leaf() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, "data", T_FILE, MODE_FILE).unwrap();
    let birth = fs.this_commit() + 1;
    let e = Extent { start: 10, len: 1, birth: birth, sums: [0; EXT_MAX] };
    let mut v = [0; VALUE_MAX];
    let n = e.value(inout v);
    fs.put(Key::extent(f.ino, 1), v[0..n]).unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = PAGE;
    fs.iput(node).unwrap();
    let bad = check::check(inout fs);
    assert_eq(bad.len(), 1);
    assert_eq(saying(bad, "an extent born at commit"), 1);
}

// A key's length may be any up to KEY_WORDS (node::verify), so also too
// short to say its kind, which then reads as K_DIRENT, 0.
#[test]
fn the_checker_reports_a_key_too_short_for_a_name() {
    for len in 0..2 {
        let mut fs = new(40);
        let mut k = Key::empty();
        k.len = len;
        fs.put(k, [1, 1][..]).unwrap();
        let bad = check::check(inout fs);
        assert_eq(bad.len(), 1);
        assert_eq(saying(bad, "inode 0: a record of kind 0 that makes no sense"), 1);
    }
}

// Not the Rust's: the port once kept only the first 27.
#[test]
fn the_checker_reports_every_finding() {
    let mut fs = new(40);
    for i in 0..100 {
        let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
        let n = numbered(inout name, "f", i, 1, "");
        fs.put(Key::dirent(ROOT_INO, name[0..n]), [1000 + i, T_FILE][..]).unwrap();
    }
    let bad = check::check(inout fs);
    assert_eq(saying(bad, "which is not there"), 100);
}

#[test]
fn a_full_disk_says_so_and_changes_nothing() {
    let mut fs = new(6);
    let f = fs.create(ROOT_INO, "big", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let mut fb = 0;
    loop {
        match put(inout fs, f.ino, fb, 0, 0) {
            Ok(_) => {
                let mut node = fs.iget(f.ino).unwrap();
                node.size = (fb + 1) * PAGE;
                match fs.iput(node) {
                    Ok(_) => {}
                    Err(e) => {
                        assert_eq(e, E_NOSPC);
                        fs.abort();
                        break;
                    }
                }
                fs.commit().unwrap();
                fb += 1;
            }
            Err(e) => {
                assert_eq(e, E_NOSPC);
                fs.abort();
                break;
            }
        }
    }
    ok(inout fs);
    assert(fb >= 1);
    let mut again = remount(fs);
    ok(inout again);
}

#[test]
fn rename_moves_and_replaces() {
    let mut fs = new(30);
    let a = fs.create(ROOT_INO, "a", T_DIR, MODE_DIR).unwrap();
    let b = fs.create(ROOT_INO, "b", T_DIR, MODE_DIR).unwrap();
    let x = fs.create(a.ino, "x", T_FILE, MODE_FILE).unwrap();
    let y = fs.create(b.ino, "y", T_FILE, MODE_FILE).unwrap();
    fs.rename(a.ino, "x", b.ino, "y").unwrap(); // replaces y
    ok(inout fs);
    assert_eq(fs.resolve(ROOT_INO, "b/y").unwrap(), x.ino);
    assert(fs.iget(y.ino).is_err());
    assert(fs.rename(ROOT_INO, "a", a.ino, "in") == Err(E_INVAL));
    assert(fs.rename(ROOT_INO, "a", ROOT_INO, "b") == Err(E_EXIST));
    let f = fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    assert(fs.rename(ROOT_INO, "f", ROOT_INO, "b") == Err(E_ISDIR));
    fs.rename(ROOT_INO, "a", b.ino, "a2").unwrap(); // a directory moves
    ok(inout fs);
    assert_eq(fs.iget(a.ino).unwrap().parent, b.ino);
    assert_eq(fs.resolve(a.ino, "../y").unwrap(), x.ino);
    fs.rename(ROOT_INO, "f", ROOT_INO, "g").unwrap();
    assert_eq(fs.resolve(ROOT_INO, "g").unwrap(), f.ino);
    fs.commit().unwrap();
    ok(inout fs);
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    let n = fs.name_in_parent(a.ino, inout name).unwrap();
    assert(same(name[0..n], "a2"));
}

// The model's names: "n{k}" for k below MODEL.
const MODEL: Word = 400;

// Whether directory `dir` lists exactly the names the model has, in name
// order: the Rust compares the listing with the model's BTreeMap keys,
// which are those names sorted. Each name listed is one of the model's,
// each after the one before as strings, and as many as the model has.
fn listed_as_modelled(inout fs: Fs[MemStore], dir: Word, model: [Word; MODEL]) -> bool {
    let mut want = 0;
    for k in 0..MODEL {
        if model[k] != 0 {
            want += 1;
        }
    }
    let mut it = Item::new();
    let mut after: Option[Key] = None;
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    let mut prev: [Tryte; NAME_LEN] = [0; NAME_LEN];
    let mut plen = -1;
    let mut n = 0;
    while fs.next_entry(dir, after, inout it).unwrap() {
        let m = it.key.name(inout name);
        // "n" and a number.
        if m < 2 || name[0] != 'n' {
            return false;
        }
        let mut k = 0;
        for i in 1..m {
            k = 10 * k + (name[i] as Word - '0' as Word);
        }
        if k >= MODEL || model[k] == 0 {
            return false;
        }
        if plen >= 0 && !earlier(prev[0..plen], name[0..m]) {
            return false;
        }
        for i in 0..m {
            prev[i] = name[i];
        }
        plen = m;
        n += 1;
        after = Some(it.key);
    }
    n == want
}

#[test]
fn a_mixed_workload_against_a_model() {
    // Files made, grown and removed in a pseudo-random order, with the
    // tree checked against a plain map of what should be there: the
    // model, each name's inode, 0 for none.
    let mut fs = new(400);
    let mut model = [0; MODEL];
    let mut committed = model;
    let mut r = Rand { seed: 12345 };
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    let mut again = Fs::new(MemStore::new(400));
    for step in 0..3000 {
        let k = r.below(MODEL);
        let m = numbered(inout name, "n", k, 0, "");
        let what = r.below(4);
        if what == 0 || what == 1 {
            match fs.create(ROOT_INO, name[0..m], T_FILE, MODE_FILE) {
                Ok(node) => {
                    assert_eq(model[k], 0);
                    model[k] = node.ino;
                }
                Err(e) => {
                    assert_eq(e, E_EXIST);
                    assert(model[k] != 0);
                }
            }
        } else if what == 2 {
            match fs.unlink(ROOT_INO, name[0..m]) {
                Ok(_) => {
                    assert(model[k] != 0);
                    model[k] = 0;
                }
                Err(e) => {
                    assert_eq(e, E_NOENT);
                    assert_eq(model[k], 0);
                }
            }
        } else if model[k] != 0 {
            let ino = model[k];
            let fb = r.below(3);
            put(inout fs, ino, fb, 0, 0).unwrap();
            let mut node = fs.iget(ino).unwrap();
            node.size = node.size.max((fb + 1) * PAGE);
            fs.iput(node).unwrap();
        }
        if r.below(5) == 0 {
            fs.abort();
            model = committed;
        } else {
            fs.commit().unwrap();
            committed = model;
        }
        if step % 500 == 0 {
            ok(inout fs);
            remount_onto(fs, inout again);
            ok(inout again);
            assert(listed_as_modelled(inout again, ROOT_INO, model));
        }
    }
    fs.commit().unwrap();
    ok(inout fs);
    assert(listed_as_modelled(inout fs, ROOT_INO, model));
}

// relatime with the clock behind the file: an access time that is not
// past the file's changes would leave it still due, so every read would
// commit one and record nothing. Such a time is not written.

// A file `a` whose times are all at when() except ctime, which is `ctime`,
// committed, so it is due. The filesystem and `a`.
fn due_at(ctime: Time) -> (Fs[MemStore], Word) {
    let mut fs = new(20);
    let mut node = fs.create(ROOT_INO, "a", T_FILE, MODE_FILE).unwrap();
    node.atime = when();
    node.mtime = when();
    node.ctime = ctime;
    fs.iput(node).unwrap();
    fs.commit().unwrap();
    assert(fs.atime_due(node.ino).unwrap()); // precondition
    (fs, node.ino)
}

// Read `a` `reads` times at `now`, committing after each: how many
// superblocks that wrote, and `a`'s access time after.
fn read_at(inout fs: Fs[MemStore], a: Word, now: Time, reads: Word) -> (Word, Time) {
    fs.now = now;
    let seq0 = fs.seq;
    for _ in 0..reads {
        fs.accessed(a).unwrap();
        fs.commit().unwrap();
    }
    (fs.seq - seq0, fs.iget(a).unwrap().atime)
}

// Whether a read_at answer is (`n`, `t`).
fn read_is(got: (Word, Time), n: Word, t: Time) -> bool {
    got.0 == n && got.1 == t
}

fn at(secs: Word, nanos: Word) -> Time {
    Time { secs: secs, nanos: nanos }
}

#[test]
fn an_access_time_behind_the_files_changes_is_not_written() {
    let t = when();
    let (due, a) = due_at(t);
    let mut fs = due;
    let behind = at(t.secs - 1, t.nanos);
    assert(read_is(read_at(inout fs, a, behind, 1), 0, t));
    assert(read_is(read_at(inout fs, a, behind, 3), 0, t));
    assert(fs.atime_due(a).unwrap()); // still due: nothing was recorded
    ok(inout fs);
}

#[test]
fn an_access_time_equal_to_the_change_is_not_written() {
    // ctime later than mtime, so equal means equal to the later of them.
    let t = when();
    let changed = at(t.secs + 5, t.nanos);
    let (due, a) = due_at(changed);
    let mut fs = due;
    assert(read_is(read_at(inout fs, a, changed, 3), 0, t));
    ok(inout fs);
}

#[test]
fn an_access_time_past_the_changes_is_written_once() {
    let t = when();
    let (due, a) = due_at(t);
    let mut fs = due;
    let past = at(t.secs + 1, t.nanos);
    assert(read_is(read_at(inout fs, a, past, 1), 1, past));
    assert(!fs.atime_due(a).unwrap());
    assert(read_is(read_at(inout fs, a, past, 1), 0, past));
    ok(inout fs);
    let mut again = remount(fs);
    ok(inout again);
}

#[test]
fn an_access_time_is_compared_to_the_nanosecond() {
    // Equal skips; one nanosecond past writes; one before skips.
    let t = when();
    let (due, a) = due_at(t);
    let mut fs = due;
    assert(read_is(read_at(inout fs, a, t, 2), 0, t));
    let past = at(t.secs, t.nanos + 1);
    assert(read_is(read_at(inout fs, a, past, 1), 1, past));
    assert(!fs.atime_due(a).unwrap());
    let (due, a) = due_at(t);
    let mut fs = due;
    let before = at(t.secs, t.nanos - 1);
    assert(read_is(read_at(inout fs, a, before, 2), 0, t));
}

// A read's access time is its own transaction, and best effort
// (Fs::note_read): whatever stops it, the read was served, so the time is
// dropped and the read still reports what it delivered.

// A clock at one time: the Rust's `|| past`.
struct Fixed {
    t: Time,
}

impl Clock for Fixed {
    fn now(inout self) -> Time {
        self.t
    }
}

// A clock that must not be asked.
struct Unasked {}

impl Clock for Unasked {
    fn now(inout self) -> Time {
        panic("asked the clock for a file not due")
    }
}

#[test]
fn a_read_note_past_the_changes_commits_once() {
    let t = when();
    let (due, a) = due_at(t);
    let mut fs = due;
    let past = at(t.secs + 1, t.nanos);
    let seq0 = fs.seq;
    let mut clock = Fixed { t: past };
    fs.note_read(a, inout clock);
    assert_eq(fs.seq - seq0, 1);
    assert(fs.iget(a).unwrap().atime == past);
    assert(!fs.changed());
    // Not due now: the clock is not even asked.
    let mut never = Unasked {};
    fs.note_read(a, inout never);
    assert_eq(fs.seq - seq0, 1);
    let mut again = remount(fs);
    ok(inout again);
}

#[test]
fn a_read_note_the_disk_refuses_is_dropped() {
    let t = when();
    let (due, a) = due_at(t);
    let mut fs = due;
    let before = fs.store.image();
    fs.store.cut_after(0, 0); // the disk refuses every write from here
    let mut clock = Fixed { t: at(t.secs + 1, t.nanos) };
    fs.note_read(a, inout clock);
    assert(!fs.changed()); // the refused time is still there to commit
    assert(!fs.mounted); // the next call mounts again, and meets the disk
    let disk = fs.store.disk_image();
    assert(disk.same(before)); // precondition: nothing reached the disk
    let mut up = Fs::new(disk);
    up.mount().unwrap();
    assert(up.iget(a).unwrap().atime == t);
    ok(inout up);
}

#[test]
fn a_read_note_that_meets_a_damaged_node_is_dropped() {
    let t = when();
    let (due, a) = due_at(t);
    let mut fs = due;
    let dir = fs.iget(ROOT_INO).unwrap();
    fs.iget(a).unwrap(); // cached, so the due check reads no node
    let s = fs.store.load(fs.root).unwrap();
    fs.store.set_word(s, N_SUM, 1); // the root no longer matches RT_SUM
    assert(fs.lookup(dir, "zz") == Err(E_IO)); // precondition
    let seq0 = fs.seq;
    let mut clock = Fixed { t: at(t.secs + 1, t.nanos) };
    fs.note_read(a, inout clock);
    assert(!fs.changed());
    assert_eq(fs.seq, seq0);
}

#[test]
fn a_read_note_leaves_another_change_alone() {
    // It commits on its own, so it must neither carry another change of
    // the call to the disk nor throw one away.
    let t = when();
    let (due, a) = due_at(t);
    let mut fs = due;
    let mut other = fs.iget(a).unwrap();
    other.mode = 384; // 0o600
    fs.iput(other).unwrap();
    let seq0 = fs.seq;
    let mut clock = Fixed { t: at(t.secs + 1, t.nanos) };
    fs.note_read(a, inout clock);
    assert_eq(fs.seq, seq0);
    assert(fs.changed());
    assert_eq(fs.iget(a).unwrap().mode, 384);
}

// A 243-block disk with the rotor, where `alloc` looks first, past block
// 40: an Fs a bigger disk has used.
fn rotor_past_40() -> Fs[MemStore] {
    let mut fs = new(243);
    let mut last = 0;
    for _ in 0..60 {
        last = fs.alloc(0).unwrap();
    }
    assert(last >= 40); // precondition: the rotor is past 40
    fs
}

#[test]
fn a_smaller_disk_after_a_bigger_one_allocates_only_its_own_blocks() {
    // The rotor must start again when the Fs takes another disk, by
    // format or by mount: alloc wraps from FS_SUPERS up to it, so one
    // left past the end hands out a block past the disk when the first
    // call finds every block of its own taken, as an unlink (the reserve
    // open) on a full disk does. A first call that finds a free block
    // puts the rotor back inside the disk, so that is the case to test.
    let small = new(40);
    let mut runs = 0;
    for how in 0..2 {
        let mut fs = rotor_past_40();
        if how == 0 {
            fs.format(40).unwrap();
        } else {
            fs.store = small.store.image();
            fs.mount().unwrap();
        }
        assert_eq(fs.blocks, 40);
        let mut taken = [0; 40];
        let mut n = 0;
        for b in 0..fs.blocks {
            if !fs.in_use(b) {
                taken[n] = b;
                n += 1;
            }
        }
        for i in 0..n {
            fs.used.set(taken[i]);
        }
        assert_eq(fs.free_blocks(), 0); // precondition
        // The Rust's with_reserve, its closure written out.
        let was = fs.open_reserve();
        let r = fs.alloc(0);
        fs.reserve_open = was;
        assert(r == Err(E_NOSPC));
        for i in 0..n {
            fs.used.clear(taken[i]);
        }
        counts_ok(fs);
        runs += 1;
    }
    assert_eq(runs, 2);
}

#[test]
fn an_inline_key_sorts_after_its_inodes_extents() {
    let inline = Key::inline(5);
    assert_eq(inline.len, 2);
    assert_eq(inline.w[0], 5);
    assert_eq(inline.w[1], K_INLINE);
    let last_extent = Key::extent(5, FS_MAX_BLOCKS);
    assert(cmp(inline.words(), last_extent.words()) == Trit::Pos);
    assert(cmp(inline.words(), Key::inode(6).words()) == Trit::Neg);
}

#[test]
fn size_value_inserts_zeros_then_grows_keeping_and_shrinks_cutting() {
    let mut fs = new(20);
    let f = fs.create(ROOT_INO, "small", T_FILE, MODE_FILE).unwrap().ino;
    // A later inode, whose record sits after f's value and so moves as
    // the value grows and shrinks.
    let g = fs.create(ROOT_INO, "later", T_FILE, MODE_FILE).unwrap().ino;
    let k = Key::inline(f);
    let (b, at) = fs.size_value(k, 10).unwrap();
    let s = fs.node(b).unwrap();
    for i in 0..10 {
        assert_eq(fs.store.word(s, at + i), 0); // a new value is zeros
    }
    for i in 0..10 {
        fs.store.set_word(s, at + i, i + 1);
    }
    // The words size_value named are the value's.
    let mut v = [0; VALUE_WORDS];
    assert_eq(inline_of(inout fs, f, inout v), 10);
    for i in 0..10 {
        assert_eq(v[i], i + 1);
    }

    fs.size_value(k, 700).unwrap();
    assert_eq(inline_of(inout fs, f, inout v), 700);
    for i in 0..10 {
        assert_eq(v[i], i + 1); // growing keeps the old words
    }
    for i in 10..700 {
        assert_eq(v[i], 0); // and the new ones are zeros
    }

    let (b, _) = fs.size_value(k, 4).unwrap();
    assert_eq(inline_of(inout fs, f, inout v), 4); // shrinking cuts the tail
    for i in 0..4 {
        assert_eq(v[i], i + 1);
    }
    let s = fs.node(b).unwrap();
    let end = node::end(fs.store, s);
    for i in end..BLOCK_WORDS {
        assert_eq(fs.store.word(s, i), 0); // a node's unused words stay zero
    }

    set_size(inout fs, f, 12);
    assert_eq(fs.iget(g).unwrap().typ, T_FILE);
    fs.commit().unwrap();
    ok(inout fs);
    let mut again = remount(fs);
    ok(inout again);
    assert_eq(inline_of(inout again, f, inout v), 4);
    for i in 0..4 {
        assert_eq(v[i], i + 1);
    }
    // The record after the value moved with it.
    assert_eq(again.iget(g).unwrap().typ, T_FILE);
}

// A file "inline" with the value 1 to 10 and a size of 30.
fn make_inline(inout fs: Fs[MemStore]) -> Word {
    let f = fs.create(ROOT_INO, "inline", T_FILE, MODE_FILE).unwrap().ino;
    let ten = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
    set_inline(inout fs, f, ten[..]);
    set_size(inout fs, f, 30);
    f
}

// The root leaf's free words; it must still be a leaf.
fn root_free(inout fs: Fs[MemStore]) -> Word {
    let s = fs.node(fs.root).unwrap();
    assert_eq(node::level(fs.store, s), 0); // precondition: the root is still a leaf
    node::ROOM - node::used(fs.store, s)
}

// Grow a 10-word inline value to INLINE_MAX's in a leaf with less room
// than the growth, its file made `first` (its records in the left half)
// or near the end (in the right): the block size_value named and the two
// halves.
fn grow_in_a_full_leaf(first: bool) {
    let mut fs = new(40);
    let words = INLINE_WORDS;
    let growth = words - 10;
    let mut f = if first { make_inline(inout fs) } else { 0 };
    let mut n = 0;
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    loop {
        let left = root_free(inout fs);
        if f == 0 && left < 1000 {
            f = make_inline(inout fs);
        } else if f != 0 && left < growth {
            break;
        } else {
            let m = numbered(inout name, "fill-", n, 4, "");
            fs.create(ROOT_INO, name[0..m], T_FILE, MODE_FILE).unwrap();
            n += 1;
        }
    }
    ok(inout fs);
    let (b, _) = fs.size_value(Key::inline(f), words).unwrap();
    let s = fs.node(fs.root).unwrap();
    // The leaf split in two.
    assert_eq(node::level(fs.store, s), 1);
    assert_eq(node::count(fs.store, s), 2);
    let second = node::ITEMS + node::size(fs.store, s, node::ITEMS);
    let half = if first { node::ITEMS } else { second };
    // The value is in the half it was in.
    assert_eq(b, node::value(fs.store, s, half, CH_BLOCK));
    set_size(inout fs, f, INLINE_MAX);
    // The halves' sums are filled in at the commit, and records checks
    // them.
    fs.commit().unwrap();
    let mut value = [0; VALUE_WORDS];
    assert_eq(inline_of(inout fs, f, inout value), words);
    for i in 0..10 {
        assert_eq(value[i], i + 1); // the old words kept
    }
    for i in 10..words {
        assert_eq(value[i], 0);
    }
    ok(inout fs);
    let mut again = remount(fs);
    ok(inout again);
    let mut v = [0; VALUE_WORDS];
    assert_eq(inline_of(inout again, f, inout v), words);
    for i in 0..words {
        assert_eq(v[i], value[i]);
    }
}

#[test]
fn size_value_splits_a_full_leaf_and_keeps_the_value() {
    grow_in_a_full_leaf(true);
    grow_in_a_full_leaf(false);
}

#[test]
fn size_value_refuses_a_value_past_an_eighth_of_a_leaf() {
    // The split leaves room in either half for an item that small, and
    // for nothing sure much bigger.
    let mut fs = new(20);
    let f = fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let image = fs.store.image();
    let k = Key::inline(f);
    let most = node::ROOM / 8 - IT_KEY - k.len;
    assert_eq(err_of(fs.size_value(k, most + 1)), E_INVAL);
    assert(fs.store.same(image)); // and changes nothing
    assert(fs.size_value(k, most).is_ok()); // the control: one word less is taken
}

#[test]
fn check_reports_an_inline_file_that_also_has_an_extent() {
    let mut fs = new(40);
    let both = fs.create(ROOT_INO, "both", T_FILE, MODE_FILE).unwrap().ino;
    put(inout fs, both, 0, 0, 0).unwrap();
    let two = [1, 2];
    set_inline(inout fs, both, two[..]);
    set_size(inout fs, both, 6);
    let wrong = fs.create(ROOT_INO, "wrong", T_FILE, MODE_FILE).unwrap().ino;
    set_inline(inout fs, wrong, two[..]);
    set_size(inout fs, wrong, 9); // three words' worth
    let dir = fs.create(ROOT_INO, "dir", T_DIR, MODE_DIR).unwrap().ino;
    let one = [1];
    set_inline(inout fs, dir, one[..]);
    let bad = check::check(inout fs);
    assert_eq(bad.len(), 3);
    let mut t = Text::new();
    t.s("file ");
    t.num(both);
    t.s(": both inline data and extents");
    assert_eq(saying(bad, t.text()), 1);
    let mut t = Text::new();
    t.s("file ");
    t.num(wrong);
    t.s(": 2 words inline for size 9, should be 3");
    assert_eq(saying(bad, t.text()), 1);
    let mut t = Text::new();
    t.s("directory ");
    t.num(dir);
    t.s(": has inline data");
    assert_eq(saying(bad, t.text()), 1);
}

// An inline file whose size is past its value's trytes is refused, not
// read: the file server copies up to the size from the value's first
// word, so it would hand out the next item's words as the file's. Only a
// bug makes one (check reports it), so no read of it is right.
#[test]
fn reading_an_inline_file_sized_past_its_value_is_e_io() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap().ino;
    // A later inode, whose record follows f's value in the leaf.
    fs.create(ROOT_INO, "later", T_FILE, MODE_FILE).unwrap();
    let two = [1, 2];
    set_inline(inout fs, f, two[..]);
    set_size(inout fs, f, 6);
    // The control: two words hold six trytes.
    let control = match fs.read_at(f, 0) {
        Ok(Span::At(_, _)) => true,
        _ => false,
    };
    assert(control);
    set_size(inout fs, f, 7);
    assert(fs.read_at(f, 0) == Err(E_IO)); // seven trytes from two words
    assert(fs.read_at(f, 6) == Err(E_IO)); // at the first tryte past the value too
}

#[test]
fn check_reports_inline_data_past_inline_max_or_of_no_inode() {
    let mut fs = new(40);
    let big = fs.create(ROOT_INO, "big", T_FILE, MODE_FILE).unwrap().ino;
    let size = INLINE_MAX + 3;
    let zeros = [0; PAST_WORDS];
    set_inline(inout fs, big, zeros[..]);
    set_size(inout fs, big, size);
    let none = fs.next_ino + 5;
    let one = [1];
    set_inline(inout fs, none, one[..]);
    let bad = check::check(inout fs);
    assert_eq(bad.len(), 2);
    let mut t = Text::new();
    t.s("file ");
    t.num(big);
    t.s(": inline, but its size ");
    t.num(size);
    t.s(" is past ");
    t.num(INLINE_MAX);
    assert_eq(saying(bad, t.text()), 1);
    let mut t = Text::new();
    t.s("inline data of inode ");
    t.num(none);
    t.s(", which is not there");
    assert_eq(saying(bad, t.text()), 1);
}

// The words of an inline value of INLINE_MAX + 3 trytes.
const PAST_WORDS: Word = (INLINE_MAX + 3 + 2) / 3;

#[test]
fn a_version_5_disk_does_not_mount() {
    let mut fs = new(10);
    let mut sound = Fs::new(fs.store.image());
    assert(sound.mount() == Ok(())); // the control: the disk as made mounts
    // Both superblocks say version 5, each with its sum made right, so
    // that the version alone refuses them.
    for b in 0..FS_SUPERS {
        let s = fs.store.load(b).unwrap();
        fs.store.set_word(s, word_of(FS_HEAD_VERSION), 5);
        let sum = fs.store.sum_words(s, SB_WORDS, SB_SUM);
        fs.store.set_word(s, SB_SUM, sum);
    }
    let mut old = Fs::new(fs.store.image());
    assert(old.mount() == Err(E_NOFS));
    // Another version, not damage.
    for i in 0..SUPERS {
        assert(old.supers[i] == Super::Missing);
    }
}

// The record inode `ino` has in the cache slot with_inode gives: the
// Rust's `with_inode(ino, |n| *n)`.
fn lent(inout fs: Fs[MemStore], ino: Word) -> Result[Inode, Word] {
    let k = fs.with_inode(ino)?;
    match fs.icache[k] {
        Some(n) => Ok(n),
        None => Err(E_IO),
    }
}

// Inode `ino`'s record as the tree holds it, decoded.
fn stored(inout fs: Fs[MemStore], ino: Word) -> Inode {
    let mut it = Item::new();
    assert(fs.get(Key::inode(ino), inout it).unwrap());
    Inode::from_words(ino, it.value())
}

#[test]
fn with_inode_lends_the_record_the_tree_holds() {
    // The oracle is the tree's own record, decoded, not iget (which is
    // with_inode now): warm, cold, and for each of a dir and a file.
    let mut fs = new(20);
    let d = fs.create(ROOT_INO, "d", T_DIR, MODE_DIR).unwrap();
    let f = fs.create(d.ino, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let inos = [ROOT_INO, d.ino, f.ino];
    let mut cold = Fs::new(MemStore::new(20));
    for i in 0..3 {
        let ino = inos[i];
        let want = stored(inout fs, ino);
        assert(lent(inout fs, ino) == Ok(want)); // warm
        remount_onto(fs, inout cold);
        assert(lent(inout cold, ino) == Ok(want)); // cold
    }
    assert(lent(inout fs, f.ino) == Ok(f)); // the file as created
    // What the slot holds comes back as it is.
    let k = fs.with_inode(f.ino).unwrap();
    let (dir, size) = match fs.icache[k] {
        Some(n) => (n.is_dir(), n.size),
        None => (true, -1),
    };
    assert(!dir);
    assert_eq(size, 0);
    // A missing inode is E_IO, as iget says. (The Rust's closure that
    // must not run has no counterpart: there is no closure.)
    let missing = fs.next_ino + 5;
    assert_eq(err_of(fs.iget(missing)), E_IO);
    assert_eq(err_of(fs.with_inode(missing)), E_IO);
}

// Inode `ino`'s size and mode, as with_inode lends them.
fn size_mode(inout fs: Fs[MemStore], ino: Word) -> (Word, Word) {
    let n = lent(inout fs, ino).unwrap();
    (n.size, n.mode)
}

#[test]
fn with_inode_after_an_iput_sees_the_new_fields() {
    let mut fs = new(20);
    let f = fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let (size, mode) = size_mode(inout fs, f.ino);
    assert_eq(size, 0);
    assert_eq(mode, MODE_FILE);
    let mut node = fs.iget(f.ino).unwrap();
    node.size = 12345;
    node.mode = 384; // 0o600
    fs.iput(node).unwrap();
    let (size, mode) = size_mode(inout fs, f.ino); // before the commit
    assert_eq(size, 12345);
    assert_eq(mode, 384);
    fs.commit().unwrap();
    let (size, mode) = size_mode(inout fs, f.ino); // after it
    assert_eq(size, 12345);
    assert_eq(mode, 384);
    let mut again = remount(fs);
    let (size, mode) = size_mode(inout again, f.ino); // after a mount
    assert_eq(size, 12345);
    assert_eq(mode, 384);
}

#[test]
fn with_inode_never_lends_what_an_abort_took_back() {
    let mut fs = new(20);
    let f = fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = 99;
    fs.iput(node).unwrap();
    assert_eq(lent(inout fs, f.ino).unwrap().size, 99);
    fs.abort();
    assert_eq(lent(inout fs, f.ino).unwrap().size, 0);
}

// The cache slot holding inode `ino`, found by a search of the cache:
// the Rust's `slot`, an address there.
fn slot_of(fs: Fs[MemStore], ino: Word) -> Word {
    for k in 0..CACHED {
        if let Some(c) = fs.icache[k] {
            if c.ino == ino {
                return k;
            }
        }
    }
    -1
}

#[test]
fn with_inode_lends_the_cached_inode_itself_not_a_copy() {
    // A copy is what the read path pays for: what with_inode gives is the
    // cache's slot, on a hit and after a miss read the record in. The
    // Rust compares the address it lends with the slot's; here it gives
    // the slot, which is compared with where the record is.
    let mut fs = new(20);
    let mut files = [0; CACHED + 3];
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for i in 0..CACHED + 2 {
        let m = numbered(inout name, "f", i, 0, "");
        files[i] = fs.create(ROOT_INO, name[0..m], T_FILE, MODE_FILE).unwrap().ino;
    }
    files[CACHED + 2] = files[0];
    fs.commit().unwrap();
    let mut fs = remount(fs); // nothing cached
    for i in 0..CACHED + 3 {
        let ino = files[i];
        let k = fs.with_inode(ino).unwrap();
        assert_eq(k, slot_of(fs, ino));
        let again = fs.with_inode(ino).unwrap();
        assert_eq(again, k); // a hit gives the same slot
    }
}

#[test]
fn a_leaf_search_from_any_item_finds_what_one_from_the_first_does() {
    // node::find_from may be told to start at any item: when the item
    // there is past the key, the walk goes back to the first. A start at
    // the end or past it is from the first, as fs_find takes it.
    let mut fs = new(60);
    files_with_extents(inout fs, 0, 30);
    let root = fs.root;
    let s = fs.node(root).unwrap();
    assert_eq(node::level(fs.store, s), 0); // precondition: the root is a leaf
    let mut keys = [Key::empty(); KEYS];
    let nk = all_keys(inout fs, inout keys);
    let s = fs.node(root).unwrap();
    let mut starts = [0; 400];
    let mut ns = 0;
    let mut pos = node::ITEMS;
    while pos < node::end(fs.store, s) {
        starts[ns] = pos;
        ns += 1;
        pos += node::size(fs.store, s, pos);
    }
    starts[ns] = pos; // the end
    starts[ns + 1] = pos + 4; // and past it
    ns += 2;
    let mut probes = [Key::empty(); PROBES];
    let np = around(keys[0..nk], inout probes);
    for i in 0..np {
        let p = probes[i];
        for st in 0..2 {
            let strict = st == 1;
            let want = node::find(fs.store, s, p.words(), strict);
            for j in 0..ns {
                let got = node::find_from(fs.store, s, starts[j], p.words(), strict);
                assert(got == want);
            }
        }
    }
}

// A store that counts the words read, to see what a search costs.
struct Words {
    disk: MemStore,
    n: UnsafeCell[Word],
}

impl Store for Words {
    fn load(inout self, b: Word) -> Result[Word, Word] {
        self.disk.load(b)
    }
    fn zeros(inout self, b: Word) -> Result[Word, Word] {
        self.disk.zeros(b)
    }
    fn word(self, s: Word, i: Word) -> Word {
        // SAFETY: one hart, and the count is this store's own.
        unsafe {
            *self.n.get() += 1;
        }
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

// The words the seek of `last` reads on a mount of `image`, after a seek
// of `after` if it is given.
fn seek_cost(image: MemStore, after: Option[Key], last: Key) -> Word {
    let mut fs = Fs::new(Words { disk: image.image(), n: UnsafeCell::new(0) });
    fs.mount().unwrap();
    let mut it = Item::new();
    if let Some(k) = after {
        assert(fs.seek(k, false, inout it).unwrap());
    }
    // SAFETY: as in Words::word.
    let n = unsafe { *fs.store.n.get() };
    assert(fs.seek(last, false, inout it).unwrap());
    let m = unsafe { *fs.store.n.get() };
    m - n
}

#[test]
fn a_seek_after_one_in_the_same_leaf_starts_where_that_one_ended() {
    let mut fs = new(60);
    files_with_extents(inout fs, 0, 30);
    fs.commit().unwrap();
    let s = fs.node(fs.root).unwrap();
    assert_eq(node::level(fs.store, s), 0); // precondition: the root is a leaf
    let mut keys = [Key::empty(); KEYS];
    let nk = all_keys(inout fs, inout keys);
    let before = keys[nk - 2];
    let last = keys[nk - 1];
    let image = fs.store.image();
    let warm = seek_cost(image, Some(before), last);
    let cold = seek_cost(image, None, last);
    // Words read from the cursor, against from the first item.
    assert(warm * 4 < cold);
}

pub const LEAVES: Word = 400;

// The blocks of the tree's leaves, by a walk of its nodes that searches
// none of them, so that it leaves the leaf cursor as it was. Into `out`:
// how many.
fn leaf_blocks(inout fs: Fs[MemStore], inout out: [Word; LEAVES]) -> Word {
    let mut n = 0;
    let mut todo = [0; LEAVES];
    let mut top = 0;
    todo[0] = fs.root;
    top = 1;
    while top > 0 {
        top -= 1;
        let b = todo[top];
        let s = fs.node(b).unwrap();
        if node::level(fs.store, s) == 0 {
            out[n] = b;
            n += 1;
            continue;
        }
        let mut pos = node::ITEMS;
        while pos < node::end(fs.store, s) {
            todo[top] = node::value(fs.store, s, pos, CH_BLOCK);
            top += 1;
            pos += node::size(fs.store, s, pos);
        }
    }
    n
}

// Where each item of the node in block `b` starts, into `out`: how many.
fn item_starts(inout fs: Fs[MemStore], b: Word, inout out: [Word; 400]) -> Word {
    let s = fs.node(b).unwrap();
    let mut n = 0;
    let mut pos = node::ITEMS;
    while pos < node::end(fs.store, s) {
        out[n] = pos;
        n += 1;
        pos += node::size(fs.store, s, pos);
    }
    n
}

fn has(list: [Word], x: Word) -> bool {
    for i in 0..list.len() {
        if list[i] == x {
            return true;
        }
    }
    false
}

// An inode key well past any the filesystem hands out.
fn big(i: Word) -> Key {
    Key::inode(1000000 + i)
}

#[test]
fn a_leaf_cursor_is_not_used_once_its_block_holds_another_leaf() {
    // The cursor names a leaf by its block. A committed leaf that changes
    // is copied, its block freed at the commit and free at the next, and
    // then it may hold another leaf, its items elsewhere: the generation,
    // which every change moves on, is what tells the remembered position
    // from one in the leaf there now.
    let mut fs = new(600);
    let mut v = [0; 43];
    for i in 0..300 {
        for j in 0..40 {
            v[j] = i;
        }
        fs.put(big(2 * i), v[0..40]).unwrap();
    }
    fs.commit().unwrap();
    let mut it = Item::new();
    // A key a few items into its leaf, sought: the cursor is there.
    let mut i = 150;
    let mut l = 0;
    let mut at = 0;
    loop {
        assert(fs.seek(big(2 * i), false, inout it).unwrap());
        // Precondition: a committed leaf is remembered.
        let (cl, cat, _) = fs.cursor.expect("a committed leaf is remembered");
        if cat > node::ITEMS + 200 {
            l = cl;
            at = cat;
            break;
        }
        i += 1;
    }
    // Changes and commits with no search between them: each round puts
    // keys of another size among the old ones, in every leaf.
    let mut reused = false;
    let mut leaves = [0; LEAVES];
    let mut starts = [0; 400];
    for round in 0..40 {
        let mut i = round % 7;
        while i < 300 {
            let n = 41 + i % 3;
            for j in 0..n {
                v[j] = round;
            }
            fs.put(big(2 * i + 1), v[0..n]).unwrap();
            i += 7;
        }
        fs.commit().unwrap();
        let nl = leaf_blocks(inout fs, inout leaves);
        if has(leaves[0..nl], l) {
            let ns = item_starts(inout fs, l, inout starts);
            if !has(starts[0..ns], at) {
                reused = true;
                break;
            }
        }
    }
    // Precondition: the block holds another leaf, with no item where the
    // cursor was.
    assert(reused);
    // Each key of the leaf there now, sought first thing: found.
    let ns = item_starts(inout fs, l, inout starts);
    let mut keys = [Key::empty(); 400];
    let s = fs.node(l).unwrap();
    for j in 0..ns {
        keys[j] = node::key(fs.store, s, starts[j]);
    }
    for j in 0..ns {
        assert(fs.seek(keys[j], false, inout it).unwrap());
        assert(same_key(it.key, keys[j]));
    }
}

#[test]
fn the_root_a_delete_gave_way_to_is_not_remembered() {
    // A root with one child gives way to it (Fs::delete): a committed
    // leaf, not fresh, that is checked by its own sum alone until the
    // commit, as a fresh one is, so no position in it is remembered.
    let mut fs = new(200);
    let mut v = [0; 40];
    for i in 0..200 {
        for j in 0..40 {
            v[j] = i;
        }
        fs.put(big(i), v[..]).unwrap();
    }
    fs.commit().unwrap();
    let mut leaves = [0; LEAVES];
    let nl = leaf_blocks(inout fs, inout leaves);
    assert_eq(nl, 2); // precondition: two leaves under the root
    let first = fs.node(fs.root).unwrap();
    let left = node::value(fs.store, first, node::ITEMS, CH_BLOCK);
    let right = if leaves[0] != left { leaves[0] } else { leaves[1] };
    let mut starts = [0; 400];
    let ns = item_starts(inout fs, left, inout starts);
    let mut doomed = [Key::empty(); 400];
    let s = fs.node(left).unwrap();
    for j in 0..ns {
        doomed[j] = node::key(fs.store, s, starts[j]);
    }
    for j in 0..ns {
        assert(fs.delete(doomed[j]).unwrap());
    }
    assert_eq(fs.root, right); // precondition: the right leaf is the root
    // Precondition: neither the live root nor fresh.
    assert(fs.root != fs.live.root && !fs.fresh.has(fs.root));
    let mut it = Item::new();
    let ns = item_starts(inout fs, right, inout starts);
    let s = fs.node(right).unwrap();
    let last = node::key(fs.store, s, starts[ns - 1]);
    assert(fs.seek(last, false, inout it).unwrap());
    assert(same_key(it.key, last));
    // A search of the root a delete gave way to is not remembered.
    assert(fs.cursor.is_none());
    fs.commit().unwrap();
    assert(fs.seek(last, false, inout it).unwrap());
    // Once committed it is the live root, and remembered.
    assert(fs.cursor.is_some());
}

// Seal a damaged leaf as node::seal sealed it before #220: the sum over
// its words up to N_USED as it reads, the block's end at most.
fn reseal(inout st: MemStore, s: Word) {
    st.set_word(s, N_SEQ, 1);
    let used = st.word(s, N_USED);
    let end = (node::ITEMS + used).min(BLOCK_WORDS);
    let sum = st.sum_words(s, end, N_SUM);
    st.set_word(s, N_SUM, sum);
}

fn add(inout st: MemStore, s: Word, i: Word, d: Word) {
    let w = st.word(s, i);
    st.set_word(s, i, w + d);
}

const TWO_32: Word = 4294967296;
const DAMAGES: Word = 22;

// The damage case `c` does to a sound leaf in slot `s`, before it is
// sealed again (all but the sum's own case), so that verify judges the
// damage and not a stale sum. Words past 2^32 are the #204 bug class: a
// 32-bit `as usize` would take them for small ones. The Rust's list of
// (what, damage, verify's answer, sealed again), its damages functions
// as cases here; the answers and seals are `damage_wants` and
// `damage_seals`.
fn damage(inout st: MemStore, s: Word, c: Word) {
    let it = N_ITEMS;
    if c == 0 {
        // sound
    } else if c == 1 {
        add(inout st, s, 0, 1); // magic
    } else if c == 2 {
        st.set_word(s, N_LEVEL, -1);
    } else if c == 3 {
        st.set_word(s, N_LEVEL, 7);
    } else if c == 4 {
        st.set_word(s, N_LEVEL, 8);
    } else if c == 5 {
        st.set_word(s, N_USED, -1);
    } else if c == 6 {
        st.set_word(s, N_USED, node::ROOM + 1);
    } else if c == 7 {
        add(inout st, s, N_USED, TWO_32);
    } else if c == 8 {
        add(inout st, s, N_USED, 6); // past the items
    } else if c == 9 {
        add(inout st, s, N_USED, -1); // short of the items
    } else if c == 10 {
        st.set_word(s, N_COUNT, -1);
    } else if c == 11 {
        let u = st.word(s, N_USED);
        st.set_word(s, N_COUNT, u + 1); // count above used
    } else if c == 12 {
        add(inout st, s, N_COUNT, TWO_32);
    } else if c == 13 {
        add(inout st, s, N_COUNT, -1);
    } else if c == 14 {
        add(inout st, s, N_COUNT, 1);
    } else if c == 15 {
        st.set_word(s, it + IT_KLEN, -1);
    } else if c == 16 {
        st.set_word(s, it + IT_KLEN, KEY_MAX + 1);
    } else if c == 17 {
        add(inout st, s, it + IT_KLEN, TWO_32);
    } else if c == 18 {
        st.set_word(s, it + IT_VLEN, -1);
    } else if c == 19 {
        st.set_word(s, it + IT_VLEN, node::ROOM + 1);
    } else if c == 20 {
        add(inout st, s, it + IT_VLEN, TWO_32);
    } else {
        add(inout st, s, N_SUM, 1); // sum off by one
    }
}

// verify's answer to each case, 0 for Ok: only the sound leaf and level
// 7 pass.
fn damage_wants(c: Word) -> Word {
    if c == 0 || c == 3 { 0 } else { E_IO }
}

// Whether each case is sealed again: not "used -1" (sealing sums up to
// N_USED, and -1 words is past any end) nor the sum's own.
fn damage_seals(c: Word) -> bool {
    c != 5 && c != 21
}

// verify's answer as a word, 0 for Ok.
fn verified(st: MemStore, s: Word) -> Word {
    err_of(node::verify(st, s))
}

// verify's answer on each damaged leaf, as it is today: the migration
// moves these reads to `Word` and must not move one answer.
#[test]
fn verify_judges_each_damaged_leaf_as_it_always_has() {
    let mut st = MemStore::new(4);
    for c in 0..DAMAGES {
        st.renew(4);
        let s = st.zeros(2).unwrap();
        node::init(inout st, s, 0);
        for ino in 5..8 {
            let k = Key::inode(ino);
            let end = node::end(st, s);
            let v = [ino, 2 * ino];
            node::insert(inout st, s, end, k, v[..]);
        }
        node::seal(inout st, s, 1);
        assert_eq(verified(st, s), 0); // precondition: the leaf is sound
        damage(inout st, s, c);
        if damage_seals(c) {
            reseal(inout st, s);
        }
        assert_eq(verified(st, s), damage_wants(c));
    }
}

// The same damage to a mounted filesystem's root leaf: the mount refuses
// it, and the checker says why without reading past what verify allowed.
#[test]
fn a_damaged_root_leaf_is_refused_and_explained_never_a_panic() {
    let mut fs = new(20);
    fs.create(ROOT_INO, "a", T_FILE, MODE_FILE).unwrap();
    fs.create(ROOT_INO, "b", T_FILE, MODE_FILE).unwrap();
    fs.create(ROOT_INO, "c", T_FILE, MODE_FILE).unwrap();
    fs.commit_both().unwrap();
    let root = fs.root;
    let mut st = fs.store.image();
    let mut again = Fs::new(fs.store.image());
    for c in 0..DAMAGES {
        if damage_wants(c) == 0 {
            continue;
        }
        st.assign(fs.store);
        let s = st.load(root).unwrap();
        assert_eq(node::level(st, s), 0); // precondition: the root is a leaf
        damage(inout st, s, c);
        if damage_seals(c) {
            reseal(inout st, s);
        }
        again.store.assign(st);
        again.reset();
        assert(again.mount() == Err(E_IO));
        let why = check::why_not_mounted(inout again).text();
        assert(why.n > 0);
    }
}

#[test]
fn copying_words_within_one_slot_is_a_move() {
    // tryfs copies between two slots, but the trait lets a caller name
    // one slot twice: the copy must then be move_words', whichever way
    // the ranges overlap, not a forward loop that reads what it has just
    // written (#222; the file server's own copy is ptr::copy for this).
    let cases = [(0, 2), (2, 0)];
    let mut st = MemStore::new(1);
    for c in 0..2 {
        let (src, to) = cases[c];
        st.renew(1);
        let s = st.zeros(0).unwrap();
        let mut want = [0; 8];
        for i in 0..8 {
            want[i] = i + 1;
            st.set_word(s, i, i + 1);
        }
        st.copy_words(s, src, s, to, 5);
        let was = want;
        for i in 0..5 {
            want[to + i] = was[src + i];
        }
        for i in 0..8 {
            assert_eq(st.word(s, i), want[i]);
        }
    }
}
