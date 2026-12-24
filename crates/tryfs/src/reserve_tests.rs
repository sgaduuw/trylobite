//! The blocks a full disk keeps back for the calls that free space.

use trynum::Word;

use std::format;
use std::string::String;
use std::vec::Vec;

use crate::data_tests::put;
use crate::fs::{Fs, Time};
use crate::inline_tests::write;
use crate::key::{Key, NAME_LEN};
use crate::consts::*;
use crate::layout;
use crate::mem::MemStore;
use crate::node;
use crate::store::Store;
use crate::tests::{cps, inline_of, new, ok, remount, w};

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
        (FS_MAX_BLOCKS.to_i64(), 27),
    ] {
        fs.blocks = w(blocks);
        assert_eq!(fs.reserve(), w(want), "{blocks} blocks");
    }
}

/// Write data blocks into file `ino` from block 0, each a call of its
/// own (a write of the block, then iput of the new size) and committed,
/// until one fails, which is aborted: its error, the blocks free when it
/// failed (counted before the abort gives back what the call took) and
/// how many blocks were written.
fn fill(fs: &mut Fs<MemStore>, ino: i64) -> (crate::Error, i64, i64) {
    let mut n = 0;
    loop {
        let wrote = put(fs, ino, n, &[]).and_then(|_| {
            let mut node = fs.iget(w(ino))?;
            node.size = w((n + 1) * layout::PAGE);
            fs.iput(&node)
        });
        if let Err(e) = wrote {
            let free = fs.free_blocks();
            fs.abort();
            return (e, free.to_i64(), n);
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
            put(&mut fs, node.ino.to_i64(), 0, &[]).unwrap();
            node.size = PAGE;
            fs.iput(&node).unwrap();
        }
    }
    let f = fs.create(ROOT_INO, &cps("fill"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let (e, _, n) = fill(&mut fs, f.to_i64());
    assert_eq!(e, E_NOSPC);
    (fs, f.to_i64(), n)
}

#[test]
fn ordinary_writes_stop_at_the_reserve() {
    let mut fs = new(243);
    assert_eq!(fs.reserve(), w(9));
    let f = fs.create(ROOT_INO, &cps("fill"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let (e, free, n) = fill(&mut fs, f.to_i64());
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
    assert_eq!(fs.reserve(), w(0));
    let f = fs.create(ROOT_INO, &cps("fill"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let (e, free, _) = fill(&mut fs, f.to_i64());
    assert_eq!((e, free), (E_NOSPC, 0));
}

#[test]
fn a_full_disk_keeps_its_reserve_and_its_files() {
    let (mut fs, f, n) = full();
    // The abort gave back what the refused call took, and the commit
    // before it left at least the reserve free.
    assert!(fs.free_blocks() >= fs.reserve(), "{}", fs.free_blocks().to_i64());
    assert_eq!(fs.iget(w(f)).unwrap().size, w(n * layout::PAGE));
    ok(&mut fs);
}

/// Allocate ordinary blocks within the current transaction until one is
/// refused, so that exactly the reserve is free. A full disk settles with
/// the reserve plus the old path the last commit freed, so a call that
/// copies no more nodes than that would never reach the reserve; after
/// this, any copy must come from it. The caller aborts, never commits.
fn squeeze(fs: &mut Fs<MemStore>) {
    while fs.alloc(w(0)).is_ok() {}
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
    assert_eq!(put(&mut fs, a.to_i64(), 0, &[]).map(|_| ()), Err(E_NOSPC));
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
    node.mode = w(node.mode.to_i64() & !(layout::MODE_SETUID | layout::MODE_SETGID));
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
    assert_eq!(r, w(9));
    fs.commit().unwrap();
    assert!(fs.free_blocks() > r);
    let mut taken = 0;
    while fs.alloc(w(0)).is_ok() {
        taken += 1;
    }
    assert!(taken > 200, "{taken}");
    assert_eq!(fs.free_blocks(), r, "alloc");
    assert_eq!(fs.alloc(w(0)), Err(E_NOSPC));
    fs.abort();
    while fs.alloc_node().is_ok() {}
    assert_eq!(fs.free_blocks(), r, "alloc_node");
    assert_eq!(fs.alloc_node(), Err(E_NOSPC));
    fs.abort();
    for b in FS_SUPERS.to_i64()..fs.blocks.to_i64() {
        fs.alloc_at(w(b));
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
        match put(&mut fs, f.to_i64(), n, &[]) {
            Ok(_) => n += 1,
            Err(e) => break e,
        }
    };
    assert_eq!((e, fs.free_blocks()), (E_NOSPC, fs.reserve()));
    fs.abort();
    ok(&mut fs);
}

/// Take every free block but `free` by hand, in `used` alone: no call
/// made them, so the commit neither writes nor frees them. The blocks
/// taken, for the caller to give back before the checker looks.
fn leave_free(fs: &mut Fs<MemStore>, free: i64) -> Vec<i64> {
    let taken: Vec<i64> = (0..fs.blocks.to_i64()).filter(|&b| !fs.in_use(w(b))).skip(free as usize).collect();
    for &b in &taken {
        fs.used.set(trynum::Word::new(b));
    }
    assert_eq!(fs.free_blocks(), w(free)); // precondition
    taken
}

#[test]
fn statfs_free_is_zero_exactly_when_an_ordinary_allocation_is_refused() {
    // statfs (the file server, tryst/fsd) reports what an ordinary call can have as
    // the free blocks less the reserve, floored at 0; a program that
    // reads 0 there and so does not write must be one the server would
    // refuse, and one that reads more must be let through. Each of the
    // three allocators, at the reserve and one block either side.
    let mut fs = new(243);
    let r = fs.reserve();
    assert_eq!(r, w(9));
    let mut runs = 0;
    for free in [r - w(1), r, r + w(1)] {
        let taken = leave_free(&mut fs, free.to_i64());
        let none = (fs.free_blocks() - fs.reserve()).max(w(0)) == w(0);
        let at = (0..fs.blocks.to_i64()).find(|&b| !fs.in_use(w(b))).unwrap();
        let alloc = fs.alloc(w(0)).is_err();
        fs.abort();
        let alloc_node = fs.alloc_node().is_err();
        fs.abort();
        let alloc_at = !fs.alloc_at(w(at));
        fs.abort();
        assert_eq!([alloc, alloc_node, alloc_at], [none; 3], "free {}, statfs says none: {none}", free.to_i64());
        assert_eq!(none, free <= r, "free {}", free.to_i64()); // and the boundary is where it should be
        for &b in &taken {
            fs.used.clear(trynum::Word::new(b));
        }
        runs += 1;
    }
    assert_eq!(runs, 3);
    ok(&mut fs);
}

/// Unlink a file of 20 data blocks, then commit with the free blocks
/// set by hand so that, as the release check sees them (the blocks the
/// last commit held given back, those this one freed held), exactly
/// `beyond` more than the reserve plus the held ones are free. What is
/// held after the commit, how many superblocks it wrote, and how many
/// blocks the unlink's commit holds.
fn release_at(beyond: i64) -> (i64, i64, i64) {
    let mut fs = new(243);
    let mut big = fs.create(ROOT_INO, &cps("big"), T_FILE, MODE_FILE).unwrap();
    for n in 0..20 {
        put(&mut fs, big.ino.to_i64(), n, &[]).unwrap();
    }
    big.size = w(20) * PAGE;
    fs.iput(&big).unwrap();
    fs.commit().unwrap();
    fs.unlink(ROOT_INO, &cps("big")).unwrap();
    let held = fs.freed.count(fs.blocks).to_i64(); // what the commit will hold
    assert!(held > 20, "{held}"); // the data and the old path
    let free_now = fs.reserve() + w(held) + w(beyond) - fs.held_count();
    let taken = leave_free(&mut fs, free_now.to_i64());
    let seq0 = fs.seq;
    fs.commit().unwrap();
    fs.settle().unwrap(); // the next changing call's first step
    let out = (fs.held_count().to_i64(), (fs.seq - seq0).to_i64(), held);
    for &b in &taken {
        fs.used.clear(trynum::Word::new(b));
    }
    ok(&mut fs);
    ok(&mut remount(&fs));
    out
}

#[test]
fn the_release_fires_only_when_held_exceeds_free_beyond_the_reserve() {
    // Held equal to what is free beyond the reserve: no release, the
    // fallback kept. One more held than that: the release commit.
    let (after, writes, held) = release_at(0);
    assert_eq!((after, writes), (held, 1), "held == free - reserve released");
    let (after, writes, _) = release_at(-1);
    assert_eq!((after, writes), (0, 2), "held == free - reserve + 1 did not release");
}

/// Every leaf of the tree, left to right: its block and its keys.
pub(crate) fn leaves(fs: &mut Fs<MemStore>) -> Vec<(i64, Vec<Key>)> {
    let mut out = Vec::new();
    let root = fs.root;
    walk(fs, root.to_i64(), &mut out);
    out
}

fn walk(fs: &mut Fs<MemStore>, b: i64, out: &mut Vec<(i64, Vec<Key>)>) {
    let s = fs.node(w(b)).unwrap();
    let level = node::level(&fs.store, s).to_i64();
    let end = node::end(&fs.store, s);
    let (mut pos, mut keys, mut kids) = (node::ITEMS, Vec::new(), Vec::new());
    while pos < end {
        if level == 0 {
            keys.push(node::key(&fs.store, s, pos));
        } else {
            kids.push(node::value(&fs.store, s, pos, CH_BLOCK as usize).to_i64());
        }
        pos += node::size(&fs.store, s, pos);
    }
    if level == 0 {
        out.push((b, keys));
    } else {
        for k in kids {
            walk(fs, k, out);
        }
    }
}

fn name_of(k: &Key) -> String {
    let mut n = [trynum::Tryte::ZERO; NAME_LEN];
    let len = k.name(&mut n);
    n[..len].iter().map(|&c| trynum::Word::from(c).to_u32().and_then(char::from_u32).unwrap()).collect()
}

/// A 51-code-point name that sorts as its number does.
fn nm(i: u64) -> String {
    format!("n{:0>50}", i)
}

/// The number in a root entry's key that `nm` made, or None.
fn root_numeric(k: &Key) -> Option<u64> {
    if k.ino() != ROOT_INO || k.kind() != K_DIRENT {
        return None;
    }
    name_of(k).strip_prefix('n').and_then(|d| d.parse().ok())
}

fn dirent_leaves(ls: &[(i64, Vec<Key>)]) -> usize {
    ls.iter().filter(|(_, ks)| ks.iter().any(|k| k.ino() == ROOT_INO && k.kind() == K_DIRENT)).count()
}

/// The `nm` number each leaf starts with, for the leaves that start with one.
fn starts(ls: &[(i64, Vec<Key>)]) -> Vec<u64> {
    ls.iter().filter_map(|(_, ks)| root_numeric(&ks[0])).collect()
}

/// A tree with root entry `to` alone in its leaf L, and the leaf before
/// it full (`fill`) or with room: the filesystem and `to`.
fn shaped(fill: bool) -> (Fs<MemStore>, String) {
    let mut fs = new(729);
    fs.create(ROOT_INO, &cps("x"), T_FILE, MODE_FILE).unwrap();
    for i in 1..=1200u64 {
        fs.create(ROOT_INO, &cps(&nm(i * 1000)), T_FILE, MODE_FILE).unwrap();
        if i % 50 == 0 {
            fs.commit().unwrap();
        }
    }
    fs.commit().unwrap();
    let ls = leaves(&mut fs);
    let lp_last = root_numeric(ls[1].1.last().unwrap()).unwrap();
    let l_first = root_numeric(&ls[2].1[0]).unwrap();
    let l_rest: Vec<u64> = ls[2].1[1..].iter().map(|k| root_numeric(k).unwrap()).collect();
    let to = nm(l_first);
    let to_key = Key::dirent(ROOT_INO, &cps(&to));
    if fill {
        let mut f = lp_last + 1;
        loop {
            let ls = leaves(&mut fs);
            let s = fs.node(w(ls[1].0)).unwrap();
            if !node::fits(&fs.store, s, &to_key, 2) {
                break;
            }
            assert!(f < l_first);
            fs.create(ROOT_INO, &cps(&nm(f)), T_FILE, MODE_FILE).unwrap();
            fs.commit().unwrap();
            let ls2 = leaves(&mut fs);
            assert_eq!(dirent_leaves(&ls2), dirent_leaves(&ls), "a filler split L'");
            assert!(ls2[1].1.iter().any(|k| root_numeric(k) == Some(f)), "filler not in L'");
            f += 1;
        }
    }
    for i in l_rest {
        fs.unlink(ROOT_INO, &cps(&nm(i))).unwrap();
    }
    fs.commit().unwrap();
    let ls = leaves(&mut fs);
    assert_eq!(ls[2].1.len(), 1);
    assert_eq!(name_of(&ls[2].1[0]), to);
    let s = fs.node(w(ls[1].0)).unwrap();
    assert_eq!(node::fits(&fs.store, s, &to_key, 2), !fill);
    ok(&mut fs);
    (fs, to)
}

#[test]
fn a_replacing_rename_never_splits_a_leaf() {
    let mut runs = 0;
    for fill in [false, true] {
        let (mut fs, to) = shaped(fill);
        let before = starts(&leaves(&mut fs));
        let free0 = fs.free_blocks();
        fs.rename(ROOT_INO, &cps("x"), ROOT_INO, &cps(&to)).unwrap();
        let took = (free0 - fs.free_blocks()).to_i64();
        let after = starts(&leaves(&mut fs));
        fs.commit().unwrap();
        ok(&mut fs);
        let new: Vec<u64> = after.iter().copied().filter(|k| !before.contains(k)).collect();
        assert!(new.is_empty(), "fill={fill}: a replacing rename split a leaf, new leaf starts {new:?}, took {took}");
        runs += 1;
    }
    assert_eq!(runs, 2);
}

#[test]
fn the_reserve_nests_and_closes_after_an_error() {
    let mut fs = new(243);
    fs.create(ROOT_INO, &cps("a"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert_eq!(fs.unlink(ROOT_INO, &cps("missing")), Err(E_NOENT));
    assert!(!fs.reserve_open);
    let r = fs.with_reserve(|fs| {
        fs.unlink(ROOT_INO, &cps("a"))?;
        assert!(fs.reserve_open, "an inner freeing call closed the outer reserve");
        Ok(())
    });
    assert_eq!(r, Ok(()));
    assert!(!fs.reserve_open);
}

#[test]
fn a_delete_at_the_reserve_gives_its_blocks_back_at_once() {
    let (mut fs, _, n) = full();
    let (free, held) = (fs.free_blocks(), fs.held_count());
    fs.unlink(ROOT_INO, &cps("fill")).unwrap();
    fs.commit().unwrap();
    fs.settle().unwrap(); // the next call's first step
    // One leaf, the root, is copied and the old one freed: no net
    // node. So what comes free is what was held and fill's data.
    assert_eq!(fs.held_count(), w(0));
    assert_eq!(fs.free_blocks(), free + held + w(n));
    // And the next ordinary call has room.
    let mut g = fs.create(ROOT_INO, &cps("again"), T_FILE, MODE_FILE).unwrap();
    put(&mut fs, g.ino.to_i64(), 0, &[]).unwrap();
    g.size = PAGE;
    fs.iput(&g).unwrap();
    fs.commit().unwrap();
    ok(&mut fs);
    ok(&mut remount(&fs));
}

#[test]
fn an_access_time_takes_the_reserve() {
    let (mut fs, _, _) = full();
    let a = fs.resolve(ROOT_INO, &cps("a")).unwrap();
    fs.now = Time { secs: w(1_900_000_000), nanos: w(0) };
    assert!(fs.atime_due(a).unwrap()); // precondition
    squeeze(&mut fs);
    assert_eq!(fs.accessed(a), Ok(()));
    assert!(fs.free_blocks() < fs.reserve()); // it copied from the reserve
    assert_eq!(fs.iget(a).unwrap().atime, fs.now); // not skipped
}

#[test]
fn an_access_time_with_no_block_at_all_is_skipped() {
    let mut fs = new(20);
    let a = fs.create(ROOT_INO, &cps("a"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let was = fs.iget(a).unwrap().atime;
    // Every block in use, the reserve and all: what no call can relieve.
    for b in 0..fs.blocks.to_i64() {
        fs.used.set(trynum::Word::new(b));
    }
    assert_eq!(fs.free_blocks(), w(0));
    let now = Time { secs: w(1_900_000_000), nanos: w(0) };
    fs.now = now;
    assert!(fs.atime_due(a).unwrap());
    assert_eq!(fs.accessed(a), Err(E_NOSPC)); // precondition
    fs.abort();
    let seq0 = fs.seq;
    fs.note_read(a, || now);
    assert!(!fs.changed());
    assert_eq!(fs.seq, seq0);
    assert_eq!(fs.iget(a).unwrap().atime, was);
}

#[test]
fn an_access_time_that_meets_a_damaged_node_still_fails() {
    let mut fs = new(20);
    let a = fs.create(ROOT_INO, &cps("a"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let dir = fs.iget(ROOT_INO).unwrap(); // cached by the create
    fs.iget(a).unwrap(); // cached, so the due check reads no node
    let s = fs.store.load(fs.root).unwrap();
    fs.store.set_word(s, N_SUM as usize, Word::new(1)); // the root no longer matches RT_SUM
    // Precondition: a walk through the root now fails.
    assert_eq!(fs.lookup(&dir, &cps("zz")), Err(E_IO));
    fs.now = Time { secs: w(1_900_000_000), nanos: w(0) };
    assert!(fs.atime_due(a).unwrap()); // from the cache
    assert_eq!(fs.accessed(a), Err(E_IO));
}

/// Two leaves under a root, reserve 0: 400 files as supers_tests'
/// tall(), on 26 blocks, committed. file-000's inode is in the first
/// leaf, file-399's in the last.
fn two_leaves() -> Fs<MemStore> {
    let mut fs = new(26);
    for i in 0..400 {
        fs.create(ROOT_INO, &cps(&format!("file-{i:03}")), T_FILE, MODE_FILE).unwrap();
    }
    fs.commit().unwrap();
    fs
}

#[test]
fn an_access_time_after_other_changes_passes_e_nospc_on() {
    let mut fs = two_leaves();
    let a = fs.resolve(ROOT_INO, &cps("file-000")).unwrap();
    let z = fs.resolve(ROOT_INO, &cps("file-399")).unwrap();
    // The other change copies only the last leaf and the root.
    let mut other = fs.iget(z).unwrap();
    other.mode = w(0o600);
    fs.iput(&other).unwrap();
    for b in 0..fs.blocks.to_i64() {
        fs.used.set(trynum::Word::new(b));
    }
    fs.now = Time { secs: w(1_900_000_000), nanos: w(0) };
    assert_eq!(fs.accessed(a), Err(E_NOSPC));
    assert!(fs.changed()); // the other change was not thrown away
}

#[test]
fn a_skipped_access_time_leaves_nothing_behind() {
    // The skip after a partial copy: the leaf copied, then no block for
    // the root. Every block but `room` is taken here by hand, and given
    // back before the checker looks.
    let mut fs = two_leaves();
    assert!(leaves(&mut fs).len() >= 2, "precondition: a leaf under a root");
    let a = fs.resolve(ROOT_INO, &cps("file-000")).unwrap();
    let was = fs.iget(a).unwrap().atime;
    let free_before = fs.free_blocks();
    fs.now = Time { secs: w(1_900_000_000), nanos: w(0) };
    let mut runs = 0;
    for room in [2, 1] {
        let taken: Vec<i64> = (0..fs.blocks.to_i64()).filter(|&b| !fs.in_use(w(b))).skip(room).collect();
        for &b in &taken {
            fs.used.set(trynum::Word::new(b));
        }
        assert_eq!(fs.free_blocks(), w(room as i64));
        assert!(!fs.changed());
        if room == 2 {
            // Precondition: the access time copies two nodes, so one
            // block lets the first copy through and refuses the second.
            assert_eq!(fs.accessed(a), Ok(()), "room {room}");
            assert_eq!((fs.free_blocks(), fs.iget(a).unwrap().atime), (Word::ZERO, fs.now));
            fs.abort();
        } else {
            let now = fs.now;
            fs.note_read(a, || now);
            assert_eq!(fs.free_blocks(), w(1));
            assert!(!fs.changed());
            assert!(fs.fresh.is_empty() && fs.freed.is_empty());
            assert!(fs.icache.iter().all(Option::is_none) && fs.ecache.iter().all(Option::is_none));
            assert_eq!(fs.iget(a).unwrap().atime, was);
        }
        for &b in &taken {
            fs.used.clear(trynum::Word::new(b));
        }
        runs += 1;
    }
    assert_eq!(runs, 2);
    assert_eq!(fs.free_blocks(), free_before);
    ok(&mut fs);
    // And the next call finds the tree it had.
    assert_eq!(fs.accessed(a), Ok(()));
    fs.commit().unwrap();
    assert_eq!(fs.iget(a).unwrap().atime, fs.now);
    ok(&mut fs);
    ok(&mut remount(&fs));
}

// A reserve-using access time, committed on a full disk, settles with
// the reserve free again, in at most two superblock writes, and is not
// due again (relatime).
#[test]
fn an_access_time_from_the_reserve_commits_and_settles() {
    let (mut fs, _, _) = full();
    let a = fs.resolve(ROOT_INO, &cps("a")).unwrap();
    fs.now = Time { secs: w(1_900_000_000), nanos: w(0) };
    assert!(fs.atime_due(a).unwrap());
    let r = fs.reserve();
    let taken: Vec<i64> = (0..fs.blocks.to_i64()).filter(|&b| !fs.in_use(w(b))).skip(index(r)).collect();
    for &b in &taken {
        fs.used.set(trynum::Word::new(b));
    }
    assert_eq!(fs.free_blocks(), r);
    assert!(fs.create(ROOT_INO, &cps("new"), T_FILE, MODE_FILE).is_err()); // precondition
    fs.abort();
    let seq0 = fs.seq;
    assert_eq!(fs.accessed(a), Ok(()));
    assert!(fs.free_blocks() < r, "took the reserve");
    fs.commit().unwrap();
    let writes = (fs.seq - seq0).to_i64();
    assert!((1..=2).contains(&writes), "writes {writes}");
    assert!(fs.free_blocks() >= r, "free {} reserve {} after commit", fs.free_blocks().to_i64(), r.to_i64());
    assert_eq!(fs.iget(a).unwrap().atime, fs.now);
    assert!(!fs.atime_due(a).unwrap());
    let seq1 = fs.seq;
    assert_eq!(fs.accessed(a), Ok(()));
    fs.commit().unwrap();
    assert_eq!(fs.seq, seq1);
    for &b in &taken {
        fs.used.clear(trynum::Word::new(b));
    }
    ok(&mut fs);
    ok(&mut remount(&fs));
}

/// The fewest free blocks with which `call` succeeds on the committed
/// disk `image`, every other free block taken: the blocks its copies
/// allocate before the commit gives back what it frees, which is what
/// the reserve must cover. The call gets the store as it is after a
/// mount; a refusal at k free is E_NOSPC, and the search stops at 60.
fn peak(image: &[u8], call: &dyn Fn(&mut Fs<MemStore>) -> crate::Result<()>) -> i64 {
    for k in 0..=60 {
        let mut fs = Fs::new(MemStore::from_image(image).unwrap());
        fs.mount().unwrap();
        let taken: Vec<i64> = (0..fs.blocks.to_i64()).filter(|&b| !fs.in_use(w(b))).skip(k as usize).collect();
        for &b in &taken {
            fs.used.set(trynum::Word::new(b));
        }
        assert_eq!(fs.free_blocks(), w(k), "precondition: {k} blocks free");
        match call(&mut fs) {
            Ok(()) => return k,
            Err(E_NOSPC) => {}
            Err(e) => panic!("the call failed with {e:?} at {k} free"),
        }
    }
    panic!("the call needs more than 60 blocks");
}

/// The levels of the tree, its leaves counted as one.
fn depth(fs: &mut Fs<MemStore>) -> i64 {
    let root = fs.root;
    let s = fs.node(root).unwrap();
    node::level(&fs.store, s).to_i64() + 1
}

const DISK: usize = 7000;
const FULL_EXTENTS: i64 = 400;

/// The reserve's sizing, re-runnable: each call that may take the
/// reserve, on a three-level tree, needs no more than RESERVE_BLOCKS
/// free blocks. include/layout.s and docs/decisions cite what it prints.
/// DISK blocks keep the full reserve of 27 (a 27th of the disk is 259)
/// and hold the files below. Two directories of 59-code-point names
/// grow the tree to three levels. Then two files get one-block extents
/// that cannot merge, every other file block written: one in db with
/// 1,000, over two leaves, and one in da with 400. A third, in da, is
/// written block after block so that its extents are full (EXT_MAX
/// blocks: 20 words a record with its key, the fewest words per block
/// and the most per record); it has FULL_EXTENTS of them, over at least
/// 3 leaves. The calls: a rename replacing the 1,000-extent file from
/// the other directory, and one replacing the full-extent file; an
/// unlink of an empty file, of the 400-extent one and of the
/// full-extent one; an rmdir; a truncation of the 1,000-extent file and
/// of the full-extent one; and an access time. A fourth file, in da, is
/// inline at INLINE_MAX trytes, the largest value an item carries, and
/// is unlinked, truncated and replaced by a rename: its value lives in a
/// leaf, so freeing it copies that leaf's path and frees no data block.
/// Run with --nocapture to see the figures.
#[test]
fn every_call_that_frees_space_fits_the_reserve_on_a_three_level_tree() {
    let mut fs = new(DISK);
    assert_eq!(fs.reserve(), RESERVE_BLOCKS, "precondition: the full reserve");
    let da = fs.create(ROOT_INO, &cps("da"), T_DIR, MODE_DIR).unwrap().ino;
    let db = fs.create(ROOT_INO, &cps("db"), T_DIR, MODE_DIR).unwrap().ino;
    fs.create(ROOT_INO, &cps("empty"), T_DIR, MODE_DIR).unwrap();
    fs.commit().unwrap();
    let long = |d: char, i: usize| format!("{d}{:0>58}", i);
    let mut i = 0;
    while depth(&mut fs) < 3 {
        for _ in 0..200 {
            let (dir, d) = if i % 2 == 0 { (da, 'a') } else { (db, 'b') };
            fs.create(dir, &cps(&long(d, i)), T_FILE, MODE_FILE).unwrap();
            i += 1;
        }
        fs.commit().unwrap();
        assert!(i < 60_000, "no third level");
    }
    // The first file of da and the last of db. A hole between each two
    // blocks keeps their extents apart, whichever disk blocks they get.
    let fa_name = long('a', 0);
    let fb_name = long('b', if (i - 1) % 2 == 1 { i - 1 } else { i - 2 });
    let fa = fs.resolve(da, &cps(&fa_name)).unwrap();
    let fb = fs.resolve(db, &cps(&fb_name)).unwrap();
    for k in 0..1000 {
        for (ino, n) in [(fa, 400), (fb, 1000)] {
            if k < n {
                put(&mut fs, ino.to_i64(), 2 * k, &[]).unwrap();
                let mut node = fs.iget(ino).unwrap();
                node.size = w((2 * k + 1) * layout::PAGE);
                fs.iput(&node).unwrap();
            }
        }
        fs.commit().unwrap();
    }
    // The third file, in da: contiguous, so every extent is full (EXT_MAX
    // blocks): 20 words a record, the fewest words per block and the
    // most per record, over 3 leaves.
    let fc_name = long('a', 2);
    let fc = fs.resolve(da, &cps(&fc_name)).unwrap();
    let ext_max = EXT_MAX as i64;
    for k in 0..FULL_EXTENTS * ext_max {
        put(&mut fs, fc.to_i64(), k, &[]).unwrap();
        if k % ext_max == ext_max - 1 {
            let mut node = fs.iget(fc).unwrap();
            node.size = w((k + 1) * layout::PAGE);
            fs.iput(&node).unwrap();
            fs.commit().unwrap();
        }
    }
    // The fourth file, in da: inline at INLINE_MAX trytes, written as
    // the file server writes.
    let fi_name = long('a', 4);
    let fi = fs.resolve(da, &cps(&fi_name)).unwrap();
    let most: Vec<i64> = (0..INLINE_MAX.to_i64()).map(|t| t % 13 - 6).collect();
    write(&mut fs, fi.to_i64(), 0, &most).unwrap();
    fs.commit().unwrap();
    assert_eq!(depth(&mut fs), 3, "precondition: three levels");
    let extents = |fs: &mut Fs<MemStore>, ino: i64| {
        let ls = leaves(fs);
        let records = ls.iter().flat_map(|(_, ks)| ks).filter(|k| k.ino().to_i64() == ino && k.kind() == K_EXTENT).count();
        let spread = ls.iter().filter(|(_, ks)| ks.iter().any(|k| k.ino().to_i64() == ino && k.kind() == K_EXTENT)).count();
        (records, spread)
    };
    let (records, spread) = extents(&mut fs, fb.to_i64());
    assert_eq!(records, 1000, "precondition: one-block extents that did not merge");
    assert!(spread >= 2, "precondition: the extents over more than one leaf ({spread})");
    assert_eq!(extents(&mut fs, fa.to_i64()).0, 400, "precondition: one-block extents that did not merge");
    let (records, spread) = extents(&mut fs, fc.to_i64());
    assert_eq!(records as i64, FULL_EXTENTS, "precondition: full extents that did not split");
    std::println!("the full-extent file: {records} extents over {spread} leaves");
    assert!(spread >= 3, "precondition: the full extents over at least 3 leaves ({spread})");
    let words = inline_of(&mut fs, fi.to_i64()).map(|w| w.len());
    assert_eq!(words, Some(index(INLINE_MAX) / 3), "precondition: the fourth file inline, whole");
    assert_eq!(extents(&mut fs, fi.to_i64()).0, 0, "precondition: the inline file has no extent");
    let image = fs.store.image();
    let mid_a = long('a', (i / 2) & !1);
    let mid_b = long('b', (i / 2) | 1);
    let later = Time { secs: fs.now.secs + w(1), nanos: w(0) };
    let results = [
        ("rename replacing the 1,000-extent file, across directories", peak(&image, &|fs| fs.rename(da, &cps(&mid_a), db, &cps(&fb_name)))),
        ("unlink of an empty file", peak(&image, &|fs| fs.unlink(da, &cps(&mid_a)))),
        ("unlink of the 400-extent file", peak(&image, &|fs| fs.unlink(da, &cps(&fa_name)))),
        ("rmdir", peak(&image, &|fs| fs.rmdir(ROOT_INO, &cps("empty")))),
        ("rename replacing the full-extent file", peak(&image, &|fs| fs.rename(db, &cps(&mid_b), da, &cps(&fc_name)))),
        ("unlink of the full-extent file", peak(&image, &|fs| fs.unlink(da, &cps(&fc_name)))),
        ("truncation of the full-extent file", peak(&image, &|fs| fs.truncate(fc))),
        ("truncation of the 1,000-extent file", peak(&image, &|fs| fs.truncate(fb))),
        ("unlink of the inline file", peak(&image, &|fs| fs.unlink(da, &cps(&fi_name)))),
        ("truncation of the inline file", peak(&image, &|fs| fs.truncate(fi))),
        ("rename replacing the inline file", peak(&image, &|fs| fs.rename(db, &cps(&mid_b), da, &cps(&fi_name)))),
        ("access time", peak(&image, &|fs| {
            fs.now = later;
            fs.accessed(fb)
        })),
    ];
    for (what, blocks) in results {
        std::println!("{what}: {blocks} blocks");
        assert!(blocks <= RESERVE_BLOCKS.to_i64(), "{what} needs {blocks} blocks, more than the reserve");
    }
}
