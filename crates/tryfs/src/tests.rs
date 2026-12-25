//! The filesystem on a disk in memory, checked after every change.

use trynum::Word;

use std::collections::BTreeMap;
use std::string::String;
use std::vec::Vec;

use crate::data_tests::put;
use crate::fs::{Fs, Inode, Time, CACHED};
use crate::key::NAME_LEN;
use crate::consts::*;
use crate::layout;
use crate::fs::SUPERS;
use crate::mem::MemStore;
use crate::node;
use crate::store::Store;
use crate::tree::Item;

/// A word from a literal or a test's own number (#220's plan, pattern
/// 12).
pub(crate) const fn w(v: i64) -> Word {
    Word::new(v)
}

/// A page's trytes, as an array length.
pub(crate) const PAGE_LEN: usize = crate::layout::PAGE as usize;

/// The checker's findings, as text.
pub(crate) fn check<S: Store>(fs: &mut Fs<S>) -> Vec<String> {
    crate::check::check(fs).iter().map(|e| e.text()).collect()
}

/// Why the mount failed, as text.
pub(crate) fn why_not_mounted<S: Store>(fs: &mut Fs<S>) -> String {
    crate::check::why_not_mounted(fs).text()
}

/// The words of `v`, for a value written out in a test.
pub(crate) fn ws(v: &[i64]) -> Vec<Word> {
    v.iter().map(|&x| w(x)).collect()
}

pub(crate) fn cps(s: &str) -> Vec<trynum::Tryte> {
    s.chars().map(|c| trynum::Tryte::new(c as i32)).collect()
}

pub(crate) fn new(blocks: usize) -> Fs<MemStore> {
    let mut fs = Fs::new(MemStore::new(blocks));
    fs.now = Time { secs: w(1_800_000_000), nanos: w(5) };
    fs.format(w(blocks as i64)).unwrap();
    fs
}

pub(crate) fn ok(fs: &mut Fs<MemStore>) {
    counts_ok(fs);
    let bad = check(fs);
    assert!(bad.is_empty(), "{bad:#?}");
}

/// The counts the free blocks and the release read, kept as blocks
/// change ([`crate::bits::Bits::len`]), agree with a walk of the words.
pub(crate) fn counts_ok(fs: &Fs<MemStore>) {
    assert_eq!(fs.used.len().to_i64(), fs.used.count(fs.blocks).to_i64(), "used: kept against walked");
    assert_eq!(fs.held.len().to_i64(), fs.held.count(fs.blocks).to_i64(), "held: kept against walked");
}

/// Damage word `word` of block `block` in a disk image: its low tryte's
/// low byte xored with 1, a bit the disk lost.
pub(crate) fn flip(image: &mut [u8], block: usize, word: usize) {
    image[(block * PAGE_LEN + 3 * word) * 2] ^= 1;
}

/// Mount the disk afresh from its image, as another program would.
pub(crate) fn remount(fs: &Fs<MemStore>) -> Fs<MemStore> {
    let mut again = Fs::new(MemStore::from_image(&fs.store.image()).unwrap());
    again.mount().unwrap();
    again
}

pub(crate) fn names(fs: &mut Fs<MemStore>, dir: i64) -> Vec<String> {
    let mut out = Vec::new();
    let mut it = Item::new();
    let mut after = None;
    while fs.next_entry(w(dir), after.as_ref(), &mut it).unwrap() {
        let mut name = [trynum::Tryte::ZERO; NAME_LEN];
        let n = it.key.name(&mut name);
        out.push(name[..n].iter().map(|&c| Word::from(c).to_u32().and_then(char::from_u32).unwrap()).collect());
        after = Some(it.key);
    }
    out
}

#[test]
fn a_new_filesystem_is_an_empty_root() {
    let mut fs = new(10);
    ok(&mut fs);
    let root = fs.iget(ROOT_INO).unwrap();
    assert!(root.is_dir());
    assert_eq!((root.links, root.size, root.parent), (w(2), w(2), ROOT_INO));
    assert_eq!(root.mtime, Time { secs: w(1_800_000_000), nanos: w(5) });
    assert_eq!(fs.free_blocks(), w(10 - 3)); // two superblocks and the leaf
    let mut fs = remount(&fs);
    ok(&mut fs);
    assert_eq!(fs.inodes, w(1));
}

#[test]
fn a_blank_disk_is_no_filesystem() {
    let mut fs = Fs::new(MemStore::new(4));
    assert_eq!(fs.mount(), Err(E_NOFS));
}

#[test]
fn a_damaged_node_is_noticed() {
    let fs = new(10);
    let mut image = fs.store.image();
    let root = index(fs.root);
    let at = (root * PAGE_LEN + 3 * N_ITEMS as usize + 5) * 2; // inside the root's item
    image[at] ^= 1;
    let mut bad = Fs::new(MemStore::from_image(&image).unwrap());
    assert_eq!(bad.mount(), Err(E_IO));
}

#[test]
fn a_walk_asks_each_directory_it_searches_and_new_files_are_the_owners() {
    let mut fs = new(20);
    fs.owner = (w(7), w(8));
    let a = fs.create(ROOT_INO, &cps("a"), T_DIR, MODE_DIR).unwrap();
    let f = fs.create(a.ino, &cps("f"), T_FILE, MODE_FILE).unwrap();
    assert_eq!((a.uid, a.gid, f.uid, f.gid), (w(7), w(8), w(7), w(8)));
    // Only the root may be searched: a/f is out of reach, a itself not.
    let only_root = |d: &Inode| d.ino == ROOT_INO;
    assert_eq!(fs.walk_path_with(ROOT_INO, &cps("a/f"), only_root).err(), Some(E_ACCES));
    let last = fs.walk_path_with(ROOT_INO, &cps("a"), only_root).unwrap();
    assert_eq!(last.dir, ROOT_INO);
    // A path with no last name searches nothing.
    assert!(fs.walk_path_with(ROOT_INO, &cps("/"), |_| false).is_ok());
}

#[test]
fn files_and_directories_come_and_go() {
    let mut fs = new(20);
    let a = fs.create(ROOT_INO, &cps("a"), T_DIR, MODE_DIR).unwrap();
    let f = fs.create(a.ino, &cps("notes"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(fs.resolve(ROOT_INO, &cps("/a/notes")).unwrap(), f.ino);
    assert_eq!(fs.resolve(a.ino, &cps("../a/./notes")).unwrap(), f.ino);
    assert_eq!(fs.resolve(ROOT_INO, &cps("a/notes/x")), Err(E_NOTDIR));
    assert_eq!(fs.resolve(ROOT_INO, &cps("b")), Err(E_NOENT));
    assert_eq!(fs.resolve(ROOT_INO, &cps("")), Err(E_NOENT));
    assert_eq!(fs.iget(ROOT_INO).unwrap().links, w(3));
    assert_eq!(fs.create(a.ino, &cps("notes"), T_FILE, MODE_FILE).unwrap_err(), E_EXIST);
    assert_eq!(fs.create(a.ino, &cps("a b"), T_FILE, MODE_FILE).unwrap_err(), E_INVAL);
    let long = "x".repeat(NAME_MAX as usize + 1);
    assert_eq!(fs.create(a.ino, &cps(&long), T_FILE, MODE_FILE).unwrap_err(), E_NAMETOOLONG);
    assert_eq!(fs.rmdir(ROOT_INO, &cps("a")), Err(E_NOTEMPTY));
    assert_eq!(fs.unlink(ROOT_INO, &cps("a")), Err(E_ISDIR));
    fs.unlink(a.ino, &cps("notes")).unwrap();
    fs.rmdir(ROOT_INO, &cps("a")).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(fs.inodes, w(1));
    // Two superblocks and the leaf; what the last commit freed, the tree
    // before it, is held until the next.
    assert_eq!(fs.free_blocks() + fs.held_count(), w(20 - 3));
}

#[test]
fn a_directory_lists_in_name_order() {
    let mut fs = new(20);
    for n in ["pear", "apple", "fig", "Banana", "apple2", "a"] {
        fs.create(ROOT_INO, &cps(n), T_FILE, MODE_FILE).unwrap();
    }
    fs.commit().unwrap();
    assert_eq!(names(&mut fs, ROOT_INO.to_i64()), ["Banana", "a", "apple", "apple2", "fig", "pear"]);
}

#[test]
fn many_files_split_the_tree_and_go_again() {
    let mut fs = new(200);
    let n = 2000;
    for i in 0..n {
        let name = std::format!("file-{i:05}-with-a-longer-name");
        fs.create(ROOT_INO, &cps(&name), T_FILE, MODE_FILE).unwrap();
        if i % 500 == 0 {
            fs.commit().unwrap();
        }
    }
    fs.commit().unwrap();
    ok(&mut fs);
    let root = fs.root;
    let s = fs.node(root).unwrap();
    assert!(crate::node::level(&fs.store, s).to_i64() >= 1, "2000 files fit one leaf?");
    let mut again = remount(&fs);
    ok(&mut again);
    assert_eq!(names(&mut again, ROOT_INO.to_i64()).len(), n);
    for i in (0..n).rev() {
        let name = std::format!("file-{i:05}-with-a-longer-name");
        fs.unlink(ROOT_INO, &cps(&name)).unwrap();
        if i % 300 == 0 {
            fs.commit().unwrap();
            ok(&mut fs);
        }
    }
    // Both superblocks: the settled count, nothing held.
    fs.commit_both().unwrap();
    ok(&mut fs);
    // Two superblocks and the leaf.
    assert_eq!(fs.free_blocks(), w(200 - 3), "the tree shrank back to one leaf");
}

#[test]
fn an_aborted_call_leaves_the_disk_as_it_was() {
    let mut fs = new(20);
    fs.create(ROOT_INO, &cps("kept"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let image = fs.store.image();
    let free = fs.free_blocks();
    let held = fs.held_count();
    assert!(held > w(0), "the commit's old leaf is held");
    fs.create(ROOT_INO, &cps("lost"), T_DIR, MODE_DIR).unwrap();
    let f = fs.resolve(ROOT_INO, &cps("kept")).unwrap();
    put(&mut fs, f.to_i64(), 0, &[]).unwrap();
    fs.abort();
    assert_eq!(fs.store.image(), image);
    assert_eq!((fs.free_blocks(), fs.held_count()), (free, held), "what the last commit freed stays held");
    assert_eq!(names(&mut fs, ROOT_INO.to_i64()), ["kept"]);
    ok(&mut fs);
}

#[test]
fn the_old_tree_stays_on_the_disk_until_the_commit() {
    // Copy-on-write: a change never writes over a block the committed
    // tree uses, so the image as committed still mounts as it was.
    let mut fs = new(20);
    fs.create(ROOT_INO, &cps("one"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let before = fs.store.image();
    let old_root = fs.root;
    fs.create(ROOT_INO, &cps("two"), T_FILE, MODE_FILE).unwrap();
    assert_ne!(fs.root, old_root);
    let mut mid = fs.store.image();
    // Everything but the superblocks may differ: put both old ones back,
    // as either may be the one a commit writes.
    let sb = 2 * PAGE_LEN * SUPERS;
    mid[..sb].copy_from_slice(&before[..sb]);
    let mut old = Fs::new(MemStore::from_image(&mid).unwrap());
    old.mount().unwrap();
    assert_eq!(names(&mut old, ROOT_INO.to_i64()), ["one"]);
    ok(&mut old);
}

#[test]
fn file_blocks_grow_extents_and_holes_read_as_none() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    for fb in 0..5 {
        put(&mut fs, f.ino.to_i64(), fb, &[]).unwrap();
    }
    let b9 = put(&mut fs, f.ino.to_i64(), 9, &[]).unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = w(10) * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    let b0 = fs.bmap(f.ino, w(0)).unwrap();
    for fb in 0..5 {
        assert_eq!(fs.bmap(f.ino, w(fb)).unwrap(), b0 + w(fb), "one extent");
    }
    assert_eq!(fs.bmap(f.ino, w(7)).unwrap(), NO_BLOCK);
    assert_eq!(fs.bmap(f.ino, w(9)).unwrap(), b9);
    let extents = crate::check::records(&mut fs).unwrap().iter().filter(|r| r.key.kind() == K_EXTENT).count();
    assert_eq!(extents, 2);
    fs.free_data(f.ino, w(3)).unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = w(3) * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(fs.bmap(f.ino, w(2)).unwrap(), b0 + w(2));
    assert_eq!(fs.bmap(f.ino, w(3)).unwrap(), NO_BLOCK);
    assert_eq!(fs.bmap(f.ino, w(9)).unwrap(), NO_BLOCK);
    // Settled counts, both superblocks naming the tree and nothing held,
    // so that the difference is the file's three blocks alone.
    fs.commit_both().unwrap();
    let free = fs.free_blocks();
    fs.unlink(ROOT_INO, &cps("data")).unwrap();
    fs.commit_both().unwrap();
    assert_eq!(fs.free_blocks(), free + w(3));
    ok(&mut fs);
}

/// The extent record of inode `ino` ending at file block `end` - 1.

fn extent_of(fs: &mut Fs<MemStore>, ino: i64, end: i64) -> crate::extent::Extent {
    let mut it = Item::new();
    assert!(fs.get(&crate::Key::extent(trynum::Word::new(ino), trynum::Word::new(end)), &mut it).unwrap(), "an extent ends at {end}");
    crate::extent::Extent::from_value(it.value()).expect("a sound extent")
}

#[test]
fn an_extent_records_the_commit_that_wrote_it() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    put(&mut fs, f.ino.to_i64(), 0, &[]).unwrap();
    fs.commit().unwrap();
    let c = fs.seq; // the commit that wrote block 0
    put(&mut fs, f.ino.to_i64(), 1, &[]).unwrap(); // grows the extent, in the next commit
    let mut node = fs.iget(f.ino).unwrap();
    node.size = w(2) * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    assert_eq!(fs.seq, c + w(1), "block 1 went out in a later commit");
    let e = extent_of(&mut fs, f.ino.to_i64(), 2);
    assert_eq!((e.len, e.birth), (Word::new(2), c), "the extent keeps the commit of its first block");
    assert_eq!(&e.sums[..2], &[Word::ZERO; 2], "a sum per block");
    ok(&mut fs);
}

#[test]
fn an_extent_stops_at_ext_max() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    for fb in 0..=EXT_MAX as i64 {
        put(&mut fs, f.ino.to_i64(), fb, &[]).unwrap();
    }
    let mut node = fs.iget(f.ino).unwrap();
    node.size = word(EXT_MAX + 1) * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    let lens: Vec<i64> = crate::check::records(&mut fs)
        .unwrap()
        .iter()
        .filter(|r| r.key.ino() == f.ino && r.key.kind() == K_EXTENT)
        .map(|r| r.value[EX_LEN as usize].to_i64())
        .collect();
    assert_eq!(lens, [EXT_MAX as i64, 1]);
    let last = fs.bmap(f.ino, word(EXT_MAX - 1)).unwrap();
    assert_eq!(fs.bmap(f.ino, word(EXT_MAX)).unwrap(), last + w(1), "the next block is free, so the new extent takes it");
}

#[test]
fn a_mount_refuses_an_extent_born_after_its_leaf() {
    let mut fs = new(30);
    let birth = fs.this_commit() + w(1); // one commit later than the leaf's
    let e = crate::extent::Extent { start: Word::new(10), len: Word::ONE, birth: birth, sums: [Word::ZERO; EXT_MAX as usize] };
    let mut v = [Word::ZERO; crate::tree::VALUE_MAX];
    let n = e.value(&mut v);
    fs.put(&crate::Key::extent(trynum::Word::new((ROOT_INO + w(1)).to_i64()), trynum::Word::new(1)), &v[..n]).unwrap();
    fs.commit_both().unwrap(); // both superblocks name the leaf
    let mut again = Fs::new(MemStore::from_image(&fs.store.image()).unwrap());
    assert_eq!(again.mount(), Err(E_IO));
}

#[test]
fn a_mount_refuses_an_extent_of_the_wrong_length_or_off_the_disk() {
    // The mount reads an extent's head and its value's length only
    // (ExtentHead), so the length must still be judged there: a value a
    // sum short or long, or blocks outside the disk, fails the mount. A
    // sound one, put the same way, mounts: the control.
    let mount = |start: i64, len: i64, words: usize| {
        let mut fs = new(30);
        let e = crate::extent::Extent { start: Word::new(start), len: Word::new(len), birth: fs.this_commit(), sums: [Word::ZERO; EXT_MAX as usize] };
        let mut v = [Word::ZERO; crate::tree::VALUE_MAX];
        e.value(&mut v);
        fs.put(&crate::Key::extent(trynum::Word::new((ROOT_INO + w(1)).to_i64()), trynum::Word::new(len)), &v[..words]).unwrap();
        fs.commit_both().unwrap(); // both superblocks name the leaf
        Fs::new(MemStore::from_image(&fs.store.image()).unwrap()).mount()
    };
    let n = EX_SUMS as usize + 2;
    assert_eq!(mount(10, 2, n), Ok(()), "the control: a sound extent mounts");
    assert_eq!(mount(10, 2, n - 1), Err(E_IO), "a sum short");
    assert_eq!(mount(10, 2, n + 1), Err(E_IO), "a sum too many");
    assert_eq!(mount(10, 2, EX_SUMS as usize - 1), Err(E_IO), "no room for a head");
    assert_eq!(mount(29, 2, n), Err(E_IO), "its last block off the disk");
}

#[test]
fn giving_back_the_end_of_an_extent_keeps_its_birth_and_the_sums_before_it() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    for fb in 0..5 {
        put(&mut fs, f.ino.to_i64(), fb, &[]).unwrap();
    }
    let mut e = extent_of(&mut fs, f.ino.to_i64(), 5);
    assert_eq!(e.len.to_i64(), 5, "the precondition: one extent of 5");
    e.sums[..5].copy_from_slice(&ws(&[1, 2, 3, 4, 5]));
    let mut v = [Word::ZERO; crate::tree::VALUE_MAX];
    let n = e.value(&mut v);
    fs.put(&crate::Key::extent(f.ino, trynum::Word::new(5)), &v[..n]).unwrap();
    fs.free_data(f.ino, w(3)).unwrap();
    let kept = extent_of(&mut fs, f.ino.to_i64(), 3);
    assert_eq!((kept.start, kept.len, kept.birth), (e.start, Word::new(3), e.birth));
    assert_eq!(&kept.sums[..4], &ws(&[1, 2, 3, 0])[..], "the sums of the blocks given back go");
}

#[test]
fn giving_back_the_end_of_an_older_extent_keeps_the_commit_it_was_born_in() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    for fb in 0..5 {
        put(&mut fs, f.ino.to_i64(), fb, &[]).unwrap();
    }
    let mut node = fs.iget(f.ino).unwrap();
    node.size = w(5) * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    let born = extent_of(&mut fs, f.ino.to_i64(), 5).birth;
    assert!(born.to_i64() < fs.this_commit().to_i64(), "precondition: the extent is older than this call");
    fs.free_data(f.ino, w(3)).unwrap();
    let kept = extent_of(&mut fs, f.ino.to_i64(), 3);
    assert_eq!((kept.len, kept.birth), (Word::new(3), born), "what stays keeps its birth, not this call's commit");
}

#[test]
fn the_checker_reports_an_extent_born_after_its_leaf() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    let birth = fs.this_commit() + w(1);
    let e = crate::extent::Extent { start: Word::new(10), len: Word::ONE, birth: birth, sums: [Word::ZERO; EXT_MAX as usize] };
    let mut v = [Word::ZERO; crate::tree::VALUE_MAX];
    let n = e.value(&mut v);
    fs.put(&crate::Key::extent(f.ino, trynum::Word::new(1)), &v[..n]).unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = PAGE;
    fs.iput(&node).unwrap();
    let bad = check(&mut fs);
    assert_eq!(bad.len(), 1, "{bad:#?}");
    assert!(bad[0].contains("an extent born at commit"), "{bad:#?}");
}

/// A key's length may be any up to KEY_WORDS (node::verify), so also too
/// short to say its kind, which then reads as K_DIRENT, 0.
#[test]
fn the_checker_reports_a_key_too_short_for_a_name() {
    for len in 0..2 {
        let mut fs = new(40);
        let mut k = crate::Key::empty();
        k.len = len;
        fs.put(&k, &[Word::ONE; DIRENT_WORDS]).unwrap();
        assert_eq!(check(&mut fs), ["inode 0: a record of kind 0 that makes no sense"], "{len} words");
    }
}

#[test]
fn a_full_disk_says_so_and_changes_nothing() {
    let mut fs = new(6);
    let f = fs.create(ROOT_INO, &cps("big"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let mut fb = 0;
    loop {
        match put(&mut fs, f.ino.to_i64(), fb, &[]) {
            Ok(_) => {
                let mut node = fs.iget(f.ino).unwrap();
                node.size = w((fb + 1) * layout::PAGE);
                match fs.iput(&node) {
                    Ok(()) => {}
                    Err(e) => {
                        assert_eq!(e, E_NOSPC);
                        fs.abort();
                        break;
                    }
                }
                match fs.commit() {
                    Ok(()) => fb += 1,
                    Err(e) => panic!("{e:?}"),
                }
            }
            Err(e) => {
                assert_eq!(e, E_NOSPC);
                fs.abort();
                break;
            }
        }
    }
    ok(&mut fs);
    assert!(fb >= 1);
    let mut again = remount(&fs);
    ok(&mut again);
}

#[test]
fn rename_moves_and_replaces() {
    let mut fs = new(30);
    let a = fs.create(ROOT_INO, &cps("a"), T_DIR, MODE_DIR).unwrap();
    let b = fs.create(ROOT_INO, &cps("b"), T_DIR, MODE_DIR).unwrap();
    let x = fs.create(a.ino, &cps("x"), T_FILE, MODE_FILE).unwrap();
    let y = fs.create(b.ino, &cps("y"), T_FILE, MODE_FILE).unwrap();
    fs.rename(a.ino, &cps("x"), b.ino, &cps("y")).unwrap(); // replaces y
    ok(&mut fs);
    assert_eq!(fs.resolve(ROOT_INO, &cps("b/y")).unwrap(), x.ino);
    assert!(fs.iget(y.ino).is_err());
    assert_eq!(fs.rename(ROOT_INO, &cps("a"), a.ino, &cps("in")), Err(E_INVAL));
    assert_eq!(fs.rename(ROOT_INO, &cps("a"), ROOT_INO, &cps("b")), Err(E_EXIST));
    let f = fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    assert_eq!(fs.rename(ROOT_INO, &cps("f"), ROOT_INO, &cps("b")), Err(E_ISDIR));
    fs.rename(ROOT_INO, &cps("a"), b.ino, &cps("a2")).unwrap(); // a directory moves
    ok(&mut fs);
    assert_eq!(fs.iget(a.ino).unwrap().parent, b.ino);
    assert_eq!(fs.resolve(a.ino, &cps("../y")).unwrap(), x.ino);
    fs.rename(ROOT_INO, &cps("f"), ROOT_INO, &cps("g")).unwrap();
    assert_eq!(fs.resolve(ROOT_INO, &cps("g")).unwrap(), f.ino);
    fs.commit().unwrap();
    ok(&mut fs);
    let mut name = [trynum::Tryte::ZERO; NAME_LEN];
    let n = fs.name_in_parent(a.ino, &mut name).unwrap();
    assert_eq!(&name[..n], &cps("a2")[..]);
}

#[test]
fn a_mixed_workload_against_a_model() {
    // Files made, grown and removed in a pseudo-random order, with the
    // tree checked against a plain map of what should be there.
    let mut fs = new(400);
    let mut model: BTreeMap<String, i64> = BTreeMap::new();
    let mut committed = model.clone();
    let mut seed: u64 = 12345;
    let mut rand = |n: u64| {
        seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        (seed >> 33) % n
    };
    for step in 0..3000 {
        let name = std::format!("n{}", rand(400));
        match rand(4) {
            0 | 1 => match fs.create(ROOT_INO, &cps(&name), T_FILE, MODE_FILE) {
                Ok(node) => {
                    assert!(!model.contains_key(&name));
                    model.insert(name, node.ino.to_i64());
                }
                Err(e) => assert!(e == E_EXIST && model.contains_key(&name), "{e:?}"),
            },
            2 => match fs.unlink(ROOT_INO, &cps(&name)) {
                Ok(()) => assert!(model.remove(&name).is_some()),
                Err(e) => assert!(e == E_NOENT && !model.contains_key(&name)),
            },
            _ => {
                if let Some(&ino) = model.get(&name) {
                    let fb = rand(3) as i64;
                    put(&mut fs, ino, fb, &[]).unwrap();
                    let mut node = fs.iget(w(ino)).unwrap();
                    node.size = node.size.max(w((fb + 1) * layout::PAGE));
                    fs.iput(&node).unwrap();
                }
            }
        }
        if rand(5) == 0 {
            fs.abort();
            model = committed.clone();
        } else {
            fs.commit().unwrap();
            committed = model.clone();
        }
        if step % 500 == 0 {
            ok(&mut fs);
            let mut again = remount(&fs);
            ok(&mut again);
            assert_eq!(names(&mut again, ROOT_INO.to_i64()), model.keys().cloned().collect::<Vec<_>>());
        }
    }
    fs.commit().unwrap();
    ok(&mut fs);
    let listed = names(&mut fs, ROOT_INO.to_i64());
    assert_eq!(listed, model.keys().cloned().collect::<Vec<_>>());
}

// relatime with the clock behind the file: an access time that is not
// past the file's changes would leave it still due, so every read would
// commit one and record nothing. Such a time is not written.

const T: Time = Time { secs: w(1_800_000_000), nanos: w(5) };

/// A file `a` whose times are all at `T` except ctime, which is `ctime`,
/// committed, so it is due. The filesystem and `a`.
fn due_at(ctime: Time) -> (Fs<MemStore>, i64) {
    let mut fs = new(20);
    let mut node = fs.create(ROOT_INO, &cps("a"), T_FILE, MODE_FILE).unwrap();
    (node.atime, node.mtime, node.ctime) = (T, T, ctime);
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    assert!(fs.atime_due(node.ino).unwrap()); // precondition
    (fs, node.ino.to_i64())
}

/// Read `a` `reads` times at `now`, committing after each: how many
/// superblocks that wrote, and `a`'s access time after.
fn read_at(fs: &mut Fs<MemStore>, a: i64, now: Time, reads: usize) -> (i64, Time) {
    fs.now = now;
    let seq0 = fs.seq;
    for _ in 0..reads {
        fs.accessed(w(a)).unwrap();
        fs.commit().unwrap();
    }
    ((fs.seq - seq0).to_i64(), fs.iget(w(a)).unwrap().atime)
}

#[test]
fn an_access_time_behind_the_files_changes_is_not_written() {
    let (mut fs, a) = due_at(T);
    let behind = Time { secs: T.secs - w(1), nanos: T.nanos };
    assert_eq!(read_at(&mut fs, a, behind, 1), (0, T));
    assert_eq!(read_at(&mut fs, a, behind, 3), (0, T));
    assert!(fs.atime_due(w(a)).unwrap()); // still due: nothing was recorded
    ok(&mut fs);
}

#[test]
fn an_access_time_equal_to_the_change_is_not_written() {
    // ctime later than mtime, so equal means equal to the later of them.
    let changed = Time { secs: T.secs + w(5), nanos: T.nanos };
    let (mut fs, a) = due_at(changed);
    assert_eq!(read_at(&mut fs, a, changed, 3), (0, T));
    ok(&mut fs);
}

#[test]
fn an_access_time_past_the_changes_is_written_once() {
    let (mut fs, a) = due_at(T);
    let past = Time { secs: T.secs + w(1), nanos: T.nanos };
    assert_eq!(read_at(&mut fs, a, past, 1), (1, past));
    assert!(!fs.atime_due(w(a)).unwrap());
    assert_eq!(read_at(&mut fs, a, past, 1), (0, past));
    ok(&mut fs);
    ok(&mut remount(&fs));
}

#[test]
fn an_access_time_is_compared_to_the_nanosecond() {
    // Equal skips; one nanosecond past writes; one before skips.
    let (mut fs, a) = due_at(T);
    assert_eq!(read_at(&mut fs, a, T, 2), (0, T));
    let past = Time { secs: T.secs, nanos: T.nanos + w(1) };
    assert_eq!(read_at(&mut fs, a, past, 1), (1, past));
    assert!(!fs.atime_due(w(a)).unwrap());
    let (mut fs, a) = due_at(T);
    let before = Time { secs: T.secs, nanos: T.nanos - w(1) };
    assert_eq!(read_at(&mut fs, a, before, 2), (0, T));
}

// A read's access time is its own transaction, and best effort
// (Fs::note_read): whatever stops it, the read was served, so the time
// is dropped and the read still reports what it delivered.

#[test]
fn a_read_note_past_the_changes_commits_once() {
    let (mut fs, a) = due_at(T);
    let past = Time { secs: T.secs + w(1), nanos: T.nanos };
    let seq0 = fs.seq;
    fs.note_read(w(a), || past);
    assert_eq!((fs.seq - seq0, fs.iget(w(a)).unwrap().atime), (w(1), past));
    assert!(!fs.changed());
    // Not due now: the clock is not even asked.
    fs.note_read(w(a), || panic!("asked the clock for a file not due"));
    assert_eq!(fs.seq - seq0, w(1));
    ok(&mut remount(&fs));
}

#[test]
fn a_read_note_the_disk_refuses_is_dropped() {
    let (mut fs, a) = due_at(T);
    let before = fs.store.image();
    fs.store.cut_after(0, 0); // the disk refuses every write from here
    fs.note_read(w(a), || Time { secs: T.secs + w(1), nanos: T.nanos });
    assert!(!fs.changed(), "the refused time is still there to commit");
    assert!(!fs.mounted, "the next call mounts again, and meets the disk");
    let disk = fs.store.disk_image();
    assert!(disk == before, "precondition: nothing reached the disk");
    let mut up = Fs::new(MemStore::from_image(&disk).unwrap());
    up.mount().unwrap();
    assert_eq!(up.iget(w(a)).unwrap().atime, T);
    ok(&mut up);
}

#[test]
fn a_read_note_that_meets_a_damaged_node_is_dropped() {
    let (mut fs, a) = due_at(T);
    let dir = fs.iget(ROOT_INO).unwrap();
    fs.iget(w(a)).unwrap(); // cached, so the due check reads no node
    let s = fs.store.load(fs.root).unwrap();
    fs.store.set_word(s, N_SUM as usize, Word::new(1)); // the root no longer matches RT_SUM
    assert_eq!(fs.lookup(&dir, &cps("zz")), Err(E_IO)); // precondition
    let seq0 = fs.seq;
    fs.note_read(w(a), || Time { secs: T.secs + w(1), nanos: T.nanos });
    assert!(!fs.changed());
    assert_eq!(fs.seq, seq0);
}

#[test]
fn a_read_note_leaves_another_change_alone() {
    // It commits on its own, so it must neither carry another change of
    // the call to the disk nor throw one away.
    let (mut fs, a) = due_at(T);
    let mut other = fs.iget(w(a)).unwrap();
    other.mode = w(0o600);
    fs.iput(&other).unwrap();
    let seq0 = fs.seq;
    fs.note_read(w(a), || Time { secs: T.secs + w(1), nanos: T.nanos });
    assert_eq!(fs.seq, seq0);
    assert!(fs.changed());
    assert_eq!(fs.iget(w(a)).unwrap().mode, w(0o600));
}

/// A 243-block disk with the rotor, where `alloc` looks first, past
/// block 40: an Fs a bigger disk has used.
fn rotor_past_40() -> Fs<MemStore> {
    let mut fs = new(243);
    let mut last = 0;
    for _ in 0..60 {
        last = (fs.alloc(w(0)).unwrap()).to_i64();
    }
    assert!(last >= 40, "precondition: the rotor is past 40, at {}", last + 1);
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
    let small = new(40).store.image();
    let mut runs = 0;
    for how in ["format", "mount"] {
        let mut fs = rotor_past_40();
        if how == "format" {
            fs.format(w(40)).unwrap();
        } else {
            fs.store = MemStore::from_image(&small).unwrap();
            fs.mount().unwrap();
        }
        assert_eq!(fs.blocks, w(40), "{how}");
        let taken: Vec<i64> = (0..fs.blocks.to_i64()).filter(|&b| !fs.in_use(w(b))).collect();
        for &b in &taken {
            fs.used.set(trynum::Word::new(b));
        }
        assert_eq!(fs.free_blocks(), w(0), "{how}: precondition");
        assert_eq!(fs.with_reserve(|fs| fs.alloc(w(0))), Err(E_NOSPC), "{how}");
        for &b in &taken {
            fs.used.clear(trynum::Word::new(b));
        }
        counts_ok(&fs);
        runs += 1;
    }
    assert_eq!(runs, 2);
}

#[test]
fn an_inline_key_sorts_after_its_inodes_extents() {
    use crate::key::cmp;
    let inline = crate::Key::inline(trynum::Word::new(5));
    assert_eq!(inline.words(), &[Word::new(5), K_INLINE]);
    let last_extent = crate::Key::extent(trynum::Word::new(5), FS_MAX_BLOCKS);
    assert!(cmp(inline.words(), last_extent.words()).is_gt());
    assert!(cmp(inline.words(), crate::Key::inode(trynum::Word::new(6)).words()).is_lt());
}

/// Inode `ino`'s inline value as its leaf holds it, every word
/// (check::records reads each value whole, past an Item's VALUE_MAX).
pub(crate) fn inline_of(fs: &mut Fs<MemStore>, ino: i64) -> Option<Vec<i64>> {
    let k = crate::Key::inline(trynum::Word::new(ino));
    crate::check::records(fs).unwrap().into_iter().find(|r| r.key == k).map(|r| r.value.iter().map(|w| w.to_i64()).collect())
}

/// Give inode `ino` the inline value `words`, written through the leaf
/// size_value names, as its callers write.
fn set_inline(fs: &mut Fs<MemStore>, ino: i64, words: &[i64]) {
    let (b, at) = fs.size_value(&crate::Key::inline(trynum::Word::new(ino)), words.len()).unwrap();
    let s = fs.node(b).unwrap();
    for (i, &w) in words.iter().enumerate() {
        fs.store.set_word(s, at + i, Word::new(w));
    }
}

fn set_size(fs: &mut Fs<MemStore>, ino: i64, size: i64) {
    let mut node = fs.iget(w(ino)).unwrap();
    node.size = w(size);
    fs.iput(&node).unwrap();
}

#[test]
fn size_value_inserts_zeros_then_grows_keeping_and_shrinks_cutting() {
    let mut fs = new(20);
    let f = fs.create(ROOT_INO, &cps("small"), T_FILE, MODE_FILE).unwrap().ino;
    // A later inode, whose record sits after f's value and so moves as
    // the value grows and shrinks.
    let g = fs.create(ROOT_INO, &cps("later"), T_FILE, MODE_FILE).unwrap().ino;
    let k = crate::Key::inline(f);
    let (b, at) = fs.size_value(&k, 10).unwrap();
    let s = fs.node(b).unwrap();
    assert!((0..10).all(|i| fs.store.word(s, at + i).to_i64() == 0), "a new value is zeros");
    for i in 0..10 {
        fs.store.set_word(s, at + i, Word::new(i as i64 + 1));
    }
    let ten: Vec<i64> = (1..=10).collect();
    assert_eq!(inline_of(&mut fs, f.to_i64()).unwrap(), ten, "the words size_value named are the value's");

    fs.size_value(&k, 700).unwrap();
    let grown = inline_of(&mut fs, f.to_i64()).unwrap();
    assert_eq!((&grown[..10], grown.len()), (&ten[..], 700), "growing keeps the old words");
    assert!(grown[10..].iter().all(|&w| w == 0), "and the new ones are zeros");

    let (b, _) = fs.size_value(&k, 4).unwrap();
    assert_eq!(inline_of(&mut fs, f.to_i64()).unwrap(), [1, 2, 3, 4], "shrinking cuts the tail");
    let s = fs.node(b).unwrap();
    let end = crate::node::end(&fs.store, s);
    assert!((end..BLOCK_WORDS as usize).all(|i| fs.store.word(s, i).to_i64() == 0), "a node's unused words stay zero");

    set_size(&mut fs, f.to_i64(), 12);
    assert_eq!(fs.iget(g).unwrap().typ, T_FILE);
    fs.commit().unwrap();
    ok(&mut fs);
    let mut again = remount(&fs);
    ok(&mut again);
    assert_eq!(inline_of(&mut again, f.to_i64()).unwrap(), [1, 2, 3, 4]);
    assert_eq!(again.iget(g).unwrap().typ, T_FILE, "the record after the value moved with it");
}

/// Grow a 10-word inline value to INLINE_MAX's in a leaf with less room
/// than the growth, its file made `first` (its records in the left half)
/// or near the end (in the right): the block size_value named and the
/// two halves.
fn grow_in_a_full_leaf(first: bool) {
    let mut fs = new(40);
    let ten: Vec<i64> = (1..=10).collect();
    let make = |fs: &mut Fs<MemStore>| {
        let f = fs.create(ROOT_INO, &cps("inline"), T_FILE, MODE_FILE).unwrap().ino;
        set_inline(fs, f.to_i64(), &ten);
        set_size(fs, f.to_i64(), 30);
        f
    };
    let words = index((INLINE_MAX + w(2)) / w(3));
    let growth = words - ten.len();
    let free = |fs: &mut Fs<MemStore>| {
        let s = fs.node(fs.root).unwrap();
        assert_eq!(crate::node::level(&fs.store, s).to_i64(), 0, "precondition: the root is still a leaf");
        crate::node::ROOM - crate::node::used(&fs.store, s)
    };
    let mut f = if first { Some(make(&mut fs)) } else { None };
    let mut n = 0;
    loop {
        let left = free(&mut fs);
        match f {
            None if left < 1000 => f = Some(make(&mut fs)),
            Some(_) if left < growth => break,
            _ => {
                fs.create(ROOT_INO, &cps(&std::format!("fill-{n:04}")), T_FILE, MODE_FILE).unwrap();
                n += 1;
            }
        }
    }
    let f = f.unwrap();
    ok(&mut fs);
    let (b, _) = fs.size_value(&crate::Key::inline(f), words).unwrap();
    let s = fs.node(fs.root).unwrap();
    assert_eq!((crate::node::level(&fs.store, s).to_i64(), crate::node::count(&fs.store, s)), (1, 2), "the leaf split in two");
    let second = crate::node::ITEMS + crate::node::size(&fs.store, s, crate::node::ITEMS);
    let half = if first { crate::node::ITEMS } else { second };
    assert_eq!(b.to_i64(), crate::node::value(&fs.store, s, half, CH_BLOCK as usize).to_i64(), "the value is in the half it was in");
    set_size(&mut fs, f.to_i64(), INLINE_MAX.to_i64());
    // The halves' sums are filled in at the commit, and records checks
    // them.
    fs.commit().unwrap();
    let value = inline_of(&mut fs, f.to_i64()).unwrap();
    assert_eq!((&value[..10], value.len()), (&ten[..], words), "the old words kept");
    assert!(value[10..].iter().all(|&w| w == 0));
    ok(&mut fs);
    let mut again = remount(&fs);
    ok(&mut again);
    assert_eq!(inline_of(&mut again, f.to_i64()).unwrap(), value);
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
    let f = fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let image = fs.store.image();
    let k = crate::Key::inline(f);
    let most = crate::node::ROOM / 8 - IT_KEY as usize - k.len;
    assert_eq!(fs.size_value(&k, most + 1).err(), Some(E_INVAL));
    assert_eq!(fs.store.image(), image, "and changes nothing");
    assert!(fs.size_value(&k, most).is_ok(), "the control: one word less is taken");
}

#[test]
fn check_reports_an_inline_file_that_also_has_an_extent() {
    let mut fs = new(40);
    let both = fs.create(ROOT_INO, &cps("both"), T_FILE, MODE_FILE).unwrap().ino;
    put(&mut fs, both.to_i64(), 0, &[]).unwrap();
    set_inline(&mut fs, both.to_i64(), &[1, 2]);
    set_size(&mut fs, both.to_i64(), 6);
    let wrong = fs.create(ROOT_INO, &cps("wrong"), T_FILE, MODE_FILE).unwrap().ino;
    set_inline(&mut fs, wrong.to_i64(), &[1, 2]);
    set_size(&mut fs, wrong.to_i64(), 9); // three words' worth
    let dir = fs.create(ROOT_INO, &cps("dir"), T_DIR, MODE_DIR).unwrap().ino;
    set_inline(&mut fs, dir.to_i64(), &[1]);
    let bad = check(&mut fs);
    assert_eq!(bad.len(), 3, "{bad:#?}");
    let says = |what: &str| bad.iter().filter(|m| m.contains(what)).count();
    assert_eq!(says(&std::format!("file {}: both inline data and extents", both.to_i64())), 1, "{bad:#?}");
    assert_eq!(says(&std::format!("file {}: 2 words inline for size 9, should be 3", wrong.to_i64())), 1, "{bad:#?}");
    assert_eq!(says(&std::format!("directory {}: has inline data", dir.to_i64())), 1, "{bad:#?}");
}

/// An inline file whose size is past its value's trytes is refused, not
/// read: the file server copies up to the size from the value's first
/// word, so it would hand out the next item's words as the file's. Only
/// a bug makes one (check reports it), so no read of it is right.
#[test]
fn reading_an_inline_file_sized_past_its_value_is_e_io() {
    use crate::inline::Span;
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap().ino;
    // A later inode, whose record follows f's value in the leaf.
    fs.create(ROOT_INO, &cps("later"), T_FILE, MODE_FILE).unwrap();
    set_inline(&mut fs, f.to_i64(), &[1, 2]);
    set_size(&mut fs, f.to_i64(), 6);
    assert!(matches!(fs.read_at(f, w(0)), Ok(Span::At(..))), "the control: two words hold six trytes");
    set_size(&mut fs, f.to_i64(), 7);
    assert!(matches!(fs.read_at(f, w(0)), Err(E_IO)), "seven trytes from two words");
    assert!(matches!(fs.read_at(f, w(6)), Err(E_IO)), "at the first tryte past the value too");
}

/// put takes no inline key: an inline value is longer than an Item, and
/// seek cuts what it copies to VALUE_MAX words, so a value put back from
/// an Item would lose its tail. Inline values are sized in their leaf
/// (size_value) and written there. A debug build's check, so only there.
#[cfg(debug_assertions)]
#[test]
#[should_panic(expected = "an inline value is never put")]
fn put_refuses_an_inline_key() {
    let mut fs = new(20);
    let f = fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap().ino;
    let _ = fs.put(&crate::Key::inline(f), &ws(&[1, 2]));
}

#[test]
fn check_reports_inline_data_past_inline_max_or_of_no_inode() {
    let mut fs = new(40);
    let big = fs.create(ROOT_INO, &cps("big"), T_FILE, MODE_FILE).unwrap().ino;
    let size = INLINE_MAX + w(3);
    set_inline(&mut fs, big.to_i64(), &std::vec![0; index((size + w(2)) / w(3))]);
    set_size(&mut fs, big.to_i64(), size.to_i64());
    let none = fs.next_ino + w(5);
    set_inline(&mut fs, none.to_i64(), &[1]);
    let bad = check(&mut fs);
    assert_eq!(bad.len(), 2, "{bad:#?}");
    let says = |what: &str| bad.iter().filter(|m| m.contains(what)).count();
    assert_eq!(says(&std::format!("file {}: inline, but its size {} is past {}", big.to_i64(), size.to_i64(), INLINE_MAX.to_i64())), 1, "{bad:#?}");
    assert_eq!(says(&std::format!("inline data of inode {}, which is not there", none.to_i64())), 1, "{bad:#?}");
}

#[test]
fn a_version_5_disk_does_not_mount() {
    let mut fs = new(10);
    let mut sound = Fs::new(MemStore::from_image(&fs.store.image()).unwrap());
    assert_eq!(sound.mount(), Ok(()), "the control: the disk as made mounts");
    // Both superblocks say version 5, each with its sum made right, so
    // that the version alone refuses them.
    for b in 0..FS_SUPERS.to_i64() {
        let s = fs.store.load(Word::new(b)).unwrap();
        fs.store.set_word(s, crate::fs::word_of(FS_HEAD_VERSION), Word::new(5));
        let sum = fs.store.sum_words(s, SB_WORDS as usize, SB_SUM as usize).to_i64();
        fs.store.set_word(s, SB_SUM as usize, Word::new(sum));
    }
    let mut old = Fs::new(MemStore::from_image(&fs.store.image()).unwrap());
    assert_eq!(old.mount(), Err(E_NOFS));
    assert!(old.supers.iter().all(|s| matches!(s, crate::Super::Missing)), "another version, not damage");
}

/// Fill a leaf around file f, `before` files ahead of it, until it has
/// less room than f's inline value needs (grown from 10 words, or new),
/// then size it to INLINE_MAX's words: whether the leaf split with the
/// value first in the right half, and whether last in the left. None if
/// the fill itself split the leaf.
fn split_around(before: usize, grow: bool) -> Option<(bool, bool)> {
    use crate::node;
    let words = index((INLINE_MAX + w(2)) / w(3));
    let ten: Vec<i64> = (1..=10).collect();
    let mut fs = new(40);
    let room = |fs: &mut Fs<MemStore>| {
        let s = fs.node(fs.root).unwrap();
        (node::level(&fs.store, s).to_i64() == 0).then(|| node::ROOM - node::used(&fs.store, s))
    };
    for n in 0..before {
        fs.create(ROOT_INO, &cps(&std::format!("a-{n:04}")), T_FILE, MODE_FILE).unwrap();
    }
    let f = fs.create(ROOT_INO, &cps("inline"), T_FILE, MODE_FILE).unwrap().ino;
    let need = if grow {
        set_inline(&mut fs, f.to_i64(), &ten);
        set_size(&mut fs, f.to_i64(), 30);
        words - ten.len()
    } else {
        IT_KEY as usize + 2 + words
    };
    let mut n = 0;
    while room(&mut fs)? >= need {
        fs.create(ROOT_INO, &cps(&std::format!("z-{n:04}")), T_FILE, MODE_FILE).unwrap();
        n += 1;
    }
    room(&mut fs)?;
    let k = crate::Key::inline(f);
    let (b, at) = fs.size_value(&k, words).unwrap();
    let s = fs.node(fs.root).unwrap();
    assert_eq!((node::level(&fs.store, s).to_i64(), node::count(&fs.store, s)), (1, 2), "before={before}: the leaf split");
    let second = node::ITEMS + node::size(&fs.store, s, node::ITEMS);
    let lb = node::value(&fs.store, s, node::ITEMS, CH_BLOCK as usize).to_i64();
    let rb = node::value(&fs.store, s, second, CH_BLOCK as usize).to_i64();
    let r = fs.node(w(rb)).unwrap();
    let first_right = node::key(&fs.store, r, node::ITEMS) == k;
    let l = fs.node(w(lb)).unwrap();
    let (mut p, mut last) = (node::ITEMS, node::ITEMS);
    while p < node::end(&fs.store, l) {
        last = p;
        p += node::size(&fs.store, l, p);
    }
    let last_left = node::key(&fs.store, l, last) == k;
    // The caller's write through the words named, at the value's end.
    let s = fs.node(b).unwrap();
    fs.store.set_word(s, at + words - 1, Word::new(7));
    set_size(&mut fs, f.to_i64(), INLINE_MAX.to_i64());
    fs.commit().unwrap();
    let mut want = std::vec![0; words];
    if grow {
        want[..10].copy_from_slice(&ten);
    }
    want[words - 1] = 7;
    assert_eq!(inline_of(&mut fs, f.to_i64()).unwrap(), want, "before={before}");
    ok(&mut fs);
    let mut again = remount(&fs);
    ok(&mut again);
    assert_eq!(inline_of(&mut again, f.to_i64()).unwrap(), want, "before={before}");
    Some((first_right, last_left))
}

#[test]
fn size_value_at_the_cut_puts_a_growing_item_right_and_a_new_one_left() {
    // A growing item at the cut is the right half's first; a new one
    // there goes at the left half's end, before the right half's first
    // key. Sweep f's place until each case comes up.
    for grow in [true, false] {
        let (mut runs, mut at_cut) = (0, 0);
        for before in 0..330 {
            let Some((first_right, last_left)) = split_around(before, grow) else { continue };
            runs += 1;
            at_cut += usize::from(if grow { first_right } else { last_left });
        }
        assert!(runs > 100, "grow={grow}: precondition, {runs} splits");
        assert!(at_cut > 0, "grow={grow}: precondition, the item at the cut");
    }
}

#[test]
fn with_inode_lends_the_record_the_tree_holds() {
    // The oracle is the tree's own record, decoded, not iget (which is
    // with_inode now): warm, cold, and for each of a dir and a file.
    let mut fs = new(20);
    let d = fs.create(ROOT_INO, &cps("d"), T_DIR, MODE_DIR).unwrap();
    let f = fs.create(d.ino, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let stored = |fs: &mut Fs<MemStore>, ino: i64| {
        let mut it = Item::new();
        assert!(fs.get(&crate::key::Key::inode(trynum::Word::new(ino)), &mut it).unwrap());
        Inode::from_words(w(ino), it.value())
    };
    for ino in [ROOT_INO, d.ino, f.ino] {
        let want = stored(&mut fs, ino.to_i64());
        assert_eq!(fs.with_inode(ino, |n| *n), Ok(want), "warm {}", ino.to_i64());
        let mut cold = remount(&fs);
        assert_eq!(cold.with_inode(ino, |n| *n), Ok(want), "cold {}", ino.to_i64());
    }
    assert_eq!(fs.with_inode(f.ino, |n| *n), Ok(f), "the file as created");
    // What the closure returns comes back as it is.
    assert_eq!(fs.with_inode(f.ino, |n| (n.is_dir(), n.size)), Ok((false, w(0))));
    // A missing inode is E_IO, as iget says, and the closure never runs.
    let missing = fs.next_ino + w(5);
    assert_eq!(fs.iget(missing).map(|n| n.ino), Err(E_IO));
    let mut ran = false;
    assert_eq!(fs.with_inode(missing, |_| ran = true), Err(E_IO));
    assert!(!ran);
}

#[test]
fn with_inode_after_an_iput_sees_the_new_fields() {
    let mut fs = new(20);
    let f = fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let lent = |fs: &mut Fs<MemStore>| fs.with_inode(f.ino, |n| (n.size, n.mode)).unwrap();
    assert_eq!(lent(&mut fs), (w(0), MODE_FILE));
    let mut node = fs.iget(f.ino).unwrap();
    node.size = w(12_345);
    node.mode = w(0o600);
    fs.iput(&node).unwrap();
    assert_eq!(lent(&mut fs), (w(12_345), w(0o600)), "before the commit");
    fs.commit().unwrap();
    assert_eq!(lent(&mut fs), (w(12_345), w(0o600)), "after it");
    assert_eq!(lent(&mut remount(&fs)), (w(12_345), w(0o600)), "after a mount");
}

#[test]
fn with_inode_never_lends_what_an_abort_took_back() {
    let mut fs = new(20);
    let f = fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = w(99);
    fs.iput(&node).unwrap();
    assert_eq!(fs.with_inode(f.ino, |n| n.size), Ok(w(99)));
    fs.abort();
    assert_eq!(fs.with_inode(f.ino, |n| n.size), Ok(w(0)));
}

#[test]
fn with_inode_lends_the_cached_inode_itself_not_a_copy() {
    // A copy is what the read path pays for: the lent reference is the
    // cache's slot, on a hit and after a miss read the record in.
    let mut fs = new(20);
    let files: Vec<Word> = (0..CACHED + 2)
        .map(|i| fs.create(ROOT_INO, &cps(&std::format!("f{i}")), T_FILE, MODE_FILE).unwrap().ino)
        .collect();
    fs.commit().unwrap();
    let mut fs = remount(&fs); // nothing cached
    let slot = |fs: &Fs<MemStore>, ino: i64| {
        let k = fs.icache.iter().position(|c| c.is_some_and(|c| c.ino == w(ino)));
        k.map(|k| fs.icache[k].as_ref().unwrap() as *const Inode)
    };
    for &ino in files.iter().chain(&files[..1]) {
        let lent = fs.with_inode(ino, |n| n as *const Inode).unwrap();
        assert_eq!(Some(lent), slot(&fs, ino.to_i64()), "inode {}", ino.to_i64());
        let again = fs.with_inode(ino, |n| n as *const Inode).unwrap();
        assert_eq!(again, lent, "a hit lends the same slot");
    }
}

/// Every key in the tree, in order, from a walk that searches nothing.
fn all_keys(fs: &mut Fs<MemStore>) -> Vec<Vec<Word>> {
    let mut keys: Vec<Vec<Word>> = crate::check::records(fs).unwrap().iter().map(|r| r.key.words().to_vec()).collect();
    keys.sort_by(|a, b| crate::key::cmp(a, b));
    keys
}

/// What a search for `k` must find among `keys` (every key, in order):
/// the first that is `k` or more, more than `k` when `strict`.
fn first_from(keys: &[Vec<Word>], k: &[Word], strict: bool) -> Option<Vec<Word>> {
    keys.iter()
        .find(|w| match crate::key::cmp(w, k) {
            core::cmp::Ordering::Less => false,
            core::cmp::Ordering::Equal => !strict,
            core::cmp::Ordering::Greater => true,
        })
        .cloned()
}

/// Keys before, at and after each of `keys`: itself, its last word one
/// less and one more, it with a word more, its first word alone, and
/// keys before and after them all.
fn around(keys: &[Vec<Word>]) -> Vec<Vec<Word>> {
    let mut out = std::vec![std::vec![], std::vec![-Word::ONE], std::vec![Word::MAX]];
    for k in keys {
        let last = k.len() - 1;
        for d in [-Word::ONE, Word::ZERO, Word::ONE] {
            let mut w = k.clone();
            w[last] = w[last].wrapping_add(d);
            out.push(w);
        }
        let mut longer = k.clone();
        longer.push(Word::ZERO);
        out.push(longer);
        out.push(std::vec![k[0]]);
    }
    out
}

/// Seek each of `probes` in the order given, at both strictnesses, and
/// compare with what `keys` says.
fn seeks_agree(fs: &mut Fs<MemStore>, keys: &[Vec<Word>], probes: &[Vec<Word>], what: &str) {
    let mut it = Item::new();
    for p in probes {
        let mut k = crate::key::Key::empty();
        k.w[..p.len()].copy_from_slice(p);
        k.len = p.len();
        for strict in [false, true] {
            let got = fs.seek(&k, strict, &mut it).unwrap().then(|| it.key.words().to_vec());
            assert_eq!(got, first_from(keys, p, strict), "{what}: {p:?}, strict {strict}");
        }
    }
}

/// Probe orders that start searches before, at and after where the last
/// one ended: rising, falling, each key then the one before it, it again
/// and the one after, and a shuffle.
fn orders(probes: &[Vec<Word>]) -> Vec<Vec<Word>> {
    let mut out: Vec<Vec<Word>> = probes.to_vec();
    out.extend(probes.iter().rev().cloned());
    for i in 1..probes.len() - 1 {
        out.extend([probes[i].clone(), probes[i - 1].clone(), probes[i].clone(), probes[i + 1].clone()]);
    }
    let mut x: u64 = 0x9e37_79b9_7f4a_7c15;
    let mut shuffled = probes.to_vec();
    for i in (1..shuffled.len()).rev() {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        shuffled.swap(i, (x % (i as u64 + 1)) as usize);
    }
    out.extend(shuffled);
    out
}

/// Files `file{from}` on in the root, every seventh with blocks 0 and 3
/// and a hole between: inode, entry and extent keys side by side.
fn files_with_extents(fs: &mut Fs<MemStore>, from: usize, n: usize) {
    for i in from..from + n {
        let ino = fs.create(ROOT_INO, &cps(&std::format!("file{i:03}")), T_FILE, MODE_FILE).unwrap().ino;
        if i % 7 == 0 {
            put(fs, ino.to_i64(), 0, &[1; PAGE_LEN]).unwrap();
            put(fs, ino.to_i64(), 3, &[2; PAGE_LEN]).unwrap();
            let mut node = fs.iget(ino).unwrap();
            node.size = w(4) * PAGE;
            fs.iput(&node).unwrap();
        }
    }
}

#[test]
fn a_seek_from_the_leaf_cursor_finds_what_a_walk_from_the_start_does() {
    let mut fs = new(600);
    files_with_extents(&mut fs, 0, 450);
    fs.commit().unwrap();
    let root = fs.node(fs.root).unwrap();
    assert!(crate::node::level(&fs.store, root).to_i64() > 0, "precondition: more than one leaf");
    let mut keys = all_keys(&mut fs);
    let probes = around(&keys);
    let order = orders(&probes);
    seeks_agree(&mut fs, &keys, &order, "committed");

    // A change in between: fresh leaves, then committed ones.
    files_with_extents(&mut fs, 450, 20);
    let changed = all_keys(&mut fs);
    seeks_agree(&mut fs, &changed, &order, "changed");
    fs.commit().unwrap();
    seeks_agree(&mut fs, &changed, &order, "changed and committed");
    keys = changed;

    // And one aborted, its searches between.
    files_with_extents(&mut fs, 470, 10);
    let aborted = all_keys(&mut fs);
    seeks_agree(&mut fs, &aborted, &order[..order.len() / 4], "to be aborted");
    fs.abort();
    seeks_agree(&mut fs, &keys, &order, "aborted");
    ok(&mut fs);
}

#[test]
fn a_leaf_search_from_any_item_finds_what_one_from_the_first_does() {
    // node::find_from may be told to start at any item: when the item
    // there is past the key, the walk goes back to the first. A start at
    // the end or past it is from the first, as fs_find takes it.
    let mut fs = new(60);
    files_with_extents(&mut fs, 0, 30);
    let root = fs.root;
    let s = fs.node(root).unwrap();
    assert_eq!(crate::node::level(&fs.store, s).to_i64(), 0, "precondition: the root is a leaf");
    let keys = all_keys(&mut fs);
    let st = &fs.store;
    let mut starts = std::vec![];
    let mut pos = crate::node::ITEMS;
    while pos < crate::node::end(st, s) {
        starts.push(pos);
        pos += crate::node::size(st, s, pos);
    }
    starts.extend([pos, pos + 4]); // the end and past it
    for p in around(&keys) {
        for strict in [false, true] {
            let want = crate::node::find(st, s, &p, strict);
            for &from in &starts {
                assert_eq!(crate::node::find_from(st, s, from, &p, strict), want, "{p:?} from {from}, strict {strict}");
            }
        }
    }
}

/// A store that counts the words read, to see what a search costs.
struct Words {
    disk: MemStore,
    n: std::cell::Cell<usize>,
}

impl Store for Words {
    fn load(&mut self, b: Word) -> crate::Result<crate::Slot> {
        self.disk.load(b)
    }
    fn zero(&mut self, b: Word) -> crate::Result<crate::Slot> {
        self.disk.zero(b)
    }
    fn word(&self, s: crate::Slot, i: usize) -> Word {
        self.n.set(self.n.get() + 1);
        self.disk.word(s, i)
    }
    fn set_word(&mut self, s: crate::Slot, i: usize, w: Word) {
        self.disk.set_word(s, i, w)
    }
    fn copy_to(&mut self, s: crate::Slot, to: Word) -> crate::Result<crate::Slot> {
        self.disk.copy_to(s, to)
    }
    fn forget(&mut self, b: Word) {
        self.disk.forget(b)
    }
    fn checked(&self, s: crate::Slot) -> bool {
        self.disk.checked(s)
    }
    fn set_checked(&mut self, s: crate::Slot) {
        self.disk.set_checked(s)
    }
    fn set_node(&mut self, s: crate::Slot) {
        self.disk.set_node(s)
    }
    fn set_seq(&mut self, seq: Word) {
        self.disk.set_seq(seq)
    }
    fn flush(&mut self) -> crate::Result<()> {
        self.disk.flush()
    }
    fn discard(&mut self) {
        self.disk.discard()
    }
}

#[test]
fn a_seek_after_one_in_the_same_leaf_starts_where_that_one_ended() {
    let mut fs = new(60);
    files_with_extents(&mut fs, 0, 30);
    fs.commit().unwrap();
    let s = fs.node(fs.root).unwrap();
    assert_eq!(crate::node::level(&fs.store, s).to_i64(), 0, "precondition: the root is a leaf");
    let keys = all_keys(&mut fs);
    let key = |w: &[Word]| {
        let mut k = crate::key::Key::empty();
        k.w[..w.len()].copy_from_slice(w);
        k.len = w.len();
        k
    };
    let (before, last) = (key(&keys[keys.len() - 2]), key(&keys[keys.len() - 1]));
    let image = fs.store.image();
    // The words the seek of the last key reads, after a seek of the key
    // before it or with none.
    let cost = |after: Option<&crate::key::Key>| {
        let mut fs = Fs::new(Words { disk: MemStore::from_image(&image).unwrap(), n: std::cell::Cell::new(0) });
        fs.mount().unwrap();
        let mut it = Item::new();
        if let Some(k) = after {
            assert!(fs.seek(k, false, &mut it).unwrap());
        }
        let n = fs.store.n.get();
        assert!(fs.seek(&last, false, &mut it).unwrap());
        fs.store.n.get() - n
    };
    let (warm, cold) = (cost(Some(&before)), cost(None));
    assert!(warm * 4 < cold, "{warm} words read from the cursor, {cold} from the first item");
}

/// The blocks of the tree's leaves, by a walk of its nodes that searches
/// none of them, so that it leaves the leaf cursor as it was.
fn leaf_blocks(fs: &mut Fs<MemStore>) -> Vec<Word> {
    let mut out = Vec::new();
    let mut todo = std::vec![fs.root];
    while let Some(b) = todo.pop() {
        let s = fs.node(b).unwrap();
        if crate::node::level(&fs.store, s).to_i64() == 0 {
            out.push(b);
            continue;
        }
        let mut pos = crate::node::ITEMS;
        while pos < crate::node::end(&fs.store, s) {
            todo.push(crate::node::value(&fs.store, s, pos, CH_BLOCK));
            pos += crate::node::size(&fs.store, s, pos);
        }
    }
    out
}

/// Where each item of the node in block `b` starts.
fn item_starts(fs: &mut Fs<MemStore>, b: Word) -> Vec<usize> {
    let s = fs.node(b).unwrap();
    let mut out = Vec::new();
    let mut pos = crate::node::ITEMS;
    while pos < crate::node::end(&fs.store, s) {
        out.push(pos);
        pos += crate::node::size(&fs.store, s, pos);
    }
    out
}

#[test]
fn a_leaf_cursor_is_not_used_once_its_block_holds_another_leaf() {
    // The cursor names a leaf by its block. A committed leaf that changes
    // is copied, its block freed at the commit and free at the next, and
    // then it may hold another leaf, its items elsewhere: the generation,
    // which every change moves on, is what tells the remembered position
    // from one in the leaf there now.
    let mut fs = new(600);
    let k = |i: i64| crate::key::Key::inode(trynum::Word::new(1_000_000 + i));
    for i in 0..300 {
        fs.put(&k(2 * i), &[Word::new(i); 40]).unwrap();
    }
    fs.commit().unwrap();
    let mut it = Item::new();
    // A key a few items into its leaf, sought: the cursor is there.
    let mut i = 150;
    let (l, at) = loop {
        assert!(fs.seek(&k(2 * i), false, &mut it).unwrap());
        let (l, at, _) = fs.cursor.expect("precondition: a committed leaf is remembered");
        if at > crate::node::ITEMS + 200 {
            break (l, at);
        }
        i += 1;
    };
    // Changes and commits with no search between them: each round puts
    // keys of another size among the old ones, in every leaf.
    let mut reused = false;
    for round in 0..40 {
        for i in (round % 7..300).step_by(7) {
            fs.put(&k(2 * i + 1), &std::vec![Word::new(round); 41 + (i % 3) as usize]).unwrap();
        }
        fs.commit().unwrap();
        if leaf_blocks(&mut fs).contains(&l) && !item_starts(&mut fs, l).contains(&at) {
            reused = true;
            break;
        }
    }
    assert!(reused, "precondition: the block holds another leaf, with no item where the cursor was");
    // Each key of the leaf there now, sought first thing: found.
    let s = fs.node(l).unwrap();
    let keys: Vec<crate::key::Key> =
        item_starts(&mut fs, l).iter().map(|&p| crate::node::key(&fs.store, s, p)).collect();
    for want in &keys {
        assert!(fs.seek(want, false, &mut it).unwrap(), "{:?}", want.words());
        assert_eq!(it.key.words(), want.words(), "a seek of a key of the leaf now in block {}", l.to_i64());
    }
}

#[test]
fn the_root_a_delete_gave_way_to_is_not_remembered() {
    // A root with one child gives way to it (Fs::delete): a committed
    // leaf, not fresh, that is checked by its own sum alone until the
    // commit, as a fresh one is, so no position in it is remembered.
    let mut fs = new(200);
    let k = |i: i64| crate::key::Key::inode(trynum::Word::new(1_000_000 + i));
    for i in 0..200 {
        fs.put(&k(i), &[Word::new(i); 40]).unwrap();
    }
    fs.commit().unwrap();
    let leaves = leaf_blocks(&mut fs);
    assert_eq!(leaves.len(), 2, "precondition: two leaves under the root");
    let first = fs.node(fs.root).unwrap();
    let left = crate::node::value(&fs.store, first, crate::node::ITEMS, CH_BLOCK as usize).to_i64();
    let right = *leaves.iter().find(|&&b| b != w(left)).unwrap();
    let s = fs.node(w(left)).unwrap();
    let doomed: Vec<crate::key::Key> =
        item_starts(&mut fs, w(left)).iter().map(|&p| crate::node::key(&fs.store, s, p)).collect();
    for key in &doomed {
        assert!(fs.delete(key).unwrap());
    }
    assert_eq!(fs.root, right, "precondition: the right leaf is the root");
    assert!(fs.root != fs.live.root && !fs.fresh.has(fs.root), "precondition: neither the live root nor fresh");
    let mut it = Item::new();
    let at = *item_starts(&mut fs, right).last().unwrap();
    let s = fs.node(right).unwrap();
    let last = crate::node::key(&fs.store, s, at);
    assert!(fs.seek(&last, false, &mut it).unwrap());
    assert_eq!(it.key.words(), last.words());
    assert_eq!(fs.cursor, None, "a search of the root a delete gave way to is not remembered");
    fs.commit().unwrap();
    assert!(fs.seek(&last, false, &mut it).unwrap());
    assert!(fs.cursor.is_some(), "once committed it is the live root, and remembered");
}

/// The damage each case below does to a sound leaf in slot `s`, before it
/// is sealed again (all but the sum's own case), so that verify judges the
/// damage and not a stale sum. Words past 2^32 are the #204 bug class: a
/// 32-bit `as usize` would take them for small ones.
type Damage = fn(&mut MemStore, usize);

/// Seal a damaged leaf as node::seal sealed it before #220: the sum over
/// its words up to N_USED as it reads, the block's end at most. A leaf of
/// a negative or huge N_USED is no index; node::seal, which only ever
/// sees the nodes tryfs wrote, aborts on one in a debug build.
fn reseal(st: &mut MemStore, s: usize) {
    st.set_word(s, N_SEQ as usize, Word::ONE);
    let used = st.word(s, N_USED as usize).to_i64();
    let end = (node::ITEMS as i64 + used).min(BLOCK_WORDS as i64) as usize;
    let sum = st.sum_words(s, end, N_SUM as usize);
    st.set_word(s, N_SUM as usize, sum);
}

fn damages() -> Vec<(&'static str, Damage, crate::Result<()>, bool)> {
    fn add(st: &mut MemStore, s: usize, i: usize, d: i64) {
        let w = st.word(s, i).to_i64();
        st.set_word(s, i, Word::new(w + d));
    }
    // (what, damage, verify's answer today, sealed again afterwards)
    std::vec![
        ("sound", |_, _| {}, Ok(()), true),
        ("magic", |st, s| add(st, s, 0, 1), Err(E_IO), true),
        ("level -1", |st, s| st.set_word(s, N_LEVEL as usize, Word::new(-1)), Err(E_IO), true),
        ("level 7", |st, s| st.set_word(s, N_LEVEL as usize, Word::new(7)), Ok(()), true),
        ("level 8", |st, s| st.set_word(s, N_LEVEL as usize, Word::new(8)), Err(E_IO), true),
        // Not sealed: sealing sums up to N_USED, and -1 words is past any end.
        ("used -1", |st, s| st.set_word(s, N_USED as usize, Word::new(-1)), Err(E_IO), false),
        ("used ROOM + 1", |st, s| st.set_word(s, N_USED as usize, Word::new(node::ROOM as i64 + 1)), Err(E_IO), true),
        ("used + 2^32", |st, s| add(st, s, N_USED as usize, 1 << 32), Err(E_IO), true),
        ("used past the items", |st, s| add(st, s, N_USED as usize, 6), Err(E_IO), true),
        ("used short of the items", |st, s| add(st, s, N_USED as usize, -1), Err(E_IO), true),
        ("count -1", |st, s| st.set_word(s, N_COUNT as usize, Word::new(-1)), Err(E_IO), true),
        ("count above used", |st, s| {
            let u = st.word(s, N_USED as usize).to_i64();
            st.set_word(s, N_COUNT as usize, Word::new(u + 1))
        }, Err(E_IO), true),
        ("count + 2^32", |st, s| add(st, s, N_COUNT as usize, 1 << 32), Err(E_IO), true),
        ("count one short", |st, s| add(st, s, N_COUNT as usize, -1), Err(E_IO), true),
        ("count one more", |st, s| add(st, s, N_COUNT as usize, 1), Err(E_IO), true),
        ("key length -1", |st, s| st.set_word(s, N_ITEMS as usize + IT_KLEN as usize, Word::new(-1)), Err(E_IO), true),
        ("key length KEY_MAX + 1", |st, s| st.set_word(s, N_ITEMS as usize + IT_KLEN as usize, Word::new(KEY_MAX as i64 + 1)), Err(E_IO), true),
        ("key length + 2^32", |st, s| add(st, s, N_ITEMS as usize + IT_KLEN as usize, 1 << 32), Err(E_IO), true),
        ("value length -1", |st, s| st.set_word(s, N_ITEMS as usize + IT_VLEN as usize, Word::new(-1)), Err(E_IO), true),
        ("value length ROOM + 1", |st, s| st.set_word(s, N_ITEMS as usize + IT_VLEN as usize, Word::new(node::ROOM as i64 + 1)), Err(E_IO), true),
        ("value length + 2^32", |st, s| add(st, s, N_ITEMS as usize + IT_VLEN as usize, 1 << 32), Err(E_IO), true),
        ("sum off by one", |st, s| add(st, s, N_SUM as usize, 1), Err(E_IO), false),
    ]
}

/// verify's answer on each damaged leaf, as it is today: the migration
/// moves these reads to `Word` and must not move one answer.
#[test]
fn verify_judges_each_damaged_leaf_as_it_always_has() {
    for (what, damage, want, reseal) in damages() {
        let mut st = MemStore::new(4);
        let s = st.zero(Word::new(2)).unwrap();
        node::init(&mut st, s, Word::new(0));
        for ino in [5, 6, 7] {
            let k = crate::key::Key::inode(trynum::Word::new(ino));
            let end = node::end(&st, s);
            node::insert(&mut st, s, end, &k, &[Word::new(ino), Word::new(2 * ino)]);
        }
        node::seal(&mut st, s, Word::new(1));
        assert_eq!(node::verify(&st, s), Ok(()), "precondition: the leaf is sound");
        damage(&mut st, s);
        if reseal {
            self::reseal(&mut st, s);
        }
        assert_eq!(node::verify(&st, s), want, "{what}");
    }
}

/// The same damage to a mounted filesystem's root leaf: the mount refuses
/// it, and the checker says why without reading past what verify allowed.
#[test]
fn a_damaged_root_leaf_is_refused_and_explained_never_a_panic() {
    let mut fs = new(20);
    for n in ["a", "b", "c"] {
        fs.create(ROOT_INO, &cps(n), T_FILE, MODE_FILE).unwrap();
    }
    fs.commit_both().unwrap();
    let root = fs.root;
    for (what, damage, want, reseal) in damages() {
        if want.is_ok() {
            continue;
        }
        let mut st = MemStore::from_image(&fs.store.image()).unwrap();
        let s = st.load(root).unwrap();
        assert_eq!(node::level(&st, s).to_i64(), 0, "precondition: the root is a leaf");
        damage(&mut st, s);
        if reseal {
            self::reseal(&mut st, s);
        }
        let mut again = Fs::new(MemStore::from_image(&st.image()).unwrap());
        assert_eq!(again.mount(), Err(E_IO), "{what}");
        let why = why_not_mounted(&mut again);
        assert!(!why.is_empty(), "{what}");
    }
}

/// A disk image file holding a tryte outside ±9,841 is refused with E_IO,
/// never joined into a number outside a word (Q1 of #220's plan).
#[test]
fn an_image_with_a_tryte_past_its_range_is_refused() {
    let mut image = new(20).store.image();
    assert!(MemStore::from_image(&image).is_ok(), "precondition: a sound image loads");
    for bad in [9842i16, -9842, i16::MAX, i16::MIN] {
        image[6..8].copy_from_slice(&bad.to_le_bytes());
        assert!(matches!(MemStore::from_image(&image), Err(e) if e == E_IO), "a tryte of {bad}");
    }
}

#[test]
fn copying_words_within_one_slot_is_a_move() {
    // tryfs copies between two slots, but the trait lets a caller name
    // one slot twice: the copy must then be move_words', whichever way
    // the ranges overlap, not a forward loop that reads what it has just
    // written (#222; the file server's own copy is ptr::copy for this).
    for (from, to) in [(0, 2), (2, 0)] {
        let mut st = MemStore::new(1);
        let s = st.zero(Word::ZERO).unwrap();
        let mut want: Vec<Word> = (1..=8).map(Word::new).collect();
        for (i, &w) in want.iter().enumerate() {
            st.set_word(s, i, w);
        }
        st.copy_words(s, from, s, to, 5);
        want.copy_within(from..from + 5, to);
        let got: Vec<Word> = (0..8).map(|i| st.word(s, i)).collect();
        assert_eq!(got, want, "from {from} to {to}");
    }
}
