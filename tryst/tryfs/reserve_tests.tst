// crates/tryfs/src/reserve_tests.rs: the reserve, the blocks only a call
// that frees space (or moves an access time) may take, so that a full
// disk can still be emptied.
//
// What differs from the Rust:
// - with_reserve runs a closure, which Tryst has not yet (stage 3); its
//   test opens the reserve (Fs::open_reserve) and puts it back around
//   the call, as with_reserve does.
// - A clock is a struct implementing ops::Clock, for the Rust's closure.
// - Lists the Rust collects (blocks taken, leaves and their keys) are
//   fixed arrays and counts; a name the Rust makes with `format!` is
//   made by `numbered`.
// - every_call_that_frees_space_fits_the_reserve_on_a_three_level_tree
//   is not carried: its 7,000-block disk is past what a MemStore holds
//   (mem.tst), and it mounts copies of it hundreds of times. It is the
//   reserve's sizing, which the Rust test still runs.

use layout::PAGE;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::T_DIR;
use layout::MODE_FILE;
use layout::MODE_DIR;
use layout::MODE_SETUID;
use layout::MODE_SETGID;
use layout::FS_SUPERS;
use layout::FS_MAX_BLOCKS;
use layout::K_DIRENT;
use layout::CH_BLOCK;
use layout::N_SUM;
use layout::E_IO;
use layout::E_NOENT;
use layout::E_NOSPC;
use fs::Fs;
use fs::Time;
use fs::CACHED;
use key::Key;
use key::NAME_LEN;
use mem::MemStore;
use node;
use ops::Clock;
use store::Store;
use common::new;
use common::ok;
use common::remount;
use common::err_of;
use common::same;
use common::numbered;
use common::put;

#[test]
fn the_reserve_is_a_share_of_the_disk_up_to_reserve_blocks() {
    // Only the count matters: a 19,683-block disk would not fit.
    let mut fs = Fs::new(MemStore::new(3));
    let cases = [
        (3, 0),
        (26, 0),
        (27, 1),
        (150, 5),
        (243, 9),
        (728, 26),
        (729, 27),
        (FS_MAX_BLOCKS, 27),
    ];
    for i in 0..8 {
        let (blocks, want) = cases[i];
        fs.blocks = blocks;
        assert_eq(fs.reserve(), want);
    }
}

// Write data blocks into file `ino` from block 0, each a call of its
// own (a write of the block, then iput of the new size) and committed,
// until one fails, which is aborted: its error, the blocks free when it
// failed (counted before the abort gives back what the call took) and
// how many blocks were written.
fn fill(inout fs: Fs[MemStore], ino: Word) -> (Word, Word, Word) {
    let mut n = 0;
    loop {
        let wrote: Result[(), Word] = match put(inout fs, ino, n, 0, 0) {
            Err(e) => Err(e),
            Ok(_) => match fs.iget(ino) {
                Err(e) => Err(e),
                Ok(node) => {
                    let mut node = node;
                    node.size = (n + 1) * PAGE;
                    fs.iput(node)
                }
            },
        };
        if let Err(e) = wrote {
            let free = fs.free_blocks();
            fs.abort();
            return (e, free, n);
        }
        fs.commit().unwrap();
        n += 1;
    }
}

// A 243-block disk filled as far as ordinary calls go: `a` and `y` of
// one data block each, a directory `d`, an empty file `x`, and `fill`
// written until a call said E_NOSPC. The filesystem, `fill`'s inode and
// its blocks.
fn full() -> (Fs[MemStore], Word, Word) {
    let mut fs = new(243);
    // a and y of one data block each, a directory d and an empty file x.
    let kinds = [(T_FILE, MODE_FILE, 1), (T_DIR, MODE_DIR, 0), (T_FILE, MODE_FILE, 0), (T_FILE, MODE_FILE, 1)];
    let names = "adxy";
    for i in 0..4 {
        let (typ, mode, blocks) = kinds[i];
        let mut node = fs.create(ROOT_INO, names[i..i + 1], typ, mode).unwrap();
        if blocks == 1 {
            put(inout fs, node.ino, 0, 0, 0).unwrap();
            node.size = PAGE;
            fs.iput(node).unwrap();
        }
    }
    let f = fs.create(ROOT_INO, "fill", T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let (e, _, n) = fill(inout fs, f);
    assert_eq(e, E_NOSPC);
    (fs, f, n)
}

#[test]
fn ordinary_writes_stop_at_the_reserve() {
    let mut fs = new(243);
    assert_eq(fs.reserve(), 9);
    let f = fs.create(ROOT_INO, "fill", T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let (e, free, n) = fill(inout fs, f);
    assert_eq(e, E_NOSPC);
    // Allocations take one block at a time and each refuses once only
    // the reserve is free, so the refusal finds exactly the reserve.
    assert_eq(free, 9);
    assert(n > 200);
    ok(inout fs);
}

#[test]
fn a_disk_too_small_for_a_reserve_fills_to_its_last_block() {
    let mut fs = new(26);
    assert_eq(fs.reserve(), 0);
    let f = fs.create(ROOT_INO, "fill", T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let (e, free, _) = fill(inout fs, f);
    assert(e == E_NOSPC && free == 0);
}

#[test]
fn a_full_disk_keeps_its_reserve_and_its_files() {
    let (got, f, n) = full();
    let mut fs = got;
    // The abort gave back what the refused call took, and the commit
    // before it left at least the reserve free.
    assert(fs.free_blocks() >= fs.reserve());
    assert_eq(fs.iget(f).unwrap().size, n * PAGE);
    ok(inout fs);
}

// Allocate ordinary blocks within the current transaction until one is
// refused, so that exactly the reserve is free. A full disk settles with
// the reserve plus the old path the last commit freed, so a call that
// copies no more nodes than that would never reach the reserve; after
// this, any copy must come from it. The caller aborts, never commits.
fn squeeze(inout fs: Fs[MemStore]) {
    while fs.alloc(0).is_ok() {}
    assert_eq(fs.free_blocks(), fs.reserve());
}

// Call `call` of calls_that_free_space_may_take_the_reserve's four.
fn free_space(inout fs: Fs[MemStore], call: Word, y: Word) -> Result[(), Word] {
    match call {
        0 => fs.unlink(ROOT_INO, "a"),
        1 => fs.rmdir(ROOT_INO, "d"),
        2 => fs.truncate(y),
        _ => fs.rename(ROOT_INO, "x", ROOT_INO, "y"),
    }
}

#[test]
fn calls_that_free_space_may_take_the_reserve() {
    let mut done = 0;
    // An unlink, an rmdir, a truncation and a rename over a file.
    for call in 0..4 {
        let (got, _, _) = full();
        let mut fs = got;
        let y = fs.resolve(ROOT_INO, "y").unwrap();
        squeeze(inout fs);
        // Precondition: no ordinary call can have a block.
        assert_eq(err_of(fs.create(ROOT_INO, "new", T_FILE, MODE_FILE)), E_NOSPC);
        assert_eq(err_of(free_space(inout fs, call, y)), 0);
        assert(fs.free_blocks() < fs.reserve()); // it took from the reserve
        fs.abort();
        // And on the disk as it was, committed and whole.
        assert_eq(err_of(free_space(inout fs, call, y)), 0);
        fs.commit().unwrap();
        ok(inout fs);
        done += 1;
    }
    assert_eq(done, 4);
}

#[test]
fn a_rename_that_replaces_nothing_is_ordinary() {
    let (got, _, _) = full();
    let mut fs = got;
    squeeze(inout fs);
    assert_eq(err_of(fs.rename(ROOT_INO, "x", ROOT_INO, "z")), E_NOSPC);
}

#[test]
fn a_truncation_does_not_lend_the_reserve_to_the_data_after_it() {
    // The host's put: truncate, then write, in one transaction.
    let (got, _, _) = full();
    let mut fs = got;
    let a = fs.resolve(ROOT_INO, "a").unwrap();
    squeeze(inout fs);
    assert_eq(err_of(fs.truncate(a)), 0);
    assert_eq(err_of(put(inout fs, a, 0, 0, 0)), E_NOSPC);
}

// `mode` without permission bit `bit` (a power of two): the Rust's
// `mode & !bit`.
fn without(mode: Word, bit: Word) -> Word {
    if (mode / bit) % 2 == 1 { mode - bit } else { mode }
}

#[test]
fn clearing_setuid_after_a_truncation_needs_no_block() {
    // The server's open with O_TRUNC by anyone but root: the inode's
    // leaf is already this call's copy, so its put is in place.
    let (got, _, _) = full();
    let mut fs = got;
    let y = fs.resolve(ROOT_INO, "y").unwrap();
    squeeze(inout fs);
    fs.truncate(y).unwrap();
    let mut node = fs.iget(y).unwrap();
    node.mode = without(without(node.mode, MODE_SETUID), MODE_SETGID);
    assert_eq(err_of(fs.iput(node)), 0);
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
    assert_eq(r, 9);
    fs.commit().unwrap();
    assert(fs.free_blocks() > r);
    let mut taken = 0;
    while fs.alloc(0).is_ok() {
        taken += 1;
    }
    assert(taken > 200);
    assert_eq(fs.free_blocks(), r); // alloc
    assert_eq(err_of(fs.alloc(0)), E_NOSPC);
    fs.abort();
    while fs.alloc_node().is_ok() {}
    assert_eq(fs.free_blocks(), r); // alloc_node
    assert_eq(err_of(fs.alloc_node()), E_NOSPC);
    fs.abort();
    for b in FS_SUPERS..fs.blocks {
        fs.alloc_at(b);
    }
    assert_eq(fs.free_blocks(), r); // alloc_at
    fs.abort();
    ok(inout fs);
}

#[test]
fn one_long_write_stops_at_the_reserve() {
    let mut fs = new(243);
    let f = fs.create(ROOT_INO, "big", T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let mut n = 0;
    let mut e = 0;
    while e == 0 {
        match put(inout fs, f, n, 0, 0) {
            Ok(_) => n += 1,
            Err(x) => e = x,
        }
    }
    assert(e == E_NOSPC && fs.free_blocks() == fs.reserve());
    fs.abort();
    ok(inout fs);
}

// Room for the blocks of the largest disk here.
const TAKEN: Word = 729;

// Take every free block but `free` by hand, in `used` alone: no call
// made them, so the commit neither writes nor frees them. The blocks
// taken, into `taken`, for the caller to give back before the checker
// looks: how many.
fn leave_free(inout fs: Fs[MemStore], free: Word, inout taken: [Word; TAKEN]) -> Word {
    let mut n = 0;
    let mut skipped = 0;
    for b in 0..fs.blocks {
        if !fs.in_use(b) {
            if skipped < free {
                skipped += 1;
            } else {
                taken[n] = b;
                n += 1;
            }
        }
    }
    for i in 0..n {
        fs.used.set(taken[i]);
    }
    assert_eq(fs.free_blocks(), free); // precondition
    n
}

// Give back the `n` blocks leave_free took.
fn give_back(inout fs: Fs[MemStore], taken: [Word; TAKEN], n: Word) {
    for i in 0..n {
        fs.used.clear(taken[i]);
    }
}

#[test]
fn statfs_free_is_zero_exactly_when_an_ordinary_allocation_is_refused() {
    // statfs (servers/fsd) reports what an ordinary call can have as
    // the free blocks less the reserve, floored at 0; a program that
    // reads 0 there and so does not write must be one the server would
    // refuse, and one that reads more must be let through. Each of the
    // three allocators, at the reserve and one block either side.
    let mut fs = new(243);
    let r = fs.reserve();
    assert_eq(r, 9);
    let mut runs = 0;
    let mut taken: [Word; TAKEN] = [0; TAKEN];
    for free in r - 1..r + 2 {
        let n = leave_free(inout fs, free, inout taken);
        let none = (fs.free_blocks() - fs.reserve()).max(0) == 0;
        let mut at = -1;
        for b in 0..fs.blocks {
            if at < 0 && !fs.in_use(b) {
                at = b;
            }
        }
        let alloc = fs.alloc(0).is_err();
        fs.abort();
        let alloc_node = fs.alloc_node().is_err();
        fs.abort();
        let alloc_at = !fs.alloc_at(at);
        fs.abort();
        assert(alloc == none && alloc_node == none && alloc_at == none);
        assert(none == (free <= r)); // and the boundary is where it should be
        give_back(inout fs, taken, n);
        runs += 1;
    }
    assert_eq(runs, 3);
    ok(inout fs);
}

// Unlink a file of 20 data blocks, then commit with the free blocks
// set by hand so that, as the release check sees them (the blocks the
// last commit held given back, those this one freed held), exactly
// `beyond` more than the reserve plus the held ones are free. What is
// held after the commit, how many superblocks it wrote, and how many
// blocks the unlink's commit holds.
fn release_at(beyond: Word) -> (Word, Word, Word) {
    let mut fs = new(243);
    let mut big = fs.create(ROOT_INO, "big", T_FILE, MODE_FILE).unwrap();
    for n in 0..20 {
        put(inout fs, big.ino, n, 0, 0).unwrap();
    }
    big.size = 20 * PAGE;
    fs.iput(big).unwrap();
    fs.commit().unwrap();
    fs.unlink(ROOT_INO, "big").unwrap();
    let held = fs.freed.count(fs.blocks); // what the commit will hold
    assert(held > 20); // the data and the old path
    let free_now = fs.reserve() + held + beyond - fs.held_count();
    let mut taken: [Word; TAKEN] = [0; TAKEN];
    let n = leave_free(inout fs, free_now, inout taken);
    let seq0 = fs.seq;
    fs.commit().unwrap();
    fs.settle().unwrap(); // the next changing call's first step
    let out = (fs.held_count(), fs.seq - seq0, held);
    give_back(inout fs, taken, n);
    ok(inout fs);
    let mut again = remount(fs);
    ok(inout again);
    out
}

#[test]
fn the_release_fires_only_when_held_exceeds_free_beyond_the_reserve() {
    // Held equal to what is free beyond the reserve: no release, the
    // fallback kept. One more held than that: the release commit.
    let (after, writes, held) = release_at(0);
    assert(after == held && writes == 1); // held == free - reserve released
    let (after, writes, _) = release_at(-1);
    assert(after == 0 && writes == 2); // held == free - reserve + 1 did not release
}

// Leaves and keys held.
const LEAVES_MAX: Word = 81;
const LEAF_KEYS: Word = 4000;

// Every leaf of the tree, left to right: its block and its keys, leaf
// `i`'s keys `keys[first[i]..first[i + 1]]`. The Rust's Vec of a block
// and a Vec of keys each.
struct Leaves {
    n: Word,
    block: [Word; LEAVES_MAX],
    first: [Word; LEAVES_MAX + 1],
    keys: [Key; LEAF_KEYS],
}

impl Leaves {
    fn new() -> Leaves {
        Leaves { n: 0, block: [0; LEAVES_MAX], first: [0; LEAVES_MAX + 1], keys: [Key::empty(); LEAF_KEYS] }
    }

    // Leaf `i`'s keys.
    fn of(self, i: Word) -> [Key] from self {
        self.keys[self.first[i]..self.first[i + 1]]
    }
}

fn leaves(inout fs: Fs[MemStore], inout out: Leaves) {
    out.n = 0;
    out.first[0] = 0;
    let root = fs.root;
    walk(inout fs, root, inout out);
}

// Children an inner node can have.
const KIDS: Word = 400;

fn walk(inout fs: Fs[MemStore], b: Word, inout out: Leaves) {
    let s = fs.node(b).unwrap();
    let level = node::level(fs.store, s);
    let end = node::end(fs.store, s);
    let mut pos = node::ITEMS;
    let mut kids: [Word; KIDS] = [0; KIDS];
    let mut nkids = 0;
    let mut nkeys = out.first[out.n];
    while pos < end {
        if level == 0 {
            out.keys[nkeys] = node::key(fs.store, s, pos);
            nkeys += 1;
        } else {
            kids[nkids] = node::value(fs.store, s, pos, CH_BLOCK);
            nkids += 1;
        }
        pos += node::size(fs.store, s, pos);
    }
    if level == 0 {
        out.block[out.n] = b;
        out.n += 1;
        out.first[out.n] = nkeys;
    } else {
        for i in 0..nkids {
            walk(inout fs, kids[i], inout out);
        }
    }
}

// A 51-code-point name that sorts as its number does, into `out`: how
// many code points.
fn nm(inout out: [Tryte; NAME_LEN], i: Word) -> Word {
    numbered(inout out, "n", i, 50, "")
}

// The number in a root entry's key that `nm` made, or None.
fn root_numeric(k: Key) -> Option[Word] {
    if k.ino() != ROOT_INO || k.kind() != K_DIRENT {
        return None;
    }
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    let n = k.name(inout name);
    if n < 2 || name[0] != 'n' {
        return None;
    }
    let mut x = 0;
    for i in 1..n {
        let d = name[i] as Word - '0' as Word;
        if d < 0 || d > 9 {
            return None;
        }
        x = 10 * x + d;
    }
    Some(x)
}

// How many leaves hold a root directory entry.
fn dirent_leaves(ls: Leaves) -> Word {
    let mut n = 0;
    for i in 0..ls.n {
        let ks = ls.of(i);
        let mut any = false;
        for j in 0..ks.len() {
            if ks[j].ino() == ROOT_INO && ks[j].kind() == K_DIRENT {
                any = true;
            }
        }
        if any {
            n += 1;
        }
    }
    n
}

// The `nm` number each leaf starts with, for the leaves that start with
// one, into `out`: how many.
fn starts(ls: Leaves, inout out: [Word; LEAVES_MAX]) -> Word {
    let mut n = 0;
    for i in 0..ls.n {
        if let Some(x) = root_numeric(ls.keys[ls.first[i]]) {
            out[n] = x;
            n += 1;
        }
    }
    n
}

// Whether leaf `i` of `ls` holds the root entry `nm` made of `f`.
fn holds(ls: Leaves, i: Word, f: Word) -> bool {
    let ks = ls.of(i);
    for j in 0..ks.len() {
        if root_numeric(ks[j]) == Some(f) {
            return true;
        }
    }
    false
}

// A tree with root entry `to` alone in its leaf L, and the leaf before
// it full (`fill`) or with room: the filesystem and the number `to` is
// `nm` of.
fn shaped(fill: bool) -> (Fs[MemStore], Word) {
    let mut fs = new(729);
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    fs.create(ROOT_INO, "x", T_FILE, MODE_FILE).unwrap();
    for i in 1..1201 {
        let n = nm(inout name, i * 1000);
        fs.create(ROOT_INO, name[0..n], T_FILE, MODE_FILE).unwrap();
        if i % 50 == 0 {
            fs.commit().unwrap();
        }
    }
    fs.commit().unwrap();
    let mut ls = Leaves::new();
    leaves(inout fs, inout ls);
    let lp = ls.of(1);
    let lp_last = root_numeric(lp[lp.len() - 1]).unwrap();
    let l = ls.of(2);
    let l_first = root_numeric(l[0]).unwrap();
    let mut l_rest: [Word; LEAF_KEYS] = [0; LEAF_KEYS];
    let nrest = l.len() - 1;
    for j in 1..l.len() {
        l_rest[j - 1] = root_numeric(l[j]).unwrap();
    }
    let n = nm(inout name, l_first);
    let to_key = Key::dirent(ROOT_INO, name[0..n]);
    if fill {
        let mut f = lp_last + 1;
        let mut ls2 = Leaves::new();
        loop {
            leaves(inout fs, inout ls);
            let s = fs.node(ls.block[1]).unwrap();
            if !node::fits(fs.store, s, to_key, 2) {
                break;
            }
            assert(f < l_first);
            let n = nm(inout name, f);
            fs.create(ROOT_INO, name[0..n], T_FILE, MODE_FILE).unwrap();
            fs.commit().unwrap();
            leaves(inout fs, inout ls2);
            assert_eq(dirent_leaves(ls2), dirent_leaves(ls)); // a filler split L'
            assert(holds(ls2, 1, f)); // the filler is in L'
            f += 1;
        }
    }
    for j in 0..nrest {
        let n = nm(inout name, l_rest[j]);
        fs.unlink(ROOT_INO, name[0..n]).unwrap();
    }
    fs.commit().unwrap();
    leaves(inout fs, inout ls);
    let l = ls.of(2);
    assert_eq(l.len(), 1);
    assert(root_numeric(l[0]) == Some(l_first));
    let s = fs.node(ls.block[1]).unwrap();
    assert(node::fits(fs.store, s, to_key, 2) == !fill);
    ok(inout fs);
    (fs, l_first)
}

#[test]
fn a_replacing_rename_never_splits_a_leaf() {
    let mut runs = 0;
    let fills = [false, true];
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    let mut ls = Leaves::new();
    for r in 0..2 {
        let (got, to) = shaped(fills[r]);
        let mut fs = got;
        let mut before: [Word; LEAVES_MAX] = [0; LEAVES_MAX];
        leaves(inout fs, inout ls);
        let nbefore = starts(ls, inout before);
        let n = nm(inout name, to);
        fs.rename(ROOT_INO, "x", ROOT_INO, name[0..n]).unwrap();
        let mut after: [Word; LEAVES_MAX] = [0; LEAVES_MAX];
        leaves(inout fs, inout ls);
        let nafter = starts(ls, inout after);
        fs.commit().unwrap();
        ok(inout fs);
        // No leaf starts where none did: a replacing rename split none.
        for i in 0..nafter {
            let mut was = false;
            for j in 0..nbefore {
                if before[j] == after[i] {
                    was = true;
                }
            }
            assert(was);
        }
        runs += 1;
    }
    assert_eq(runs, 2);
}

#[test]
fn the_reserve_nests_and_closes_after_an_error() {
    let mut fs = new(243);
    fs.create(ROOT_INO, "a", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert_eq(err_of(fs.unlink(ROOT_INO, "missing")), E_NOENT);
    assert(!fs.reserve_open);
    // with_reserve, written out: the reserve opened around the call.
    let was = fs.open_reserve();
    let r = fs.unlink(ROOT_INO, "a");
    // An inner freeing call must not close the outer reserve.
    assert(fs.reserve_open);
    fs.reserve_open = was;
    assert_eq(err_of(r), 0);
    assert(!fs.reserve_open);
}

#[test]
fn a_delete_at_the_reserve_gives_its_blocks_back_at_once() {
    let (got, _, n) = full();
    let mut fs = got;
    let free = fs.free_blocks();
    let held = fs.held_count();
    fs.unlink(ROOT_INO, "fill").unwrap();
    fs.commit().unwrap();
    fs.settle().unwrap(); // the next call's first step
    // One leaf, the root, is copied and the old one freed: no net
    // node. So what comes free is what was held and fill's data.
    assert_eq(fs.held_count(), 0);
    assert_eq(fs.free_blocks(), free + held + n);
    // And the next ordinary call has room.
    let mut g = fs.create(ROOT_INO, "again", T_FILE, MODE_FILE).unwrap();
    put(inout fs, g.ino, 0, 0, 0).unwrap();
    g.size = PAGE;
    fs.iput(g).unwrap();
    fs.commit().unwrap();
    ok(inout fs);
    let mut again = remount(fs);
    ok(inout again);
}

// The time the access time tests read at, later than every change.
fn later() -> Time {
    Time { secs: 1900000000, nanos: 0 }
}

// A clock at one time: the Rust's `|| now`.
struct Fixed {
    t: Time,
}

impl Clock for Fixed {
    fn now(inout self) -> Time {
        self.t
    }
}

#[test]
fn an_access_time_takes_the_reserve() {
    let (got, _, _) = full();
    let mut fs = got;
    let a = fs.resolve(ROOT_INO, "a").unwrap();
    fs.now = later();
    assert(fs.atime_due(a).unwrap()); // precondition
    squeeze(inout fs);
    assert_eq(err_of(fs.accessed(a)), 0);
    assert(fs.free_blocks() < fs.reserve()); // it copied from the reserve
    assert(fs.iget(a).unwrap().atime == fs.now); // not skipped
}

#[test]
fn an_access_time_with_no_block_at_all_is_skipped() {
    let mut fs = new(20);
    let a = fs.create(ROOT_INO, "a", T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let was = fs.iget(a).unwrap().atime;
    // Every block in use, the reserve and all: what no call can relieve.
    for b in 0..fs.blocks {
        fs.used.set(b);
    }
    assert_eq(fs.free_blocks(), 0);
    let now = later();
    fs.now = now;
    assert(fs.atime_due(a).unwrap());
    assert_eq(err_of(fs.accessed(a)), E_NOSPC); // precondition
    fs.abort();
    let seq0 = fs.seq;
    let mut clock = Fixed { t: now };
    fs.note_read(a, inout clock);
    assert(!fs.changed());
    assert_eq(fs.seq, seq0);
    assert(fs.iget(a).unwrap().atime == was);
}

#[test]
fn an_access_time_that_meets_a_damaged_node_still_fails() {
    let mut fs = new(20);
    let a = fs.create(ROOT_INO, "a", T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let dir = fs.iget(ROOT_INO).unwrap(); // cached by the create
    fs.iget(a).unwrap(); // cached, so the due check reads no node
    let root = fs.root;
    let s = fs.store.load(root).unwrap();
    fs.store.set_word(s, N_SUM, 1); // the root no longer matches RT_SUM
    // Precondition: a walk through the root now fails.
    assert_eq(err_of(fs.lookup(dir, "zz")), E_IO);
    fs.now = later();
    assert(fs.atime_due(a).unwrap()); // from the cache
    assert_eq(err_of(fs.accessed(a)), E_IO);
}

// Two leaves under a root, reserve 0: 400 files as supers_tests'
// tall(), on 26 blocks, committed. file-000's inode is in the first
// leaf, file-399's in the last.
fn two_leaves() -> Fs[MemStore] {
    let mut fs = new(26);
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for i in 0..400 {
        let n = numbered(inout name, "file-", i, 3, "");
        fs.create(ROOT_INO, name[0..n], T_FILE, MODE_FILE).unwrap();
    }
    fs.commit().unwrap();
    fs
}

#[test]
fn an_access_time_after_other_changes_passes_e_nospc_on() {
    let mut fs = two_leaves();
    let a = fs.resolve(ROOT_INO, "file-000").unwrap();
    let z = fs.resolve(ROOT_INO, "file-399").unwrap();
    // The other change copies only the last leaf and the root.
    let mut other = fs.iget(z).unwrap();
    other.mode = 384; // 0o600
    fs.iput(other).unwrap();
    for b in 0..fs.blocks {
        fs.used.set(b);
    }
    fs.now = later();
    assert_eq(err_of(fs.accessed(a)), E_NOSPC);
    assert(fs.changed()); // the other change was not thrown away
}

#[test]
fn a_skipped_access_time_leaves_nothing_behind() {
    // The skip after a partial copy: the leaf copied, then no block for
    // the root. Every block but `room` is taken here by hand, and given
    // back before the checker looks.
    let mut fs = two_leaves();
    let mut ls = Leaves::new();
    leaves(inout fs, inout ls);
    assert(ls.n >= 2); // precondition: a leaf under a root
    let a = fs.resolve(ROOT_INO, "file-000").unwrap();
    let was = fs.iget(a).unwrap().atime;
    let free_before = fs.free_blocks();
    fs.now = later();
    let mut runs = 0;
    let mut taken: [Word; TAKEN] = [0; TAKEN];
    for r in 0..2 {
        let room = 2 - r;
        let n = leave_free(inout fs, room, inout taken);
        assert(!fs.changed());
        if room == 2 {
            // Precondition: the access time copies two nodes, so one
            // block lets the first copy through and refuses the second.
            assert_eq(err_of(fs.accessed(a)), 0);
            assert_eq(fs.free_blocks(), 0);
            assert(fs.iget(a).unwrap().atime == fs.now);
            fs.abort();
        } else {
            let mut clock = Fixed { t: fs.now };
            fs.note_read(a, inout clock);
            assert_eq(fs.free_blocks(), 1);
            assert(!fs.changed());
            assert(fs.fresh.is_empty() && fs.freed.is_empty());
            for i in 0..CACHED {
                assert(fs.icache[i].is_none() && fs.ecache[i].is_none());
            }
            assert(fs.iget(a).unwrap().atime == was);
        }
        give_back(inout fs, taken, n);
        runs += 1;
    }
    assert_eq(runs, 2);
    assert_eq(fs.free_blocks(), free_before);
    ok(inout fs);
    // And the next call finds the tree it had.
    assert_eq(err_of(fs.accessed(a)), 0);
    fs.commit().unwrap();
    assert(fs.iget(a).unwrap().atime == fs.now);
    ok(inout fs);
    let mut again = remount(fs);
    ok(inout again);
}

// A reserve-using access time, committed on a full disk, settles with
// the reserve free again, in at most two superblock writes, and is not
// due again (relatime).
#[test]
fn an_access_time_from_the_reserve_commits_and_settles() {
    let (got, _, _) = full();
    let mut fs = got;
    let a = fs.resolve(ROOT_INO, "a").unwrap();
    fs.now = later();
    assert(fs.atime_due(a).unwrap());
    let r = fs.reserve();
    let mut taken: [Word; TAKEN] = [0; TAKEN];
    let n = leave_free(inout fs, r, inout taken);
    assert(fs.create(ROOT_INO, "new", T_FILE, MODE_FILE).is_err()); // precondition
    fs.abort();
    let seq0 = fs.seq;
    assert_eq(err_of(fs.accessed(a)), 0);
    assert(fs.free_blocks() < r); // it took the reserve
    fs.commit().unwrap();
    let writes = fs.seq - seq0;
    assert(writes >= 1 && writes <= 2);
    assert(fs.free_blocks() >= r); // the reserve free after the commit
    assert(fs.iget(a).unwrap().atime == fs.now);
    assert(!fs.atime_due(a).unwrap());
    let seq1 = fs.seq;
    assert_eq(err_of(fs.accessed(a)), 0);
    fs.commit().unwrap();
    assert_eq(fs.seq, seq1);
    give_back(inout fs, taken, n);
    ok(inout fs);
    let mut again = remount(fs);
    ok(inout again);
}
