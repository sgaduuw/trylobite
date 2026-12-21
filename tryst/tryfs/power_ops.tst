// crates/tryfs/src/power.rs's script of ops (`OPS`) and what its tests
// run it with: each op committed on a disk that loses power after its
// k-th block write, for every k, and the disk that leaves mounted again.
// A module with no tests in it, since an image runs every test of every
// module it holds: power_script.tst's tests and power_torn.tst's are in
// different images (lib.tst says which).
//
// What differs from the Rust:
// - The Rust makes the script's 25 images first and holds them at once
//   (`images`), but each test reads only the image before an op and the
//   one after it, so here the images roll: a test holds the image before
//   op `i` on a disk of its own, and op `i` committed on a mount of it
//   afresh (`next_image`) makes the next. A test keeps to a MemStore's
//   four disks (mem.tst).
// - The Rust compares two `State`s, maps of every path to its contents;
//   the tests walk two mounts side by side (common.tst's `same_state`).
// - The ops are numbered, as they stand in the Rust's OPS, and written
//   out in `apply`.

use layout::PAGE;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
use layout::T_DIR;
use layout::MODE_DIR;
use layout::INLINE_MAX;
use fs::Fs;
use fs::Time;
use key::NAME_LEN;
use mem::MemStore;
use mem::NO_CUT;
use store::Store;
use common::when;
use common::counts_ok;
use common::numbered;
use common::mount_fresh;

pub const DISK_BLOCKS: Word = 60;
// The ops of the Rust's OPS.
pub const OPS: Word = 24;

// A time after `when`, for a call whose modification time must tell
// whether it reached the disk.
pub fn later() -> Time {
    Time { secs: 1800000060, nanos: 0 }
}

// The Rust's `pattern`'s seed: the length, then each code point.
fn seed(path: [Tryte], n: Word) -> Word {
    let mut h = 7 + n;
    for i in 0..path.len() {
        h = (h * 31 + path[i] as Word) % PAGE;
    }
    h
}

// Op::Put: create or truncate, then `pattern` a block at a time, then the
// size and times.
fn put_file(inout fs: Fs[MemStore], path: [Tryte], n: Word) -> Result[(), Word] {
    let last = fs.walk_path(ROOT_INO, path)?;
    let dir = last.dir;
    let here = fs.iget(dir)?;
    let ino = match fs.lookup(here, path[last.start..last.end])? {
        Some(ino) => {
            fs.truncate(ino)?;
            ino
        }
        None => fs.create(dir, path[last.start..last.end], T_FILE, MODE_FILE)?.ino,
    };
    let h = seed(path, n);
    let mut buf: [Tryte; PAGE] = [0; PAGE];
    let mut k = 0;
    while k * PAGE < n {
        let len = (n - k * PAGE).min(PAGE);
        for j in 0..len {
            let i = k * PAGE + j;
            buf[j] = ((h + i * 7919) % PAGE - PAGE / 2) as Tryte;
        }
        let w = fs.write_at_begin(ino, k * PAGE, len)?;
        fs.store.set_trytes_at(w.slot, w.at, buf[0..len]);
        fs.write_at_end(w)?;
        k += 1;
    }
    let mut node = fs.iget(ino)?;
    node.size = n;
    node.mtime = fs.now;
    node.ctime = fs.now;
    fs.iput(node)
}

// Op::WriteAt: `n` trytes all `t` at `pos` through write_at, at `later`.
fn write_at(inout fs: Fs[MemStore], path: [Tryte], pos: Word, t: Tryte, n: Word) -> Result[(), Word] {
    fs.now = later();
    let ino = fs.resolve(ROOT_INO, path)?;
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
    node.mtime = fs.now;
    fs.iput(node)
}

fn mkdir(inout fs: Fs[MemStore], path: [Tryte]) -> Result[(), Word] {
    let last = fs.walk_path(ROOT_INO, path)?;
    fs.create(last.dir, path[last.start..last.end], T_DIR, MODE_DIR)?;
    Ok(())
}

fn rename(inout fs: Fs[MemStore], src: [Tryte], to: [Tryte]) -> Result[(), Word] {
    let f = fs.walk_path(ROOT_INO, src)?;
    let t = fs.walk_path(ROOT_INO, to)?;
    fs.rename(f.dir, src[f.start..f.end], t.dir, to[t.start..t.end])
}

fn unlink(inout fs: Fs[MemStore], path: [Tryte]) -> Result[(), Word] {
    let last = fs.walk_path(ROOT_INO, path)?;
    fs.unlink(last.dir, path[last.start..last.end])
}

fn rmdir(inout fs: Fs[MemStore], path: [Tryte]) -> Result[(), Word] {
    let last = fs.walk_path(ROOT_INO, path)?;
    fs.rmdir(last.dir, path[last.start..last.end])
}

fn many(inout fs: Fs[MemStore], n: Word) -> Result[(), Word] {
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for i in 0..n {
        let m = numbered(inout name, "m", i, 3, "");
        fs.create(ROOT_INO, name[0..m], T_FILE, MODE_FILE)?;
    }
    Ok(())
}

// Do op `i` of the Rust's OPS, uncommitted.
pub fn apply(inout fs: Fs[MemStore], i: Word) -> Result[(), Word] {
    match i {
        0 => put_file(inout fs, "/a", 1),
        1 => put_file(inout fs, "/s", 100),
        2 => put_file(inout fs, "/t", INLINE_MAX),
        3 => mkdir(inout fs, "/d"),
        4 => put_file(inout fs, "/d/u", 2000),
        5 => put_file(inout fs, "/w", INLINE_MAX),
        6 => write_at(inout fs, "/s", 50, 3, 2500),
        7 => rename(inout fs, "/t", "/d/u"),
        8 => put_file(inout fs, "/d/u", 5),
        9 => write_at(inout fs, "/d/u", 2100, 4, 200),
        10 => put_file(inout fs, "/d/b", 2 * PAGE + 5),
        11 => put_file(inout fs, "/a", 3 * PAGE),
        12 => rename(inout fs, "/d/b", "/c"),
        13 => many(inout fs, 300),
        14 => put_file(inout fs, "/m15x", 10),
        15 => write_at(inout fs, "/m15x", 10, 7, 2177),
        16 => put_file(inout fs, "/m16x", 10),
        17 => write_at(inout fs, "/m16x", 10, 7, 2177),
        18 => put_file(inout fs, "/m17x", 10),
        19 => write_at(inout fs, "/m17x", 10, 7, 2177),
        20 => rename(inout fs, "/a", "/c"),
        21 => unlink(inout fs, "/c"),
        22 => unlink(inout fs, "/d/u"),
        _ => rmdir(inout fs, "/d"),
    }
}

// A filesystem of its own for a test to mount images onto.
pub fn spare() -> Fs[MemStore] {
    Fs::new(MemStore::new(0))
}

// Mount a copy of `image` onto `fs`'s disk, as another program would:
// the Rust's `mounted`.
pub fn mount_onto(inout fs: Fs[MemStore], image: MemStore) {
    fs.store.assign(image);
    fs.reset();
    fs.now = when();
    fs.mount().unwrap();
    counts_ok(fs);
}

// The block writes committing op `i` on `before` takes, run on `run`.
pub fn writes_of(inout run: Fs[MemStore], before: MemStore, i: Word) -> Word {
    mount_onto(inout run, before);
    run.store.cut_after(NO_CUT, 0);
    apply(inout run, i).unwrap();
    run.commit().unwrap();
    run.store.writes()
}

// Commit op `i` on `before`, on `run`, with power lost after `k` block
// writes, the next writing only its first `torn` words: the commit's
// result. The disk it left is `run.store.disk_image()`.
pub fn cut(inout run: Fs[MemStore], before: MemStore, i: Word, k: Word, torn: Word) -> Result[(), Word] {
    mount_onto(inout run, before);
    run.store.cut_after(k, torn);
    if apply(inout run, i).is_err() {
        panic("an op failed before its commit, which no cut reaches");
    }
    let result = run.commit();
    counts_ok(run);
    result
}

// `cut`, and the disk it left mounted on `view`: the Rust's `cut_run`,
// then `mounted`.
pub fn cut_run(inout run: Fs[MemStore], before: MemStore, i: Word, k: Word, torn: Word, inout view: Fs[MemStore]) -> Result[(), Word] {
    let result = cut(inout run, before, i, k, torn);
    view.store.assign_disk_image(run.store);
    mount_fresh(inout view);
    result
}

// The ops before op `i`, each committed, in one mount of the formatted
// disk on `fs`, as the file server runs them: what one commit leaves in
// the store and the Fs is what the next one starts from. The Rust's
// `one_mount`.
pub fn one_mount(inout fs: Fs[MemStore], i: Word) {
    fs.store.renew(DISK_BLOCKS);
    fs.reset();
    fs.now = when();
    fs.format(DISK_BLOCKS).unwrap();
    mount_fresh(inout fs);
    for j in 0..i {
        apply(inout fs, j).unwrap();
        fs.commit().unwrap();
    }
}

// Make `cur`'s disk the image after op `i`: the op on a mount afresh of
// the image before it, committed, as the Rust's `images` makes each.
pub fn next_image(inout cur: Fs[MemStore], i: Word) {
    cur.reset();
    cur.now = when();
    cur.mount().unwrap();
    counts_ok(cur);
    apply(inout cur, i).unwrap();
    cur.commit().unwrap();
}

// The op after op `i`, or the first after the last: the Rust's
// `OPS.get(i + 1).unwrap_or(&OPS[0])`.
pub fn after(i: Word) -> Word {
    if i + 1 < OPS { i + 1 } else { 0 }
}

