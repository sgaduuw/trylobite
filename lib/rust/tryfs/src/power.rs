//! Power cuts: each op of a short script committed on a disk that loses
//! power after its k-th block write, for every k, and the image that
//! leaves mounted again. It must hold the state before the op or the
//! state after it, and nothing else.

use std::collections::BTreeMap;
use std::string::String;
use std::vec::Vec;

use crate::check::check;
use crate::fs::{Fs, Time};
use crate::layout::*;
use crate::mem::MemStore;
use crate::tests::{cps, names};
use crate::Result;

/// A change, committed on its own as the file server commits each call.
#[derive(Debug)]
pub(crate) enum Op {
    /// Make or replace a file of that many trytes of [`pattern`].
    Put(&'static str, usize),
    Mkdir(&'static str),
    Rename(&'static str, &'static str),
    Unlink(&'static str),
    Rmdir(&'static str),
    /// Make that many empty files `/m000`... in one commit: enough to
    /// split leaves and grow an inner node.
    Many(usize),
}

pub(crate) const OPS: &[Op] = &[
    Op::Put("/a", 1),
    Op::Mkdir("/d"),
    Op::Put("/d/b", 2 * PAGE as usize + 5),
    Op::Put("/a", 3 * PAGE as usize),
    Op::Rename("/d/b", "/c"),
    Op::Many(300),
    Op::Rename("/a", "/c"),
    Op::Unlink("/c"),
    Op::Rmdir("/d"),
];

/// Every path's contents: a file's trytes, or None for a directory.
pub(crate) type State = BTreeMap<String, Option<Vec<i64>>>;

const DISK_BLOCKS: usize = 60;
const NOW: Time = Time { secs: 1_800_000_000, nanos: 5 };

/// `n` trytes that differ from path to path, each in the balanced range.
fn pattern(path: &str, n: usize) -> Vec<i64> {
    let seed = path.chars().fold(7_i64, |h, c| (h * 31 + c as i64) % 19683);
    (0..n as i64).map(|i| (seed + i * 7919) % 19683 - 9841).collect()
}

/// The directory a path's last name is in, and that name.
fn parent(fs: &mut Fs<MemStore>, path: &str) -> Result<(i64, Vec<i32>)> {
    let p = cps(path);
    let last = fs.walk_path(ROOT_INO, &p)?;
    Ok((last.dir, p[last.start..last.end].to_vec()))
}

/// Do `op`, uncommitted. A put is the host tool's: create or truncate,
/// then a block at a time, then the size and times.
pub(crate) fn apply(fs: &mut Fs<MemStore>, op: &Op) -> Result<()> {
    match *op {
        Op::Put(path, n) => {
            let (dir, name) = parent(fs, path)?;
            let node = fs.iget(dir)?;
            let ino = match fs.lookup(&node, &name)? {
                Some(ino) => {
                    fs.truncate(ino)?;
                    ino
                }
                None => fs.create(dir, &name, T_FILE, MODE_FILE)?.ino,
            };
            for (k, chunk) in pattern(path, n).chunks(PAGE as usize).enumerate() {
                let (b, _) = fs.bmap_alloc(ino, k as i64)?;
                fs.store.set_trytes(b, chunk);
            }
            let mut node = fs.iget(ino)?;
            node.size = n as i64;
            node.mtime = fs.now;
            node.ctime = fs.now;
            fs.iput(&node)
        }
        Op::Mkdir(path) => {
            let (dir, name) = parent(fs, path)?;
            fs.create(dir, &name, T_DIR, MODE_DIR).map(|_| ())
        }
        Op::Rename(from, to) => {
            let (fdir, fname) = parent(fs, from)?;
            let (tdir, tname) = parent(fs, to)?;
            fs.rename(fdir, &fname, tdir, &tname)
        }
        Op::Unlink(path) => {
            let (dir, name) = parent(fs, path)?;
            fs.unlink(dir, &name)
        }
        Op::Rmdir(path) => {
            let (dir, name) = parent(fs, path)?;
            fs.rmdir(dir, &name)
        }
        Op::Many(n) => {
            for i in 0..n {
                fs.create(ROOT_INO, &cps(&std::format!("m{i:03}")), T_FILE, MODE_FILE)?;
            }
            Ok(())
        }
    }
}

/// Every path under the root and its contents.
pub(crate) fn state(fs: &mut Fs<MemStore>) -> State {
    let mut out = State::new();
    walk(fs, ROOT_INO, "", &mut out);
    out
}

fn walk(fs: &mut Fs<MemStore>, dir: i64, prefix: &str, out: &mut State) {
    let node = fs.iget(dir).unwrap();
    for name in names(fs, dir) {
        let path = std::format!("{prefix}/{name}");
        let ino = fs.lookup(&node, &cps(&name)).unwrap().unwrap();
        let it = fs.iget(ino).unwrap();
        if it.is_dir() {
            out.insert(path.clone(), None);
            walk(fs, ino, &path, out);
        } else {
            let mut data = Vec::with_capacity(it.size as usize);
            let mut fb = 0;
            while (data.len() as i64) < it.size {
                match fs.bmap(ino, fb).unwrap() {
                    NO_BLOCK => data.extend(std::iter::repeat_n(0, PAGE as usize)),
                    b => data.extend(fs.store.trytes(b)),
                }
                fb += 1;
            }
            data.truncate(it.size as usize);
            out.insert(path, Some(data));
        }
    }
}

/// The filesystem on this image, mounted as another program would.
pub(crate) fn mounted(image: &[u8]) -> Fs<MemStore> {
    let mut fs = Fs::new(MemStore::from_image(image));
    fs.now = NOW;
    if let Err(e) = fs.mount() {
        panic!("mount: {e}");
    }
    fs
}

/// The disk and its state before each op of [`OPS`] and after the last,
/// each op applied to the image before it, mounted, and committed.
pub(crate) fn images() -> Vec<(Vec<u8>, State)> {
    let mut fs = Fs::new(MemStore::new(DISK_BLOCKS));
    fs.now = NOW;
    fs.format(DISK_BLOCKS as i64).unwrap();
    let mut image = fs.store.image();
    let mut steps = Vec::new();
    for op in OPS {
        steps.push((image.clone(), state(&mut mounted(&image))));
        let mut fs = mounted(&image);
        apply(&mut fs, op).unwrap();
        fs.commit().unwrap();
        image = fs.store.image();
    }
    steps.push((image.clone(), state(&mut mounted(&image))));
    steps
}

/// The block writes committing `op` on `before` takes.
pub(crate) fn writes_of(before: &[u8], op: &Op) -> usize {
    let mut fs = mounted(before);
    fs.store.cut_after(usize::MAX, 0);
    apply(&mut fs, op).unwrap();
    fs.commit().unwrap();
    fs.store.writes()
}

/// Commit `op` on `before` with power lost after `k` block writes, the
/// next writing only its first `torn` words: the commit's result and the
/// disk it left.
pub(crate) fn cut_run(before: &[u8], op: &Op, k: usize, torn: usize) -> (Result<()>, Vec<u8>) {
    let mut fs = mounted(before);
    fs.store.cut_after(k, torn);
    if let Err(e) = apply(&mut fs, op) {
        panic!("{op:?}: {e}"); // no write happens before the commit
    }
    let result = fs.commit();
    (result, fs.store.disk_image())
}

#[test]
fn every_cut_leaves_the_state_before_or_after() {
    let steps = images();
    for (i, op) in OPS.iter().enumerate() {
        let (before, was) = (&steps[i].0, &steps[i].1);
        let now = &steps[i + 1].1;
        assert_ne!(was, now, "{op:?} changes nothing");
        let w = writes_of(before, op); // a dry run, cut_after(usize::MAX, 0)
        assert!(w >= 2, "{op:?}: a commit writes a node and a superblock");
        for k in 0..=w {
            let (result, disk) = cut_run(before, op, k, 0);
            let mut fs = mounted(&disk);
            let want = if k == w { now } else { was };
            assert_eq!(result.is_ok(), k == w, "{op:?} cut after {k} of {w}");
            assert_eq!(&state(&mut fs), want, "{op:?} cut after {k} of {w}");
            assert!(check(&mut fs).is_empty(), "{op:?} cut after {k}: {:?}", check(&mut fs));
        }
    }
}
