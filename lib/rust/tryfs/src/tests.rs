//! The filesystem on a disk in memory, checked after every change.

use std::collections::BTreeMap;
use std::string::String;
use std::vec::Vec;

use crate::check::check;
use crate::data_tests::put;
use crate::fs::{Fs, Inode, Time};
use crate::key::NAME_LEN;
use crate::layout::*;
use crate::mem::MemStore;
use crate::store::Store;
use crate::tree::Item;

pub(crate) fn cps(s: &str) -> Vec<i32> {
    s.chars().map(|c| c as i32).collect()
}

pub(crate) fn new(blocks: usize) -> Fs<MemStore> {
    let mut fs = Fs::new(MemStore::new(blocks));
    fs.now = Time { secs: 1_800_000_000, nanos: 5 };
    fs.format(blocks as i64).unwrap();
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
    assert_eq!(fs.used.len(), fs.used.count(fs.blocks), "used: kept against walked");
    assert_eq!(fs.held.len(), fs.held.count(fs.blocks), "held: kept against walked");
}

/// Damage word `word` of block `block` in a disk image: its low tryte's
/// low byte xored with 1, a bit the disk lost.
pub(crate) fn flip(image: &mut [u8], block: usize, word: usize) {
    image[(block * PAGE as usize + 3 * word) * 2] ^= 1;
}

/// Mount the disk afresh from its image, as another program would.
pub(crate) fn remount(fs: &Fs<MemStore>) -> Fs<MemStore> {
    let mut again = Fs::new(MemStore::from_image(&fs.store.image()));
    again.mount().unwrap();
    again
}

pub(crate) fn names(fs: &mut Fs<MemStore>, dir: i64) -> Vec<String> {
    let mut out = Vec::new();
    let mut it = Item::new();
    let mut after = None;
    while fs.next_entry(dir, after.as_ref(), &mut it).unwrap() {
        let mut name = [0; NAME_LEN];
        let n = it.key.name(&mut name);
        out.push(name[..n].iter().map(|&c| char::from_u32(c as u32).unwrap()).collect());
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
    assert_eq!((root.links, root.size, root.parent), (2, 2, ROOT_INO));
    assert_eq!(root.mtime, Time { secs: 1_800_000_000, nanos: 5 });
    assert_eq!(fs.free_blocks(), 10 - 3); // two superblocks and the leaf
    let mut fs = remount(&fs);
    ok(&mut fs);
    assert_eq!(fs.inodes, 1);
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
    let root = fs.root as usize;
    let at = (root * PAGE as usize + 3 * N_ITEMS as usize + 5) * 2; // inside the root's item
    image[at] ^= 1;
    let mut bad = Fs::new(MemStore::from_image(&image));
    assert_eq!(bad.mount(), Err(E_IO));
}

#[test]
fn a_walk_asks_each_directory_it_searches_and_new_files_are_the_owners() {
    let mut fs = new(20);
    fs.owner = (7, 8);
    let a = fs.create(ROOT_INO, &cps("a"), T_DIR, MODE_DIR).unwrap();
    let f = fs.create(a.ino, &cps("f"), T_FILE, MODE_FILE).unwrap();
    assert_eq!((a.uid, a.gid, f.uid, f.gid), (7, 8, 7, 8));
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
    assert_eq!(fs.iget(ROOT_INO).unwrap().links, 3);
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
    assert_eq!(fs.inodes, 1);
    // Two superblocks and the leaf; what the last commit freed, the tree
    // before it, is held until the next.
    assert_eq!(fs.free_blocks() + fs.held_count(), 20 - 3);
}

#[test]
fn a_directory_lists_in_name_order() {
    let mut fs = new(20);
    for n in ["pear", "apple", "fig", "Banana", "apple2", "a"] {
        fs.create(ROOT_INO, &cps(n), T_FILE, MODE_FILE).unwrap();
    }
    fs.commit().unwrap();
    assert_eq!(names(&mut fs, ROOT_INO), ["Banana", "a", "apple", "apple2", "fig", "pear"]);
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
    assert!(crate::node::level(&fs.store, s) >= 1, "2000 files fit one leaf?");
    let mut again = remount(&fs);
    ok(&mut again);
    assert_eq!(names(&mut again, ROOT_INO).len(), n);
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
    assert_eq!(fs.free_blocks(), 200 - 3, "the tree shrank back to one leaf");
}

#[test]
fn an_aborted_call_leaves_the_disk_as_it_was() {
    let mut fs = new(20);
    fs.create(ROOT_INO, &cps("kept"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let image = fs.store.image();
    let free = fs.free_blocks();
    let held = fs.held_count();
    assert!(held > 0, "the commit's old leaf is held");
    fs.create(ROOT_INO, &cps("lost"), T_DIR, MODE_DIR).unwrap();
    let f = fs.resolve(ROOT_INO, &cps("kept")).unwrap();
    put(&mut fs, f, 0, &[]).unwrap();
    fs.abort();
    assert_eq!(fs.store.image(), image);
    assert_eq!((fs.free_blocks(), fs.held_count()), (free, held), "what the last commit freed stays held");
    assert_eq!(names(&mut fs, ROOT_INO), ["kept"]);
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
    let sb = 2 * PAGE as usize * FS_SUPERS as usize;
    mid[..sb].copy_from_slice(&before[..sb]);
    let mut old = Fs::new(MemStore::from_image(&mid));
    old.mount().unwrap();
    assert_eq!(names(&mut old, ROOT_INO), ["one"]);
    ok(&mut old);
}

#[test]
fn file_blocks_grow_extents_and_holes_read_as_none() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    for fb in 0..5 {
        put(&mut fs, f.ino, fb, &[]).unwrap();
    }
    let b9 = put(&mut fs, f.ino, 9, &[]).unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = 10 * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    let b0 = fs.bmap(f.ino, 0).unwrap();
    for fb in 0..5 {
        assert_eq!(fs.bmap(f.ino, fb).unwrap(), b0 + fb, "one extent");
    }
    assert_eq!(fs.bmap(f.ino, 7).unwrap(), NO_BLOCK);
    assert_eq!(fs.bmap(f.ino, 9).unwrap(), b9);
    let extents = crate::check::records(&mut fs).unwrap().iter().filter(|r| r.key.kind() == K_EXTENT).count();
    assert_eq!(extents, 2);
    fs.free_data(f.ino, 3).unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = 3 * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    assert_eq!(fs.bmap(f.ino, 2).unwrap(), b0 + 2);
    assert_eq!(fs.bmap(f.ino, 3).unwrap(), NO_BLOCK);
    assert_eq!(fs.bmap(f.ino, 9).unwrap(), NO_BLOCK);
    // Settled counts, both superblocks naming the tree and nothing held,
    // so that the difference is the file's three blocks alone.
    fs.commit_both().unwrap();
    let free = fs.free_blocks();
    fs.unlink(ROOT_INO, &cps("data")).unwrap();
    fs.commit_both().unwrap();
    assert_eq!(fs.free_blocks(), free + 3);
    ok(&mut fs);
}

/// The extent record of inode `ino` ending at file block `end` - 1.
fn extent_of(fs: &mut Fs<MemStore>, ino: i64, end: i64) -> crate::extent::Extent {
    let mut it = Item::new();
    assert!(fs.get(&crate::Key::extent(ino, end), &mut it).unwrap(), "an extent ends at {end}");
    crate::extent::Extent::from_value(it.value()).expect("a sound extent")
}

#[test]
fn an_extent_records_the_commit_that_wrote_it() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    put(&mut fs, f.ino, 0, &[]).unwrap();
    fs.commit().unwrap();
    let c = fs.seq; // the commit that wrote block 0
    put(&mut fs, f.ino, 1, &[]).unwrap(); // grows the extent, in the next commit
    let mut node = fs.iget(f.ino).unwrap();
    node.size = 2 * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    assert_eq!(fs.seq, c + 1, "block 1 went out in a later commit");
    let e = extent_of(&mut fs, f.ino, 2);
    assert_eq!((e.len, e.birth), (2, c), "the extent keeps the commit of its first block");
    assert_eq!(&e.sums[..2], &[0, 0], "a sum per block");
    ok(&mut fs);
}

#[test]
fn an_extent_stops_at_ext_max() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    for fb in 0..=EXT_MAX {
        put(&mut fs, f.ino, fb, &[]).unwrap();
    }
    let mut node = fs.iget(f.ino).unwrap();
    node.size = (EXT_MAX + 1) * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    let lens: Vec<i64> = crate::check::records(&mut fs)
        .unwrap()
        .iter()
        .filter(|r| r.key.ino() == f.ino && r.key.kind() == K_EXTENT)
        .map(|r| r.value[EX_LEN as usize])
        .collect();
    assert_eq!(lens, [EXT_MAX, 1]);
    let last = fs.bmap(f.ino, EXT_MAX - 1).unwrap();
    assert_eq!(fs.bmap(f.ino, EXT_MAX).unwrap(), last + 1, "the next block is free, so the new extent takes it");
}

#[test]
fn a_mount_refuses_an_extent_born_after_its_leaf() {
    let mut fs = new(30);
    let birth = fs.this_commit() + 1; // one commit later than the leaf's
    let e = crate::extent::Extent { start: 10, len: 1, birth, sums: [0; EXT_MAX as usize] };
    let mut v = [0; crate::tree::VALUE_MAX];
    let n = e.value(&mut v);
    fs.put(&crate::Key::extent(ROOT_INO + 1, 1), &v[..n]).unwrap();
    fs.commit_both().unwrap(); // both superblocks name the leaf
    let mut again = Fs::new(MemStore::from_image(&fs.store.image()));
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
        let e = crate::extent::Extent { start, len, birth: fs.this_commit(), sums: [0; EXT_MAX as usize] };
        let mut v = [0; crate::tree::VALUE_MAX];
        e.value(&mut v);
        fs.put(&crate::Key::extent(ROOT_INO + 1, len), &v[..words]).unwrap();
        fs.commit_both().unwrap(); // both superblocks name the leaf
        Fs::new(MemStore::from_image(&fs.store.image())).mount()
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
        put(&mut fs, f.ino, fb, &[]).unwrap();
    }
    let mut e = extent_of(&mut fs, f.ino, 5);
    assert_eq!(e.len, 5, "the precondition: one extent of 5");
    e.sums[..5].copy_from_slice(&[1, 2, 3, 4, 5]);
    let mut v = [0; crate::tree::VALUE_MAX];
    let n = e.value(&mut v);
    fs.put(&crate::Key::extent(f.ino, 5), &v[..n]).unwrap();
    fs.free_data(f.ino, 3).unwrap();
    let kept = extent_of(&mut fs, f.ino, 3);
    assert_eq!((kept.start, kept.len, kept.birth), (e.start, 3, e.birth));
    assert_eq!(&kept.sums[..4], &[1, 2, 3, 0], "the sums of the blocks given back go");
}

#[test]
fn giving_back_the_end_of_an_older_extent_keeps_the_commit_it_was_born_in() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    for fb in 0..5 {
        put(&mut fs, f.ino, fb, &[]).unwrap();
    }
    let mut node = fs.iget(f.ino).unwrap();
    node.size = 5 * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    let born = extent_of(&mut fs, f.ino, 5).birth;
    assert!(born < fs.this_commit(), "precondition: the extent is older than this call");
    fs.free_data(f.ino, 3).unwrap();
    let kept = extent_of(&mut fs, f.ino, 3);
    assert_eq!((kept.len, kept.birth), (3, born), "what stays keeps its birth, not this call's commit");
}

#[test]
fn the_checker_reports_an_extent_born_after_its_leaf() {
    let mut fs = new(40);
    let f = fs.create(ROOT_INO, &cps("data"), T_FILE, MODE_FILE).unwrap();
    let birth = fs.this_commit() + 1;
    let e = crate::extent::Extent { start: 10, len: 1, birth, sums: [0; EXT_MAX as usize] };
    let mut v = [0; crate::tree::VALUE_MAX];
    let n = e.value(&mut v);
    fs.put(&crate::Key::extent(f.ino, 1), &v[..n]).unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = PAGE;
    fs.iput(&node).unwrap();
    let bad = check(&mut fs);
    assert_eq!(bad.len(), 1, "{bad:#?}");
    assert!(bad[0].contains("an extent born at commit"), "{bad:#?}");
}

#[test]
fn a_full_disk_says_so_and_changes_nothing() {
    let mut fs = new(6);
    let f = fs.create(ROOT_INO, &cps("big"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let mut fb = 0;
    loop {
        match put(&mut fs, f.ino, fb, &[]) {
            Ok(_) => {
                let mut node = fs.iget(f.ino).unwrap();
                node.size = (fb + 1) * PAGE;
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
                    Err(e) => panic!("{e}"),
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
    let mut name = [0; NAME_LEN];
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
                    model.insert(name, node.ino);
                }
                Err(e) => assert!(e == E_EXIST && model.contains_key(&name), "{e}"),
            },
            2 => match fs.unlink(ROOT_INO, &cps(&name)) {
                Ok(()) => assert!(model.remove(&name).is_some()),
                Err(e) => assert!(e == E_NOENT && !model.contains_key(&name)),
            },
            _ => {
                if let Some(&ino) = model.get(&name) {
                    let fb = rand(3) as i64;
                    put(&mut fs, ino, fb, &[]).unwrap();
                    let mut node = fs.iget(ino).unwrap();
                    node.size = node.size.max((fb + 1) * PAGE);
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
            assert_eq!(names(&mut again, ROOT_INO), model.keys().cloned().collect::<Vec<_>>());
        }
    }
    fs.commit().unwrap();
    ok(&mut fs);
    let listed = names(&mut fs, ROOT_INO);
    assert_eq!(listed, model.keys().cloned().collect::<Vec<_>>());
}

// relatime with the clock behind the file: an access time that is not
// past the file's changes would leave it still due, so every read would
// commit one and record nothing. Such a time is not written.

const T: Time = Time { secs: 1_800_000_000, nanos: 5 };

/// A file `a` whose times are all at `T` except ctime, which is `ctime`,
/// committed, so it is due. The filesystem and `a`.
fn due_at(ctime: Time) -> (Fs<MemStore>, i64) {
    let mut fs = new(20);
    let mut node = fs.create(ROOT_INO, &cps("a"), T_FILE, MODE_FILE).unwrap();
    (node.atime, node.mtime, node.ctime) = (T, T, ctime);
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    assert!(fs.atime_due(node.ino).unwrap()); // precondition
    (fs, node.ino)
}

/// Read `a` `reads` times at `now`, committing after each: how many
/// superblocks that wrote, and `a`'s access time after.
fn read_at(fs: &mut Fs<MemStore>, a: i64, now: Time, reads: usize) -> (i64, Time) {
    fs.now = now;
    let seq0 = fs.seq;
    for _ in 0..reads {
        fs.accessed(a).unwrap();
        fs.commit().unwrap();
    }
    (fs.seq - seq0, fs.iget(a).unwrap().atime)
}

#[test]
fn an_access_time_behind_the_files_changes_is_not_written() {
    let (mut fs, a) = due_at(T);
    let behind = Time { secs: T.secs - 1, nanos: T.nanos };
    assert_eq!(read_at(&mut fs, a, behind, 1), (0, T));
    assert_eq!(read_at(&mut fs, a, behind, 3), (0, T));
    assert!(fs.atime_due(a).unwrap()); // still due: nothing was recorded
    ok(&mut fs);
}

#[test]
fn an_access_time_equal_to_the_change_is_not_written() {
    // ctime later than mtime, so equal means equal to the later of them.
    let changed = Time { secs: T.secs + 5, nanos: T.nanos };
    let (mut fs, a) = due_at(changed);
    assert_eq!(read_at(&mut fs, a, changed, 3), (0, T));
    ok(&mut fs);
}

#[test]
fn an_access_time_past_the_changes_is_written_once() {
    let (mut fs, a) = due_at(T);
    let past = Time { secs: T.secs + 1, nanos: T.nanos };
    assert_eq!(read_at(&mut fs, a, past, 1), (1, past));
    assert!(!fs.atime_due(a).unwrap());
    assert_eq!(read_at(&mut fs, a, past, 1), (0, past));
    ok(&mut fs);
    ok(&mut remount(&fs));
}

#[test]
fn an_access_time_is_compared_to_the_nanosecond() {
    // Equal skips; one nanosecond past writes; one before skips.
    let (mut fs, a) = due_at(T);
    assert_eq!(read_at(&mut fs, a, T, 2), (0, T));
    let past = Time { secs: T.secs, nanos: T.nanos + 1 };
    assert_eq!(read_at(&mut fs, a, past, 1), (1, past));
    assert!(!fs.atime_due(a).unwrap());
    let (mut fs, a) = due_at(T);
    let before = Time { secs: T.secs, nanos: T.nanos - 1 };
    assert_eq!(read_at(&mut fs, a, before, 2), (0, T));
}

// A read's access time is its own transaction, and best effort
// (Fs::note_read): whatever stops it, the read was served, so the time
// is dropped and the read still reports what it delivered.

#[test]
fn a_read_note_past_the_changes_commits_once() {
    let (mut fs, a) = due_at(T);
    let past = Time { secs: T.secs + 1, nanos: T.nanos };
    let seq0 = fs.seq;
    fs.note_read(a, || past);
    assert_eq!((fs.seq - seq0, fs.iget(a).unwrap().atime), (1, past));
    assert!(!fs.changed());
    // Not due now: the clock is not even asked.
    fs.note_read(a, || panic!("asked the clock for a file not due"));
    assert_eq!(fs.seq - seq0, 1);
    ok(&mut remount(&fs));
}

#[test]
fn a_read_note_the_disk_refuses_is_dropped() {
    let (mut fs, a) = due_at(T);
    let before = fs.store.image();
    fs.store.cut_after(0, 0); // the disk refuses every write from here
    fs.note_read(a, || Time { secs: T.secs + 1, nanos: T.nanos });
    assert!(!fs.changed(), "the refused time is still there to commit");
    assert!(!fs.mounted, "the next call mounts again, and meets the disk");
    let disk = fs.store.disk_image();
    assert!(disk == before, "precondition: nothing reached the disk");
    let mut up = Fs::new(MemStore::from_image(&disk));
    up.mount().unwrap();
    assert_eq!(up.iget(a).unwrap().atime, T);
    ok(&mut up);
}

#[test]
fn a_read_note_that_meets_a_damaged_node_is_dropped() {
    let (mut fs, a) = due_at(T);
    let dir = fs.iget(ROOT_INO).unwrap();
    fs.iget(a).unwrap(); // cached, so the due check reads no node
    let s = fs.store.load(fs.root).unwrap();
    fs.store.set_word(s, N_SUM as usize, 1); // the root no longer matches RT_SUM
    assert_eq!(fs.lookup(&dir, &cps("zz")), Err(E_IO)); // precondition
    let seq0 = fs.seq;
    fs.note_read(a, || Time { secs: T.secs + 1, nanos: T.nanos });
    assert!(!fs.changed());
    assert_eq!(fs.seq, seq0);
}

#[test]
fn a_read_note_leaves_another_change_alone() {
    // It commits on its own, so it must neither carry another change of
    // the call to the disk nor throw one away.
    let (mut fs, a) = due_at(T);
    let mut other = fs.iget(a).unwrap();
    other.mode = 0o600;
    fs.iput(&other).unwrap();
    let seq0 = fs.seq;
    fs.note_read(a, || Time { secs: T.secs + 1, nanos: T.nanos });
    assert_eq!(fs.seq, seq0);
    assert!(fs.changed());
    assert_eq!(fs.iget(a).unwrap().mode, 0o600);
}

/// A 243-block disk with the rotor, where `alloc` looks first, past
/// block 40: an Fs a bigger disk has used.
fn rotor_past_40() -> Fs<MemStore> {
    let mut fs = new(243);
    let mut last = 0;
    for _ in 0..60 {
        last = fs.alloc(0).unwrap();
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
            fs.format(40).unwrap();
        } else {
            fs.store = MemStore::from_image(&small);
            fs.mount().unwrap();
        }
        assert_eq!(fs.blocks, 40, "{how}");
        let taken: Vec<i64> = (0..fs.blocks).filter(|&b| !fs.in_use(b)).collect();
        for &b in &taken {
            fs.used.set(b);
        }
        assert_eq!(fs.free_blocks(), 0, "{how}: precondition");
        assert_eq!(fs.with_reserve(|fs| fs.alloc(0)), Err(E_NOSPC), "{how}");
        for &b in &taken {
            fs.used.clear(b);
        }
        counts_ok(&fs);
        runs += 1;
    }
    assert_eq!(runs, 2);
}
