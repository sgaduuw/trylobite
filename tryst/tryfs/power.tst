// crates/tryfs/src/power.rs: power cuts. A change committed on a disk
// that loses power after its k-th block write, for every k, and the disk
// that leaves mounted again, must hold the state before the change or
// the state after it, and nothing else.
//
// Here are its tests on a disk filled to the reserve and on file data:
// a commit after a refused one, a delete at the reserve cut at every
// write, a torn release superblock, the commit after a release, a delete
// whose commit lands, a cut before a release, and a cut overwrite or move
// of a file's data. The tests that run its script of ops (`OPS`) are in
// power_script.tst and power_torn.tst (power_ops.tst runs the script).
//
// What differs from the Rust:
// - The Rust compares two `State`s, maps of every path to its contents;
//   these walk two mounts side by side (common.tst's `same_state`).
// - A test keeps to a MemStore's four disks (mem.tst): each mount is onto
//   one of two filesystems kept for it (`mount_onto`), and each disk a
//   cut leaves is copied onto the second (`cut_run`), where the Rust
//   makes a store afresh from an image each time.
// - The ops are an enum of the three this file runs, each written out
//   (`apply`); a name the Rust makes with `format!` is made by
//   `numbered`.

use layout::PAGE;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
use layout::T_DIR;
use layout::MODE_DIR;
use layout::SB_WORDS;
use layout::E_IO;
use layout::E_NOSPC;
use check;
use fs::Fs;
use fs::Time;
use inline::Span;
use key::NAME_LEN;
use mem::MemStore;
use node;
use mem::NO_CUT;
use store::Store;
use common::new;
use common::when;
use common::counts_ok;
use common::numbered;
use common::put;
use common::count_extents;
use common::inline_of;
use common::VALUE_WORDS;
use common::contains;
use common::mount_fresh;
use common::same_state;
use common::newest_of;
use common::falls_back;

const DISK_BLOCKS: Word = 60;

// A time after `when`, for a call whose modification time must tell
// whether it reached the disk.
fn later() -> Time {
    Time { secs: 1800000060, nanos: 0 }
}

// A change, committed on its own as the file server commits each call.
#[derive(Copy, Clone)]
enum Op {
    // Unlink /big.
    UnlinkBig,
    // Write the first `n` trytes of file block 1 of `ino` all 2, the rest
    // of the block kept, at `later`, which its modification time
    // records: the Rust's Overwrite("/f", 1, 2, n).
    Overwrite(Word, Word),
    // Write 300 trytes all 2 at position 1,900 of `ino` through
    // write_at, at `later`: the Rust's WriteAt("/f", 1900, 2, 300).
    WriteAt(Word),
}

// Write `n` trytes all `t` at `pos` of file `ino` as a caller does:
// through write_at, no further than a block's end a call, then its size.
// The Rust's inline_tests::write.
fn write(inout fs: Fs[MemStore], ino: Word, pos: Word, t: Tryte, n: Word) -> Result[(), Word] {
    let mut done = 0;
    while done < n {
        let at = pos + done;
        let m = (PAGE - at % PAGE).min(n - done);
        let w = fs.write_at_begin(ino, at, m)?;
        fs.store.fill_trytes(w.slot, w.at, m, t);
        fs.write_at_end(w)?;
        done += m;
    }
    let mut node = fs.iget(ino)?;
    node.size = node.size.max(pos + n);
    fs.iput(node)
}

// Do `op`, uncommitted.
fn apply(inout fs: Fs[MemStore], op: Op) -> Result[(), Word] {
    match op {
        Op::UnlinkBig => fs.unlink(ROOT_INO, "big"),
        Op::Overwrite(ino, n) => {
            fs.now = later();
            put(inout fs, ino, 1, 2, n)?;
            let mut node = fs.iget(ino)?;
            node.mtime = fs.now;
            fs.iput(node)
        }
        Op::WriteAt(ino) => {
            fs.now = later();
            write(inout fs, ino, 1900, 2, 300)?;
            let mut node = fs.iget(ino)?;
            node.mtime = fs.now;
            fs.iput(node)
        }
    }
}

// A filesystem of its own for a test to mount images onto.
fn spare() -> Fs[MemStore] {
    Fs::new(MemStore::new(0))
}

// Mount a copy of `image` onto `fs`'s disk, as another program would:
// the Rust's `mounted`.
fn mount_onto(inout fs: Fs[MemStore], image: MemStore) {
    fs.store.assign(image);
    fs.reset();
    fs.now = when();
    fs.mount().unwrap();
    counts_ok(fs);
}

// The block writes committing `op` on `before` takes, run on `run`.
fn writes_of(inout run: Fs[MemStore], before: MemStore, op: Op) -> Word {
    mount_onto(inout run, before);
    run.store.cut_after(NO_CUT, 0);
    apply(inout run, op).unwrap();
    run.commit().unwrap();
    run.store.writes()
}

// Commit `op` on `before`, on `run`, with power lost after `k` block
// writes, the next writing only its first `torn` words: the commit's
// result; the disk it left is mounted on `view`.
fn cut_run(inout run: Fs[MemStore], before: MemStore, op: Op, k: Word, torn: Word, inout view: Fs[MemStore]) -> Result[(), Word] {
    mount_onto(inout run, before);
    run.store.cut_after(k, torn);
    if apply(inout run, op).is_err() {
        panic("an op failed before its commit, which no cut reaches");
    }
    let result = run.commit();
    counts_ok(run);
    view.store.assign_disk_image(run.store);
    view.reset();
    view.now = when();
    view.mount().unwrap();
    counts_ok(view);
    result
}

// Grow file `ino` a data block a commit at a time until a call says
// E_NOSPC, which is aborted.
fn fill(inout fs: Fs[MemStore], ino: Word) {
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
            assert_eq(e, E_NOSPC); // the fill ended in E_NOSPC
            fs.abort();
            return;
        }
        fs.commit().unwrap();
        n += 1;
    }
}

// A disk of DISK_BLOCKS filled as far as ordinary calls go: /keep of one
// tryte, then /big grown a data block a commit at a time until a call
// said E_NOSPC, that call aborted. Its image.
fn full_image() -> MemStore {
    let mut fs = Fs::new(MemStore::new(DISK_BLOCKS));
    fs.now = when();
    fs.format(DISK_BLOCKS).unwrap();
    let keep = fs.create(ROOT_INO, "keep", T_FILE, MODE_FILE).unwrap().ino;
    write(inout fs, keep, 0, 0, 1).unwrap();
    let mut node = fs.iget(keep).unwrap();
    node.mtime = fs.now;
    node.ctime = fs.now;
    fs.iput(node).unwrap();
    fs.commit().unwrap();
    let big = fs.create(ROOT_INO, "big", T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    fill(inout fs, big);
    fs.store.image()
}

#[test]
fn every_cut_of_a_delete_at_the_reserve_is_before_or_after() {
    // DISK_BLOCKS (60) keeps a reserve of 2. /keep, then /big filled a
    // block a commit until E_NOSPC (the refused call aborted).
    let mut before = Fs::new(full_image()); // asserts the fill ended in E_NOSPC
    let mut after = spare();
    let mut run = spare();
    let mut view = spare();
    mount_onto(inout after, before.store);
    apply(inout after, Op::UnlinkBig).unwrap();
    after.commit().unwrap();
    after.settle().unwrap();
    assert_eq(after.held_count(), 0); // precondition: the release commit ran
    mount_fresh(inout after);
    mount_fresh(inout before);
    assert(!same_state(inout before, inout after)); // the delete changes something
    let w = writes_of(inout run, before.store, Op::UnlinkBig);
    assert(w >= 2); // a node and the superblock
    let mut cuts = 0;
    for k in 0..w + 1 {
        let _ = cut_run(inout run, before.store, Op::UnlinkBig, k, 0, inout view);
        assert(same_state(inout view, inout before) || same_state(inout view, inout after));
        assert(check::check(inout view).is_empty());
        cuts += 1;
    }
    assert_eq(cuts, w + 1);
}

#[test]
fn a_torn_release_superblock_is_after() {
    let mut before = Fs::new(full_image());
    let mut after = spare();
    let mut run = spare();
    let mut view = spare();
    mount_onto(inout after, before.store);
    apply(inout after, Op::UnlinkBig).unwrap();
    after.commit().unwrap();
    mount_fresh(inout after);
    mount_fresh(inout before);
    assert(!same_state(inout after, inout before));
    let w = writes_of(inout run, before.store, Op::UnlinkBig); // the delete's own commit
    for torn in 1..SB_WORDS + 1 {
        mount_onto(inout run, before.store);
        run.store.cut_after(w, torn);
        apply(inout run, Op::UnlinkBig).unwrap();
        assert(run.commit() == Ok(()));
        assert(run.settle() == Err(E_IO));
        view.store.assign_disk_image(run.store);
        mount_fresh(inout view);
        assert(same_state(inout view, inout after));
        let c = check::check(inout view);
        for f in 0..c.n {
            assert(contains(c.text(f).text(), "damaged (its sum"));
        }
    }
}

#[test]
fn the_commit_after_a_release_restores_the_fallback() {
    let mut fs = Fs::new(full_image());
    mount_fresh(inout fs);
    apply(inout fs, Op::UnlinkBig).unwrap();
    fs.commit().unwrap();
    fs.settle().unwrap();
    assert_eq(fs.held_count(), 0);
    let mut after = spare();
    after.store.assign(fs.store);
    mount_fresh(inout after);
    fs.create(ROOT_INO, "next", T_DIR, MODE_DIR).unwrap();
    fs.commit().unwrap();
    let newest = newest_of(fs);
    let mut view = spare();
    // release, then a commit, newest damaged
    falls_back(inout view, fs.store, newest, inout after);
}

// A commit the disk refuses leaves nothing for a later commit to write.
// The file server commits after every call that returns Ok, and lseek
// (SEEK_SET, SEEK_CUR) returns Ok without mounting again first, so a
// refused commit's fresh nodes, re-read from blocks that hold older
// sealed nodes, would be sealed and named by a new superblock.
#[test]
fn a_commit_after_a_refused_one_writes_nothing() {
    let mut made = new(243);
    // History, so that the blocks a new node lands on hold old sealed
    // nodes from earlier commits.
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for i in 0..30 {
        let n = numbered(inout name, "f", i, 2, "");
        let mut node = made.create(ROOT_INO, name[0..n], T_FILE, MODE_FILE).unwrap();
        put(inout made, node.ino, 0, 0, 0).unwrap();
        node.size = PAGE;
        made.iput(node).unwrap();
        made.commit().unwrap();
        if i % 3 == 0 {
            made.unlink(ROOT_INO, name[0..n]).unwrap();
            made.commit().unwrap();
        }
    }
    let before = made.store.image();
    let mut fs = spare();
    mount_onto(inout fs, before);
    fs.store.cut_after(0, 0); // the disk refuses every write from here
    let mut node = fs.create(ROOT_INO, "new", T_FILE, MODE_FILE).unwrap();
    put(inout fs, node.ino, 0, 0, 0).unwrap();
    node.size = PAGE;
    fs.iput(node).unwrap();
    assert(fs.commit() == Err(E_IO));
    let disk = fs.store.disk_image();
    assert(disk.same(before)); // precondition: nothing reached the disk
    // The disk works again, and a call commits with no mount between.
    fs.store.assign(disk);
    // The refused call's changes are not still there to commit.
    assert(!fs.changed());
    counts_ok(fs);
    assert(fs.commit().is_ok());
    // A commit after a refused one did not write the disk.
    assert(fs.store.same(disk));
}

// The same for a refused release: the delete's own commit is on the
// disk, its release superblock is not, and the hold of what it freed
// stays, since the older superblock still names the tree that has it.
// A commit with no mount between writes nothing, and the counts agree.
#[test]
fn a_commit_after_a_refused_release_writes_nothing() {
    let before = full_image();
    let mut fs = spare();
    let w = writes_of(inout fs, before, Op::UnlinkBig);
    mount_onto(inout fs, before);
    let held_before = fs.held_count();
    fs.store.cut_after(w, 0);
    apply(inout fs, Op::UnlinkBig).unwrap();
    assert(fs.commit().is_ok());
    assert(fs.settle() == Err(E_IO));
    // Precondition: the delete's commit held what it freed.
    assert(fs.held_count() > held_before);
    let disk = fs.store.disk_image();
    assert(!disk.same(before)); // precondition: the delete's own commit reached the disk
    fs.store.assign(disk);
    assert(!fs.changed());
    counts_ok(fs);
    assert(fs.commit().is_ok());
    // A commit after a refused release did not write the disk.
    assert(fs.store.same(disk));
}

// A delete's call ends at its own commit: once that lands it answers
// Ok, whatever the disk does next, since the delete happened. The
// release is the next changing call's (`Fs::settle`), before it changes
// anything, so a disk that refuses it fails that call with nothing
// done, and the call after a mount releases.
#[test]
fn a_delete_whose_commit_lands_is_ok_and_the_next_call_releases() {
    let before = full_image();
    let mut fs = spare();
    let mut up = spare();
    let writes = writes_of(inout fs, before, Op::UnlinkBig);
    mount_onto(inout fs, before);
    let seq0 = fs.seq;
    fs.store.cut_after(writes, 0); // every write after the delete's commit is refused
    apply(inout fs, Op::UnlinkBig).unwrap();
    assert(fs.commit().is_ok());
    assert_eq(fs.seq - seq0, 1); // the delete's call wrote its own commit alone
    assert(fs.mounted);
    up.store.assign_disk_image(fs.store);
    let disk = up.store.image();
    mount_onto(inout up, disk);
    assert(up.resolve(ROOT_INO, "big").is_err()); // the delete is on the disk
    // Precondition: a release is due.
    assert(fs.held_count() > 0 && fs.free_blocks() < fs.reserve() + fs.held_count());
    assert(fs.settle() == Err(E_IO));
    assert(!fs.mounted); // the next call mounts again
    assert(!fs.changed());
    up.store.assign_disk_image(fs.store);
    assert(up.store.same(disk)); // the refused release did not write the disk
    // The disk works again: the call after a mount releases.
    mount_onto(inout up, disk);
    // Precondition: due after the mount too.
    assert(up.free_blocks() < up.reserve() + up.held_count());
    assert(up.settle().is_ok());
    assert_eq(up.held_count(), 0);
    assert(up.free_blocks() > up.reserve());
    counts_ok(up);
    assert(check::check(inout up).is_empty());
}

// A cut after a delete's own commit and before its release superblock:
// the delete is on the disk, and the mount holds what it freed, since
// the older superblock still names the tree that has it. So the disk
// can come up with no more than the reserve free, which no settled
// state leaves in memory. It recovers at its first changing call, which
// settles first (`Fs::settle`) and so frees the hold: here an rm of
// another file, then an ordinary write. Each of 40 one-block files of a
// two-level tree, on a disk filled until a write was refused, is the
// deleted one in turn.
#[test]
fn a_cut_before_a_release_comes_up_at_the_reserve_and_recovers() {
    let mut made = new(243); // a reserve of 9: room for 400 names
    let mut victims: [Word; 40] = [0; 40];
    let mut nvictims = 0;
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for i in 0..400 {
        let v = i * 7919 % 400;
        let n = numbered(inout name, "", v, 50, "");
        let mut node = made.create(ROOT_INO, name[0..n], T_FILE, MODE_FILE).unwrap();
        if i % 10 == 0 {
            put(inout made, node.ino, 0, 0, 0).unwrap();
            node.size = PAGE;
            made.iput(node).unwrap();
            victims[nvictims] = v;
            nvictims += 1;
        }
        if i % 50 == 0 {
            made.commit().unwrap();
        }
    }
    let f = made.create(ROOT_INO, "fill", T_FILE, MODE_FILE).unwrap().ino;
    made.commit().unwrap();
    let root = made.root;
    let s = made.node(root).unwrap();
    assert(node::level(made.store, s) >= 1); // precondition: two levels
    fill(inout made, f);
    let before = made.store.image();
    let mut run = spare();
    let mut up = spare();
    let mut released = 0;
    let mut at_reserve = 0;
    let mut other: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for k in 0..nvictims {
        let n = numbered(inout name, "", victims[k], 50, "");
        let victim = name[0..n];
        let m = numbered(inout other, "", victims[(k + 1) % nvictims], 50, "");
        mount_onto(inout run, before);
        run.store.cut_after(NO_CUT, 0);
        let seq = run.seq;
        run.unlink(ROOT_INO, victim).unwrap();
        run.commit().unwrap();
        run.settle().unwrap();
        if run.seq - seq != 2 {
            continue; // no release, so no cut before one
        }
        released += 1;
        let dry = run.store.writes();
        mount_onto(inout run, before);
        run.store.cut_after(dry - 1, 0);
        run.unlink(ROOT_INO, victim).unwrap();
        assert(run.commit().is_ok());
        assert(run.settle() == Err(E_IO));
        up.store.assign_disk_image(run.store);
        up.reset();
        up.now = when();
        up.mount().unwrap();
        counts_ok(up);
        assert(up.resolve(ROOT_INO, victim).is_err()); // the delete is on the disk
        if up.free_blocks() <= up.reserve() {
            at_reserve += 1;
        }
        up.settle().unwrap(); // the first changing call's first step
        assert(up.free_blocks() > up.reserve()); // settling freed the hold
        up.unlink(ROOT_INO, other[0..m]).unwrap();
        up.commit().unwrap();
        up.settle().unwrap(); // the write's call settles first, as every changing call
        assert(up.free_blocks() > up.reserve()); // the rm's hold freed for the write
        let mut again = up.create(ROOT_INO, "again", T_FILE, MODE_FILE).unwrap();
        put(inout up, again.ino, 0, 0, 0).unwrap();
        again.size = PAGE;
        up.iput(again).unwrap();
        up.commit().unwrap();
        counts_ok(up);
        assert(check::check(inout up).is_empty());
    }
    assert_eq(released, nvictims); // precondition: every delete released
    assert(at_reserve > 0); // precondition: some cut came up at the reserve
}

// Copy-on-write for file data: an overwrite of a committed block goes
// to a fresh one, so a cut anywhere in its commit leaves the old block
// under the old tree or the new block under the new, never new data
// under the old inode. Written in place, a cut after the data's write
// and before the superblock's would leave 2s under the old mtime. Both
// ways a write fills a block: a whole one, from nothing, and a part of
// one, which checks the old block against its sum and copies it first
// (write_block's copy_to), so the kept trytes must come through too.
#[test]
fn a_cut_overwrite_is_wholly_old_or_wholly_new() {
    cut_overwrite(PAGE);
    cut_overwrite(100);
}

// File block `fb` of `ino` through read_block, as a reader gets it: a
// cut must not leave a block whose sum is not its data's. Its disk block,
// whose slot in a MemStore it is.
fn block(inout fs: Fs[MemStore], ino: Word, fb: Word) -> Word {
    let s = fs.read_block(ino, fb).unwrap().unwrap();
    let b = fs.bmap(ino, fb).unwrap();
    assert(fs.store.checked(s));
    b
}

// Overwrite the first `n` trytes of the middle block of a committed
// file of 1s with 2s, cut after every write of the commit in turn.
fn cut_overwrite(n: Word) {
    let mut made = Fs::new(MemStore::new(DISK_BLOCKS));
    made.now = when();
    made.format(DISK_BLOCKS).unwrap();
    let f = made.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap().ino;
    for fb in 0..3 {
        put(inout made, f, fb, 1, PAGE).unwrap();
    }
    let mut node = made.iget(f).unwrap();
    node.size = 3 * PAGE;
    made.iput(node).unwrap();
    made.commit().unwrap();
    let before = made.store.image();
    let op = Op::Overwrite(f, n);
    let mut run = spare();
    let mut fs = spare();
    let writes = writes_of(inout run, before, op);
    let mut old = 0;
    let mut new = 0;
    for k in 0..writes + 1 {
        let result = cut_run(inout run, before, op, k, 0, inout fs);
        assert(result.is_ok() == (k == writes));
        assert(check::check(inout fs).is_empty());
        let node = fs.iget(f).unwrap();
        let b0 = block(inout fs, f, 0);
        assert(fs.store.all(b0, 0, PAGE, 1)); // block 0 unchanged
        let b2 = block(inout fs, f, 2);
        assert(fs.store.all(b2, 0, PAGE, 1)); // block 2 unchanged
        let b1 = block(inout fs, f, 1);
        if fs.store.all(b1, 0, PAGE, 1) && node.mtime == when() {
            old += 1;
        } else {
            // Neither wholly old nor wholly new, if not this.
            assert(fs.store.all(b1, 0, n, 2) && fs.store.all(b1, n, PAGE, 1) && node.mtime == later());
            new += 1;
        }
    }
    assert(old == writes && new == 1); // only the whole commit holds the new block
}

// Whether file `ino` reads, through read_at as a caller reads, as `n1`
// trytes `ta` then `n2` trytes `tb`.
fn reads_as(inout fs: Fs[MemStore], ino: Word, n1: Word, ta: Tryte, n2: Word, tb: Tryte) -> bool {
    let size = n1 + n2;
    if fs.iget(ino).unwrap().size != size {
        return false;
    }
    let mut pos = 0;
    while pos < size {
        let n = (PAGE - pos % PAGE).min(size - pos);
        let span = match fs.read_at(ino, pos) {
            Ok(s) => s,
            Err(_) => return false, // a read the cut left E_IO
        };
        for k in 0..n {
            let want = if pos + k < n1 { ta } else { tb };
            let got: Tryte = match span {
                Span::Zeros => 0,
                // A MemStore's slot is its block.
                Span::At(s, i) => fs.store.tryte(s, i + k),
            };
            if got != want {
                return false;
            }
        }
        pos += n;
    }
    true
}

// Moving an inline file to a block is one transaction: a cut anywhere
// in the commit of the write that takes it past INLINE_MAX leaves the
// old inline file under the old tree or the new block under the new,
// never both or neither, and the file reads without E_IO either way.
#[test]
fn a_cut_move_to_a_block_is_wholly_old_or_wholly_new() {
    let mut made = Fs::new(MemStore::new(DISK_BLOCKS));
    made.now = when();
    made.format(DISK_BLOCKS).unwrap();
    let f = made.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap().ino;
    write(inout made, f, 0, 1, 2000).unwrap();
    made.commit().unwrap();
    let mut words: [Word; VALUE_WORDS] = [0; VALUE_WORDS];
    assert(inline_of(inout made, f, inout words) >= 0); // precondition: the file is inline
    let before = made.store.image();
    let op = Op::WriteAt(f);
    let mut run = spare();
    let mut fs = spare();
    let w = writes_of(inout run, before, op);
    let mut old = 0;
    let mut new = 0;
    for k in 0..w + 1 {
        let result = cut_run(inout run, before, op, k, 0, inout fs);
        assert(result.is_ok() == (k == w));
        assert(check::check(inout fs).is_empty());
        let inline = inline_of(inout fs, f, inout words) >= 0;
        let blocks = count_extents(inout fs, f);
        let mtime = fs.iget(f).unwrap().mtime;
        if reads_as(inout fs, f, 2000, 1, 0, 0) && inline && blocks == 0 && mtime == when() {
            old += 1;
        } else {
            // Neither wholly old nor wholly new, if not this.
            assert(reads_as(inout fs, f, 1900, 1, 300, 2) && !inline && blocks == 1 && mtime == later());
            new += 1;
        }
    }
    assert(old == w && new == 1); // only the whole commit holds the moved file
}
