//! The blocks a full disk keeps back for the calls that free space.

use crate::fs::Fs;
use crate::layout::*;
use crate::mem::MemStore;
use crate::tests::{cps, new, ok};

#[test]
fn the_reserve_is_a_share_of_the_disk_up_to_reserve_blocks() {
    // Only the count matters: a 19,683-block image would take 775 MB.
    let mut fs = Fs::new(MemStore::new(3));
    for (blocks, want) in [
        (3, 0),
        (26, 0),
        (27, 1),
        (150, 5),
        (243, 9),
        (728, 26),
        (729, 27),
        (FS_MAX_BLOCKS, 27),
    ] {
        fs.blocks = blocks;
        assert_eq!(fs.reserve(), want, "{blocks} blocks");
    }
}

/// Write data blocks into file `ino` from block 0, each a call of its
/// own (bmap_alloc, then iput of the new size) and committed, until one
/// fails, which is aborted: its error, the blocks free when it failed
/// (counted before the abort gives back what the call took) and how many
/// blocks were written.
fn fill(fs: &mut Fs<MemStore>, ino: i64) -> (i64, i64, i64) {
    let mut n = 0;
    loop {
        let wrote = fs.bmap_alloc(ino, n).and_then(|_| {
            let mut node = fs.iget(ino)?;
            node.size = (n + 1) * PAGE;
            fs.iput(&node)
        });
        if let Err(e) = wrote {
            let free = fs.free_blocks();
            fs.abort();
            return (e, free, n);
        }
        fs.commit().unwrap();
        n += 1;
    }
}

/// A 243-block disk filled as far as ordinary calls go: `a` and `y` of
/// one data block each, a directory `d`, an empty file `x`, and `fill`
/// written until a call said E_NOSPC. The filesystem, `fill`'s inode and
/// its blocks.
fn full() -> (Fs<MemStore>, i64, i64) {
    let mut fs = new(243);
    for (name, typ, mode, blocks) in [
        ("a", T_FILE, MODE_FILE, 1),
        ("d", T_DIR, MODE_DIR, 0),
        ("x", T_FILE, MODE_FILE, 0),
        ("y", T_FILE, MODE_FILE, 1),
    ] {
        let mut node = fs.create(ROOT_INO, &cps(name), typ, mode).unwrap();
        if blocks == 1 {
            fs.bmap_alloc(node.ino, 0).unwrap();
            node.size = PAGE;
            fs.iput(&node).unwrap();
        }
    }
    let f = fs.create(ROOT_INO, &cps("fill"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let (e, _, n) = fill(&mut fs, f);
    assert_eq!(e, E_NOSPC);
    (fs, f, n)
}

#[test]
fn ordinary_writes_stop_at_the_reserve() {
    let mut fs = new(243);
    assert_eq!(fs.reserve(), 9);
    let f = fs.create(ROOT_INO, &cps("fill"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let (e, free, n) = fill(&mut fs, f);
    assert_eq!(e, E_NOSPC);
    // Allocations take one block at a time and each refuses once only
    // the reserve is free, so the refusal finds exactly the reserve.
    assert_eq!(free, 9);
    assert!(n > 200, "{n}");
    ok(&mut fs);
}

#[test]
fn a_disk_too_small_for_a_reserve_fills_to_its_last_block() {
    let mut fs = new(26);
    assert_eq!(fs.reserve(), 0);
    let f = fs.create(ROOT_INO, &cps("fill"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let (e, free, _) = fill(&mut fs, f);
    assert_eq!((e, free), (E_NOSPC, 0));
}

#[test]
fn a_full_disk_keeps_its_reserve_and_its_files() {
    let (mut fs, f, n) = full();
    // The abort gave back what the refused call took, and the commit
    // before it left at least the reserve free.
    assert!(fs.free_blocks() >= fs.reserve(), "{}", fs.free_blocks());
    assert_eq!(fs.iget(f).unwrap().size, n * PAGE);
    ok(&mut fs);
}

/// Allocate ordinary blocks within the current transaction until one is
/// refused, so that exactly the reserve is free. A full disk settles with
/// the reserve plus the old path the last commit freed, so a call that
/// copies no more nodes than that would never reach the reserve; after
/// this, any copy must come from it. The caller aborts, never commits.
fn squeeze(fs: &mut Fs<MemStore>) {
    while fs.alloc(0).is_ok() {}
    assert_eq!(fs.free_blocks(), fs.reserve());
}

#[test]
fn calls_that_free_space_may_take_the_reserve() {
    let mut done = 0;
    for call in ["unlink", "rmdir", "truncate", "rename over"] {
        let (mut fs, _, _) = full();
        let y = fs.resolve(ROOT_INO, &cps("y")).unwrap();
        squeeze(&mut fs);
        // Precondition: no ordinary call can have a block.
        assert_eq!(fs.create(ROOT_INO, &cps("new"), T_FILE, MODE_FILE).map(|_| ()), Err(E_NOSPC), "{call}");
        let run = |fs: &mut Fs<MemStore>| match call {
            "unlink" => fs.unlink(ROOT_INO, &cps("a")),
            "rmdir" => fs.rmdir(ROOT_INO, &cps("d")),
            "truncate" => fs.truncate(y),
            _ => fs.rename(ROOT_INO, &cps("x"), ROOT_INO, &cps("y")),
        };
        assert_eq!(run(&mut fs), Ok(()), "{call}");
        assert!(fs.free_blocks() < fs.reserve(), "{call} took nothing from the reserve");
        fs.abort();
        // And on the disk as it was, committed and whole.
        assert_eq!(run(&mut fs), Ok(()), "{call}");
        fs.commit().unwrap();
        ok(&mut fs);
        done += 1;
    }
    assert_eq!(done, 4);
}

#[test]
fn a_rename_that_replaces_nothing_is_ordinary() {
    let (mut fs, _, _) = full();
    squeeze(&mut fs);
    assert_eq!(fs.rename(ROOT_INO, &cps("x"), ROOT_INO, &cps("z")), Err(E_NOSPC));
}

#[test]
fn a_truncation_does_not_lend_the_reserve_to_the_data_after_it() {
    // The host's put: truncate, then write, in one transaction.
    let (mut fs, _, _) = full();
    let a = fs.resolve(ROOT_INO, &cps("a")).unwrap();
    squeeze(&mut fs);
    assert_eq!(fs.truncate(a), Ok(()));
    assert_eq!(fs.bmap_alloc(a, 0).map(|_| ()), Err(E_NOSPC));
}

#[test]
fn clearing_setuid_after_a_truncation_needs_no_block() {
    // The server's open with O_TRUNC by anyone but root: the inode's
    // leaf is already this call's copy, so its put is in place.
    let (mut fs, _, _) = full();
    let y = fs.resolve(ROOT_INO, &cps("y")).unwrap();
    squeeze(&mut fs);
    fs.truncate(y).unwrap();
    let mut node = fs.iget(y).unwrap();
    node.mode &= !(MODE_SETUID | MODE_SETGID);
    assert_eq!(fs.iput(&node), Ok(()));
}

#[test]
fn every_allocator_leaves_the_reserve() {
    // Each of the three allocators, alone in a call, takes what it can:
    // fill() reaches the reserve through whichever guard trips first, so
    // it cannot tell whether every one refuses. A call that grows a
    // file's extent block after block (alloc_at) or starts extents in a
    // leaf it already copied (alloc) allocates no node to stop it.
    let mut fs = new(243);
    let r = fs.reserve();
    assert_eq!(r, 9);
    fs.commit().unwrap();
    assert!(fs.free_blocks() > r);
    let mut taken = 0;
    while fs.alloc(0).is_ok() {
        taken += 1;
    }
    assert!(taken > 200, "{taken}");
    assert_eq!(fs.free_blocks(), r, "alloc");
    assert_eq!(fs.alloc(0), Err(E_NOSPC));
    fs.abort();
    while fs.alloc_node().is_ok() {}
    assert_eq!(fs.free_blocks(), r, "alloc_node");
    assert_eq!(fs.alloc_node(), Err(E_NOSPC));
    fs.abort();
    for b in FS_SUPERS..fs.blocks {
        fs.alloc_at(b);
    }
    assert_eq!(fs.free_blocks(), r, "alloc_at");
    fs.abort();
    ok(&mut fs);
}

#[test]
fn one_long_write_stops_at_the_reserve() {
    let mut fs = new(243);
    let f = fs.create(ROOT_INO, &cps("big"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let mut n = 0;
    let e = loop {
        match fs.bmap_alloc(f, n) {
            Ok(_) => n += 1,
            Err(e) => break e,
        }
    };
    assert_eq!((e, fs.free_blocks()), (E_NOSPC, fs.reserve()));
    fs.abort();
    ok(&mut fs);
}
