//! Power cuts: each op of a short script committed on a disk that loses
//! power after its k-th block write, for every k, and the image that
//! leaves mounted again. It must hold the state before the op or the
//! state after it, and nothing else.

use std::collections::BTreeMap;
use std::string::String;
use std::vec::Vec;

use crate::check::check;
use crate::fs::{Fs, Super, Time};
use crate::layout::*;
use crate::mem::MemStore;
use crate::tests::{cps, names, remount};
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

/// `n` trytes that differ from path to path and from length to length,
/// each in the balanced range (a tryte has PAGE values, 3^9). The length
/// is in the seed so that a put replacing a file differs from the old
/// contents from its first tryte: a block of the old file overwritten in
/// place before the superblock must show in the state before.
fn pattern(path: &str, n: usize) -> Vec<i64> {
    let seed = path.chars().fold(7 + n as i64, |h, c| (h * 31 + c as i64) % PAGE);
    (0..n as i64).map(|i| (seed + i * 7919) % PAGE - PAGE / 2).collect()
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

/// The filesystem on this image, mounted as another program would; a
/// failure is a panic naming `what` the image is.
pub(crate) fn mounted(image: &[u8], what: impl core::fmt::Display) -> Fs<MemStore> {
    let mut fs = Fs::new(MemStore::from_image(image));
    fs.now = NOW;
    if let Err(e) = fs.mount() {
        panic!("{what}: mount: {e}");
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
        steps.push((image.clone(), state(&mut mounted(&image, format_args!("before {op:?}")))));
        let mut fs = mounted(&image, format_args!("before {op:?}"));
        apply(&mut fs, op).unwrap();
        fs.commit().unwrap();
        image = fs.store.image();
    }
    steps.push((image.clone(), state(&mut mounted(&image, "after the last op"))));
    steps
}

/// The block writes committing `op` on `before` takes.
pub(crate) fn writes_of(before: &[u8], op: &Op) -> usize {
    let mut fs = mounted(before, format_args!("before {op:?}"));
    fs.store.cut_after(usize::MAX, 0);
    apply(&mut fs, op).unwrap();
    fs.commit().unwrap();
    fs.store.writes()
}

/// Commit `op` on `before` with power lost after `k` block writes, the
/// next writing only its first `torn` words: the commit's result and the
/// disk it left.
pub(crate) fn cut_run(before: &[u8], op: &Op, k: usize, torn: usize) -> (Result<()>, Vec<u8>) {
    let mut fs = mounted(before, format_args!("before {op:?}"));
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
            let mut fs = mounted(&disk, format_args!("{op:?} cut after {k} of {w}"));
            let want = if k == w { now } else { was };
            assert_eq!(result.is_ok(), k == w, "{op:?} cut after {k} of {w}");
            // Every block, those state() cannot reach too.
            assert!(k < w || disk == steps[i + 1].0, "{op:?}: the whole commit's disk is not the image after");
            assert_eq!(&state(&mut fs), want, "{op:?} cut after {k} of {w}");
            assert!(check(&mut fs).is_empty(), "{op:?} cut after {k}: {:?}", check(&mut fs));
        }
    }
}

/// The ops of [`OPS`] before the `i`-th, each committed, in one mount of
/// the formatted disk, as the file server runs them: what one commit
/// leaves in the store and the Fs is what the next one starts from.
fn one_mount(steps: &[(Vec<u8>, State)], i: usize) -> Fs<MemStore> {
    let mut fs = mounted(&steps[0].0, "the formatted disk");
    for op in &OPS[..i] {
        apply(&mut fs, op).unwrap();
        fs.commit().unwrap();
    }
    fs
}

#[test]
fn every_cut_in_one_mount_leaves_the_state_before_or_after() {
    let steps = images();
    for (i, op) in OPS.iter().enumerate() {
        let (was, now) = (&steps[i].1, &steps[i + 1].1);
        let mut dry = one_mount(&steps, i);
        dry.store.cut_after(usize::MAX, 0);
        apply(&mut dry, op).unwrap();
        dry.commit().unwrap();
        let w = dry.store.writes();
        assert!(w >= 2, "{op:?}: a commit writes a node and a superblock");
        for k in 0..=w {
            let mut fs = one_mount(&steps, i);
            fs.store.cut_after(k, 0);
            apply(&mut fs, op).unwrap();
            let result = fs.commit();
            let mut again = mounted(&fs.store.disk_image(), format_args!("one mount, {op:?} cut after {k} of {w}"));
            let want = if k == w { now } else { was };
            assert_eq!(result.is_ok(), k == w, "{op:?} cut after {k} of {w}");
            assert_eq!(&state(&mut again), want, "{op:?} cut after {k} of {w}");
            assert!(check(&mut again).is_empty(), "{op:?} cut after {k}: {:?}", check(&mut again));
        }
    }
}

/// The commit's last write, its superblock, torn: the block keeps what
/// the disk had past the words that reached it, the superblock of the
/// commit before last. Torn before word SB_SEQ, only words the two
/// commits share are down (the header: this script sets no boot
/// record), so that one is still whole; torn after it and before
/// SB_SUM, the block is damaged. Either way the state is the one
/// before, and the next commit writes that block whole. A tear from
/// SB_SUM + 1 on is whole when the entry words past it match the commit
/// before last's, as they do while the root goes back to the same block
/// (alloc_node takes the last free one) and RT_SUM is 0, so it is not
/// pinned here.
#[test]
fn a_torn_superblock_leaves_the_state_before_and_heals() {
    let steps = images();
    for (i, op) in OPS.iter().enumerate() {
        let w = writes_of(&steps[i].0, op);
        for torn in [1, SB_SEQ as usize, SB_SEQ as usize + 1, SB_SUM as usize] {
            let what = std::format!("{op:?} torn after {torn} words");
            let (result, disk) = cut_run(&steps[i].0, op, w - 1, torn);
            assert_eq!(result, Err(E_IO), "{what}");
            let mut fs = mounted(&disk, &what);
            assert_eq!(state(&mut fs), steps[i].1, "{what}");
            let b = 1 - fs.super_used; // the block that tore
            let want: Vec<String> = if torn <= SB_SEQ as usize {
                assert_eq!(fs.supers[b], Super::Good(fs.seq - 1), "{what}");
                Vec::new()
            } else {
                std::vec![std::format!("superblock {b}: damaged (its sum or its fields are wrong)")]
            };
            assert_eq!(check(&mut fs), want, "{what}");
            fs.create(ROOT_INO, &cps("heal"), T_DIR, MODE_DIR).unwrap();
            fs.commit().unwrap();
            let mut healed = remount(&fs);
            assert_eq!(healed.supers[b], Super::Good(fs.seq), "{what}");
            assert!(check(&mut healed).is_empty(), "{what}");
        }
    }
}

#[test]
fn a_superblock_torn_past_its_summed_words_is_whole() {
    let steps = images();
    for (i, op) in OPS.iter().enumerate() {
        let w = writes_of(&steps[i].0, op);
        let (_, disk) = cut_run(&steps[i].0, op, w - 1, SB_WORDS as usize);
        let mut fs = mounted(&disk, format_args!("{op:?} torn past its summed words"));
        assert_eq!(state(&mut fs), steps[i + 1].1);
        assert!(check(&mut fs).is_empty());
    }
}
