//! Power cuts: each op of a short script committed on a disk that loses
//! power after its k-th block write, for every k, and the image that
//! leaves mounted again. It must hold the state before the op or the
//! state after it, and nothing else.

use std::collections::BTreeMap;
use std::string::String;
use std::vec::Vec;

use crate::tests::check;
use crate::data_tests::put;
use crate::fs::{Fs, Super, Time};
use crate::consts::*;
use crate::layout;
use crate::mem::MemStore;
use crate::store::Store;
use crate::tests::{counts_ok, cps, flip, names, remount, w, PAGE_LEN};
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
    /// Write the first `n` trytes of file block `fb` of the file all
    /// `with`, the rest of the block kept, at [`LATER`], which its
    /// modification time records: the whole block when `n` is PAGE.
    Overwrite(&'static str, i64, i64, usize),
    /// Write `n` trytes all `with` at `pos` of the file through write_at,
    /// at [`LATER`], as the file server writes: the size grows to their
    /// end if it was short of it.
    WriteAt(&'static str, i64, i64, usize),
}

pub(crate) const OPS: &[Op] = &[
    Op::Put("/a", 1),
    Op::Put("/s", 100),
    Op::Put("/t", layout::INLINE_MAX as usize),
    Op::Mkdir("/d"),
    Op::Put("/d/u", 2000),
    Op::Put("/w", layout::INLINE_MAX as usize),
    Op::WriteAt("/s", 50, 3, 2500),
    Op::Rename("/t", "/d/u"),
    Op::Put("/d/u", 5),
    Op::WriteAt("/d/u", 2100, 4, 200),
    Op::Put("/d/b", 2 * PAGE_LEN + 5),
    Op::Put("/a", 3 * PAGE_LEN),
    Op::Rename("/d/b", "/c"),
    Op::Many(300),
    Op::Put("/m15x", 10),
    Op::WriteAt("/m15x", 10, 7, 2177),
    Op::Put("/m16x", 10),
    Op::WriteAt("/m16x", 10, 7, 2177),
    Op::Put("/m17x", 10),
    Op::WriteAt("/m17x", 10, 7, 2177),
    Op::Rename("/a", "/c"),
    Op::Unlink("/c"),
    Op::Unlink("/d/u"),
    Op::Rmdir("/d"),
];

/// Every path's contents: a file's trytes, or None for a directory.
pub(crate) type State = BTreeMap<String, Option<Vec<i64>>>;

const DISK_BLOCKS: usize = 60;
const NOW: Time = Time { secs: w(1_800_000_000), nanos: w(5) };
/// A time after [`NOW`], for a call whose modification time must tell
/// whether it reached the disk.
const LATER: Time = Time { secs: w(1_800_000_060), nanos: w(0) };

/// `n` trytes that differ from path to path and from length to length,
/// each in the balanced range (a tryte has PAGE values, 3^9). The length
/// is in the seed so that a put replacing a file differs from the old
/// contents from its first tryte: a block of the old file overwritten in
/// place before the superblock must show in the state before.
fn pattern(path: &str, n: usize) -> Vec<i64> {
    let seed = path.chars().fold(7 + n as i64, |h, c| (h * 31 + c as i64) % layout::PAGE);
    (0..n as i64).map(|i| (seed + i * 7919) % layout::PAGE - layout::PAGE / 2).collect()
}

/// The directory a path's last name is in, and that name.
fn parent(fs: &mut Fs<MemStore>, path: &str) -> Result<(i64, Vec<trynum::Tryte>)> {
    let p = cps(path);
    let last = fs.walk_path(ROOT_INO, &p)?;
    Ok((last.dir.to_i64(), p[last.start..last.end].to_vec()))
}

/// Do `op`, uncommitted. A put is the host tool's: create or truncate,
/// then a block at a time, then the size and times.
pub(crate) fn apply(fs: &mut Fs<MemStore>, op: &Op) -> Result<()> {
    match *op {
        Op::Put(path, n) => {
            let (dir, name) = parent(fs, path)?;
            let node = fs.iget(w(dir))?;
            let ino = match fs.lookup(&node, &name)? {
                Some(ino) => {
                    fs.truncate(ino)?;
                    ino
                }
                None => fs.create(w(dir), &name, T_FILE, MODE_FILE)?.ino,
            };
            for (k, chunk) in pattern(path, n).chunks(PAGE_LEN).enumerate() {
                fs.write_at(ino, w(k as i64 * layout::PAGE), w(chunk.len() as i64), |st, s, at| {
                    st.set_trytes_at(s, at, chunk);
                    Ok(())
                })?;
            }
            let mut node = fs.iget(ino)?;
            node.size = w(n as i64);
            node.mtime = fs.now;
            node.ctime = fs.now;
            fs.iput(&node)
        }
        Op::Mkdir(path) => {
            let (dir, name) = parent(fs, path)?;
            fs.create(w(dir), &name, T_DIR, MODE_DIR).map(|_| ())
        }
        Op::Rename(from, to) => {
            let (fdir, fname) = parent(fs, from)?;
            let (tdir, tname) = parent(fs, to)?;
            fs.rename(w(fdir), &fname, w(tdir), &tname)
        }
        Op::Unlink(path) => {
            let (dir, name) = parent(fs, path)?;
            fs.unlink(w(dir), &name)
        }
        Op::Rmdir(path) => {
            let (dir, name) = parent(fs, path)?;
            fs.rmdir(w(dir), &name)
        }
        Op::Many(n) => {
            for i in 0..n {
                fs.create(ROOT_INO, &cps(&std::format!("m{i:03}")), T_FILE, MODE_FILE)?;
            }
            Ok(())
        }
        Op::Overwrite(path, fb, with, n) => {
            fs.now = LATER;
            let ino = fs.resolve(ROOT_INO, &cps(path))?;
            put(fs, ino.to_i64(), fb, &std::vec![with; n])?;
            let mut node = fs.iget(ino)?;
            node.mtime = fs.now;
            fs.iput(&node)
        }
        Op::WriteAt(path, pos, with, n) => {
            fs.now = LATER;
            let ino = fs.resolve(ROOT_INO, &cps(path))?;
            crate::inline_tests::write(fs, ino.to_i64(), pos, &std::vec![with; n])?;
            let mut node = fs.iget(ino)?;
            node.mtime = fs.now;
            fs.iput(&node)
        }
    }
}

/// Every path under the root and its contents.
pub(crate) fn state(fs: &mut Fs<MemStore>) -> State {
    let mut out = State::new();
    walk(fs, ROOT_INO.to_i64(), "", &mut out);
    out
}

fn walk(fs: &mut Fs<MemStore>, dir: i64, prefix: &str, out: &mut State) {
    let node = fs.iget(w(dir)).unwrap();
    for name in names(fs, dir) {
        let path = std::format!("{prefix}/{name}");
        let ino = fs.lookup(&node, &cps(&name)).unwrap().unwrap();
        let it = fs.iget(ino).unwrap();
        if it.is_dir() {
            out.insert(path.clone(), None);
            walk(fs, ino.to_i64(), &path, out);
        } else {
            let data = crate::inline_tests::read(fs, ino.to_i64()).unwrap();
            out.insert(path, Some(data));
        }
    }
}

/// The filesystem on this image, mounted as another program would; a
/// failure is a panic naming `what` the image is.
pub(crate) fn mounted(image: &[u8], what: impl core::fmt::Display) -> Fs<MemStore> {
    let mut fs = Fs::new(MemStore::from_image(image).unwrap());
    fs.now = NOW;
    if let Err(e) = fs.mount() {
        panic!("{what}: mount: {e:?}");
    }
    counts_ok(&fs);
    fs
}

/// The disk and its state before each op of [`OPS`] and after the last,
/// each op applied to the image before it, mounted, and committed.
pub(crate) fn images() -> Vec<(Vec<u8>, State)> {
    let mut fs = Fs::new(MemStore::new(DISK_BLOCKS));
    fs.now = NOW;
    fs.format(w(DISK_BLOCKS as i64)).unwrap();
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
        panic!("{op:?}: {e:?}"); // no write happens before the commit
    }
    let result = fs.commit();
    counts_ok(&fs);
    (result, fs.store.disk_image())
}

/// A disk of DISK_BLOCKS filled as far as ordinary calls go: `/keep` of
/// one tryte, then `/big` grown a data block a commit at a time until a
/// call said E_NOSPC, that call aborted. Its image.
fn full_image() -> Vec<u8> {
    let mut fs = Fs::new(MemStore::new(DISK_BLOCKS));
    fs.now = NOW;
    fs.format(w(DISK_BLOCKS as i64)).unwrap();
    apply(&mut fs, &Op::Put("/keep", 1)).unwrap();
    fs.commit().unwrap();
    let big = fs.create(ROOT_INO, &cps("big"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let mut n = 0;
    loop {
        let wrote = put(&mut fs, big.to_i64(), n, &[]).and_then(|_| {
            let mut node = fs.iget(big)?;
            node.size = w((n + 1) * layout::PAGE);
            fs.iput(&node)
        });
        if let Err(e) = wrote {
            assert_eq!(e, E_NOSPC, "the fill ended in {e:?}");
            fs.abort();
            return fs.store.image();
        }
        fs.commit().unwrap();
        n += 1;
    }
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

/// Every torn superblock, at every length that leaves a distinct disk:
/// words past entry 0 are zero in every superblock this version writes
/// (entries 1 on are RT_NONE), so a tear past SB_TABLE + RT_WORDS leaves
/// the disk a tear there does. Whatever reaches the disk, it mounts, it
/// holds exactly the state before or the state after, and check agrees.
/// Which lengths give which depends on the words the two superblocks
/// share (the boot record, the root's block, RT_SUM), so no length is
/// pinned to an outcome; each outcome is asserted to occur.
#[test]
fn every_torn_superblock_length_is_before_or_after() {
    use crate::store::Store as _;
    let steps = images();
    let last = (SB_TABLE + RT_WORDS) as usize;
    let mut seen = (0usize, 0usize, 0usize); // before and whole, before and damaged, after
    for (i, op) in OPS.iter().enumerate() {
        let writes = writes_of(&steps[i].0, op);
        let before = mounted(&steps[i].0, format_args!("before {op:?}"));
        let b = 1 - before.super_used; // the block this commit writes
        let (old, new) = (MemStore::from_image(&steps[i].0).unwrap(), MemStore::from_image(&steps[i + 1].0).unwrap());
        assert!((last..SB_WORDS as usize).all(|k| old.word(b, k) == new.word(b, k)), "{op:?}");
        for torn in 1..=last {
            let what = std::format!("{op:?} torn after {torn} words");
            let (result, disk) = cut_run(&steps[i].0, op, writes - 1, torn);
            assert_eq!(result, Err(E_IO), "{what}");
            let mut fs = mounted(&disk, &what);
            let got = state(&mut fs);
            if got == steps[i + 1].1 {
                assert_eq!((fs.super_used, fs.supers[b]), (b, Super::Good(before.seq + w(1))), "{what}");
                assert!(check(&mut fs).is_empty(), "{what}");
                seen.2 += 1;
            } else {
                assert_eq!(got, steps[i].1, "{what}: neither the state before nor after");
                assert_eq!((fs.super_used, fs.seq), (1 - b, before.seq), "{what}");
                match fs.supers[b] {
                    Super::Good(s) => {
                        assert_eq!(s, before.seq - w(1), "{what}");
                        assert!(check(&mut fs).is_empty(), "{what}");
                        seen.0 += 1;
                    }
                    Super::Damaged => {
                        let want = std::format!("superblock {b}: damaged (its sum or its fields are wrong)");
                        assert_eq!(check(&mut fs), [want], "{what}");
                        seen.1 += 1;
                    }
                    s => panic!("{what}: the torn block is {s:?}"),
                }
            }
        }
    }
    assert!(seen.0 > 0 && seen.1 > 0 && seen.2 > 0, "{seen:?}");
}

/// Whatever a torn superblock leaves, the next commit writes the block
/// the mount did not take whole: both superblocks sound, check clean.
#[test]
fn a_torn_superblock_heals_at_the_next_commit() {
    let steps = images();
    let mut damaged = 0;
    for (i, op) in OPS.iter().enumerate() {
        let writes = writes_of(&steps[i].0, op);
        for torn in [1, SB_SEQ as usize + 1, SB_SUM as usize, SB_SUM as usize + 1] {
            let what = std::format!("{op:?} torn after {torn} words");
            let (_, disk) = cut_run(&steps[i].0, op, writes - 1, torn);
            let mut fs = mounted(&disk, &what);
            let b = 1 - fs.super_used; // the block the next commit writes
            damaged += usize::from(fs.supers[b] == Super::Damaged);
            fs.create(ROOT_INO, &cps("heal"), T_DIR, MODE_DIR).unwrap();
            fs.commit().unwrap();
            let mut healed = remount(&fs);
            assert_eq!(healed.supers[b], Super::Good(fs.seq), "{what}");
            assert_eq!(healed.supers[1 - b], Super::Good(fs.seq - w(1)), "{what}");
            assert!(check(&mut healed).is_empty(), "{what}");
        }
    }
    assert!(damaged > 0, "no tear left a damaged block to heal");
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

/// The newest tree's root, its commit and the superblock holding it.
fn newest_of(fs: &Fs<MemStore>) -> (usize, i64, usize) {
    let b = fs.supers.iter().position(|&s| s == Super::Good(fs.seq)).unwrap();
    (index(fs.live.root), fs.seq.to_i64(), b)
}

/// `disk`, left by a cut in the commit after `newest`'s, with that newest
/// tree's root damaged: it must mount from the older superblock, holding
/// the state `want` its tree has, and check must name only the damage.
fn falls_back(mut disk: Vec<u8>, (root, seq, b): (usize, i64, usize), want: &State, what: &str) {
    flip(&mut disk, root, N_ITEMS as usize + 2);
    let mut fs = mounted(&disk, what);
    assert_eq!((fs.super_used, fs.seq), (1 - b, w(seq - 1)), "{what}");
    assert_eq!(&state(&mut fs), want, "{what}");
    assert_eq!(check(&mut fs), [std::format!("superblock {b}: commit {seq}'s tree is damaged")], "{what}");
}

/// The tree the older superblock names stays whole through the next
/// commit, however far it got: with the newest tree damaged, the mount
/// falls back to the state before the last op. Without the hold, that
/// commit's fresh nodes land on blocks of the older tree, which the
/// commit before freed, and the fallback fails its sums. Each cut starts
/// from a mount afresh, which rebuilds the hold by walking the older
/// tree, and from one mount since the format, where each commit hands
/// what it freed to the hold.
#[test]
fn the_last_but_one_tree_survives_a_cut_in_the_next_commit() {
    let steps = images();
    for i in 1..OPS.len() {
        let after_i = &steps[i + 1].0; // op i committed: its tree is the newest
        let newest = mounted(after_i, format_args!("after op {i}"));
        let at = newest_of(&newest);
        assert_eq!(at.2, newest.super_used, "op {i}");
        let next = OPS.get(i + 1).unwrap_or(&OPS[0]);
        // What there is to protect: the older superblock's tree, as the
        // mount falls back to it, has a root of its own and blocks the
        // newest tree does not use, and every block it uses is in use now.
        let mut damaged = after_i.clone();
        flip(&mut damaged, at.0, N_ITEMS as usize + 2);
        let mut older = mounted(&damaged, format_args!("op {i}'s tree damaged"));
        assert_eq!(state(&mut older), steps[i].1, "op {i}: the fallback");
        assert_ne!(index(older.live.root), at.0, "op {i}");
        assert!(newest.held_count() > w(0), "op {i}: nothing held");
        let all_held = (0..newest.blocks.to_i64()).all(|x| !older.in_use(w(x)) || newest.in_use(w(x)));
        assert!(all_held, "op {i}: the older tree is not all held");
        let w = writes_of(after_i, next);
        for k in 0..w {
            let (_, disk) = cut_run(after_i, next, k, 0);
            falls_back(disk, at, &steps[i].1, &std::format!("op {i}, {next:?} cut after {k} of {w}"));
        }
        let mut dry = one_mount(&steps, i + 1);
        let at = newest_of(&dry);
        dry.store.cut_after(usize::MAX, 0);
        apply(&mut dry, next).unwrap();
        dry.commit().unwrap();
        let w = dry.store.writes();
        for k in 0..w {
            let mut fs = one_mount(&steps, i + 1);
            fs.store.cut_after(k, 0);
            apply(&mut fs, next).unwrap();
            assert_eq!(fs.commit(), Err(E_IO), "one mount, op {i}, cut after {k} of {w}");
            let what = std::format!("one mount, op {i}, {next:?} cut after {k} of {w}");
            falls_back(fs.store.disk_image(), at, &steps[i].1, &what);
        }
    }
}

/// Two cuts with a reboot between, in the same commit: the first cut at
/// every write (and a superblock torn after one word), a mount afresh,
/// which rebuilds the hold from the disk the cut left, then the same op
/// cut again at every write. The older superblock's tree must still be
/// whole: with the newest tree damaged, the mount falls back to it.
#[test]
fn a_reboot_between_two_cuts_keeps_the_fallback() {
    let steps = images();
    let mut runs = 0;
    for i in 1..OPS.len() {
        let after_i = &steps[i + 1].0;
        let at = newest_of(&mounted(after_i, format_args!("after op {i}")));
        let next = OPS.get(i + 1).unwrap_or(&OPS[0]);
        let w = writes_of(after_i, next);
        let firsts = (0..w).map(|k| (k, 0)).chain([(w - 1, 1)]);
        for (k1, torn) in firsts {
            let (_, first) = cut_run(after_i, next, k1, torn);
            let w2 = writes_of(&first, next);
            for k2 in 0..w2 {
                let (_, disk) = cut_run(&first, next, k2, 0);
                let what =
                    std::format!("op {i}, {next:?} cut after {k1} (torn {torn}), rebooted, cut after {k2} of {w2}");
                falls_back(disk, at, &steps[i].1, &what);
                runs += 1;
            }
        }
    }
    assert!(runs > 0);
}

#[test]
fn every_cut_of_a_delete_at_the_reserve_is_before_or_after() {
    // DISK_BLOCKS (60) keeps a reserve of 2. /keep, then /big filled
    // a block a commit until E_NOSPC (the refused call aborted).
    let before = full_image(); // builds that image; asserts the fill ended in E_NOSPC
    let op = Op::Unlink("/big");
    let mut dry = mounted(&before, "dry");
    apply(&mut dry, &op).unwrap();
    dry.commit().unwrap();
    dry.settle().unwrap();
    assert_eq!(dry.held_count(), w(0)); // precondition: the release commit ran
    let after = state(&mut mounted(&dry.store.image(), "after"));
    let was = state(&mut mounted(&before, "before"));
    assert_ne!(was, after, "the delete changes nothing");
    let w = writes_of(&before, &op);
    assert!(w >= 2, "a node and the superblock: {w}");
    let mut cuts = 0;
    for k in 0..=w {
        let (_, disk) = cut_run(&before, &op, k, 0);
        let mut fs = mounted(&disk, format_args!("cut after {k}"));
        let got = state(&mut fs);
        assert!(got == was || got == after, "cut after {k}");
        assert!(check(&mut fs).is_empty(), "cut after {k}: {:?}", check(&mut fs));
        cuts += 1;
    }
    assert_eq!(cuts, w + 1);
}

#[test]
fn a_torn_release_superblock_is_after() {
    let before = full_image();
    let op = Op::Unlink("/big");
    let mut dry = mounted(&before, "dry");
    apply(&mut dry, &op).unwrap();
    dry.commit().unwrap();
    let after = state(&mut mounted(&dry.store.image(), "after"));
    assert_ne!(after, state(&mut mounted(&before, "before")));
    let w = writes_of(&before, &op); // the delete's own commit
    for torn in 1..=SB_WORDS as usize {
        let mut fs = mounted(&before, format_args!("torn {torn}"));
        fs.store.cut_after(w, torn);
        apply(&mut fs, &op).unwrap();
        assert_eq!(fs.commit(), Ok(()), "torn {torn}");
        assert_eq!(fs.settle(), Err(E_IO), "torn {torn}");
        let disk = fs.store.disk_image();
        let mut fs = mounted(&disk, format_args!("torn {torn}"));
        assert_eq!(state(&mut fs), after, "torn {torn}");
        let c = check(&mut fs);
        assert!(c.is_empty() || c.iter().all(|m| m.contains("damaged (its sum")), "torn {torn}: {c:?}");
    }
}

#[test]
fn the_commit_after_a_release_restores_the_fallback() {
    let before = full_image();
    let mut fs = mounted(&before, "before");
    apply(&mut fs, &Op::Unlink("/big")).unwrap();
    fs.commit().unwrap();
    fs.settle().unwrap();
    assert_eq!(fs.held_count(), w(0));
    let after = state(&mut mounted(&fs.store.image(), "after"));
    fs.create(ROOT_INO, &cps("next"), T_DIR, MODE_DIR).unwrap();
    fs.commit().unwrap();
    let newest = newest_of(&fs);
    falls_back(fs.store.image(), newest, &after, "release, then a commit, newest damaged");
}

/// A commit the disk refuses leaves nothing for a later commit to write.
/// The file server commits after every call that returns Ok, and lseek
/// (SEEK_SET, SEEK_CUR) returns Ok without mounting again first, so a
/// refused commit's fresh nodes, re-read from blocks that hold older
/// sealed nodes, would be sealed and named by a new superblock.
#[test]
fn a_commit_after_a_refused_one_writes_nothing() {
    let mut fs = crate::tests::new(243);
    // History, so that the blocks a new node lands on hold old sealed
    // nodes from earlier commits.
    for i in 0..30 {
        let name = std::format!("f{i:02}");
        let mut node = fs.create(ROOT_INO, &cps(&name), T_FILE, MODE_FILE).unwrap();
        put(&mut fs, node.ino.to_i64(), 0, &[]).unwrap();
        node.size = PAGE;
        fs.iput(&node).unwrap();
        fs.commit().unwrap();
        if i % 3 == 0 {
            fs.unlink(ROOT_INO, &cps(&name)).unwrap();
            fs.commit().unwrap();
        }
    }
    let before = fs.store.image();
    let mut fs = mounted(&before, "before");
    fs.store.cut_after(0, 0); // the disk refuses every write from here
    let mut node = fs.create(ROOT_INO, &cps("new"), T_FILE, MODE_FILE).unwrap();
    put(&mut fs, node.ino.to_i64(), 0, &[]).unwrap();
    node.size = PAGE;
    fs.iput(&node).unwrap();
    assert_eq!(fs.commit(), Err(E_IO));
    let disk = fs.store.disk_image();
    assert!(disk == before, "precondition: nothing reached the disk");
    // The disk works again, and a call commits with no mount between.
    fs.store = MemStore::from_image(&disk).unwrap();
    assert!(!fs.changed(), "the refused call's changes are still there to commit");
    counts_ok(&fs);
    assert_eq!(fs.commit(), Ok(()));
    assert!(fs.store.image() == disk, "a commit after a refused one wrote the disk");
}

/// The same for a refused release: the delete's own commit is on the
/// disk, its release superblock is not, and the hold of what it freed
/// stays, since the older superblock still names the tree that has it.
/// A commit with no mount between writes nothing, and the counts agree.
#[test]
fn a_commit_after_a_refused_release_writes_nothing() {
    let before = full_image();
    let op = Op::Unlink("/big");
    let w = writes_of(&before, &op);
    let mut fs = mounted(&before, "before");
    let held_before = fs.held_count();
    fs.store.cut_after(w, 0);
    apply(&mut fs, &op).unwrap();
    assert_eq!(fs.commit(), Ok(()));
    assert_eq!(fs.settle(), Err(E_IO));
    assert!(fs.held_count() > held_before, "precondition: the delete's commit held what it freed");
    let disk = fs.store.disk_image();
    assert!(disk != before, "precondition: the delete's own commit reached the disk");
    fs.store = MemStore::from_image(&disk).unwrap();
    assert!(!fs.changed());
    counts_ok(&fs);
    assert_eq!(fs.commit(), Ok(()));
    assert!(fs.store.image() == disk, "a commit after a refused release wrote the disk");
}

/// A delete's call ends at its own commit: once that lands it answers
/// Ok, whatever the disk does next, since the delete happened. The
/// release is the next changing call's (`Fs::settle`), before it changes
/// anything, so a disk that refuses it fails that call with nothing
/// done, and the call after a mount releases.
#[test]
fn a_delete_whose_commit_lands_is_ok_and_the_next_call_releases() {
    let before = full_image();
    let op = Op::Unlink("/big");
    let writes = writes_of(&before, &op);
    let mut fs = mounted(&before, "before");
    let seq0 = fs.seq;
    fs.store.cut_after(writes, 0); // every write after the delete's commit is refused
    apply(&mut fs, &op).unwrap();
    assert_eq!(fs.commit(), Ok(()));
    assert_eq!(fs.seq - seq0, w(1), "the delete's call wrote more than its own commit");
    assert!(fs.mounted);
    let disk = fs.store.disk_image();
    assert!(mounted(&disk, "after").resolve(ROOT_INO, &cps("big")).is_err(), "the delete is on the disk");
    // Precondition: a release is due.
    assert!(fs.held_count() > w(0) && fs.free_blocks() < fs.reserve() + fs.held_count());
    assert_eq!(fs.settle(), Err(E_IO));
    assert!(!fs.mounted, "the next call mounts again");
    assert!(!fs.changed());
    assert!(fs.store.disk_image() == disk, "the refused release wrote the disk");
    // The disk works again: the call after a mount releases.
    let mut up = mounted(&disk, "up");
    assert!(up.free_blocks() < up.reserve() + up.held_count(), "precondition: due after the mount too");
    assert_eq!(up.settle(), Ok(()));
    assert_eq!(up.held_count(), w(0));
    assert!(up.free_blocks() > up.reserve());
    counts_ok(&up);
    assert!(check(&mut up).is_empty());
}

/// A cut after a delete's own commit and before its release superblock:
/// the delete is on the disk, and the mount holds what it freed, since
/// the older superblock still names the tree that has it. So the disk
/// can come up with no more than the reserve free, which no settled
/// state leaves in memory. It recovers at its first changing call, which
/// settles first (`Fs::settle`) and so frees the hold: here an rm of
/// another file, then an ordinary write. Each of 40 one-block files of a two-level tree, on a
/// disk filled until a write was refused, is the deleted one in turn.
#[test]
fn a_cut_before_a_release_comes_up_at_the_reserve_and_recovers() {
    let mut fs = crate::tests::new(243); // a reserve of 9: room for 400 names
    let mut victims = Vec::new();
    for i in 0..400 {
        let name = std::format!("{:0>50}", i * 7919 % 400);
        let mut node = fs.create(ROOT_INO, &cps(&name), T_FILE, MODE_FILE).unwrap();
        if i % 10 == 0 {
            put(&mut fs, node.ino.to_i64(), 0, &[]).unwrap();
            node.size = PAGE;
            fs.iput(&node).unwrap();
            victims.push(name);
        }
        if i % 50 == 0 {
            fs.commit().unwrap();
        }
    }
    let fill = fs.create(ROOT_INO, &cps("fill"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let s = fs.node(fs.root).unwrap();
    assert!(crate::node::level(&fs.store, s).to_i64() >= 1, "precondition: two levels");
    let mut n = 0;
    loop {
        let wrote = put(&mut fs, fill.to_i64(), n, &[]).and_then(|_| {
            let mut node = fs.iget(fill)?;
            node.size = w((n + 1) * layout::PAGE);
            fs.iput(&node)
        });
        if let Err(e) = wrote {
            assert_eq!(e, E_NOSPC, "the fill ended in {e:?}");
            fs.abort();
            break;
        }
        fs.commit().unwrap();
        n += 1;
    }
    let before = fs.store.image();
    let (mut released, mut at_reserve, mut least) = (0, 0, i64::MAX);
    for (k, victim) in victims.iter().enumerate() {
        let other = &victims[(k + 1) % victims.len()];
        let what = std::format!("rm {victim}");
        let mut dry = mounted(&before, &what);
        dry.store.cut_after(usize::MAX, 0);
        let seq = dry.seq;
        dry.unlink(ROOT_INO, &cps(victim)).unwrap();
        dry.commit().unwrap();
        dry.settle().unwrap();
        if dry.seq - seq != w(2) {
            continue; // no release, so no cut before one
        }
        released += 1;
        let mut cut = mounted(&before, &what);
        cut.store.cut_after(dry.store.writes() - 1, 0);
        cut.unlink(ROOT_INO, &cps(victim)).unwrap();
        assert_eq!(cut.commit(), Ok(()), "{what}");
        assert_eq!(cut.settle(), Err(E_IO), "{what}");
        let mut up = mounted(&cut.store.disk_image(), &what);
        assert!(up.resolve(ROOT_INO, &cps(victim)).is_err(), "{what}: the delete is on the disk");
        if up.free_blocks() <= up.reserve() {
            at_reserve += 1;
        }
        least = least.min((up.free_blocks() - up.reserve()).to_i64());
        up.settle().unwrap(); // the first changing call's first step
        assert!(up.free_blocks() > up.reserve(), "{what}: settling freed the hold");
        up.unlink(ROOT_INO, &cps(other)).unwrap_or_else(|e| panic!("{what}, then rm {other}: {e:?}"));
        up.commit().unwrap();
        up.settle().unwrap(); // the write's call settles first, as every changing call
        assert!(up.free_blocks() > up.reserve(), "{what}: the rm's hold freed for the write");
        let mut again = up.create(ROOT_INO, &cps("again"), T_FILE, MODE_FILE).unwrap();
        put(&mut up, again.ino.to_i64(), 0, &[]).unwrap();
        again.size = PAGE;
        up.iput(&again).unwrap();
        up.commit().unwrap();
        counts_ok(&up);
        assert!(check(&mut up).is_empty(), "{what}: {:?}", check(&mut up));
    }
    assert_eq!(released, victims.len(), "precondition: every delete released");
    assert!(at_reserve > 0, "precondition: some cut came up at the reserve");
    std::println!("{at_reserve} of {released} cuts came up with no more than the reserve free, the least {least} beyond it");
}

/// Copy-on-write for file data: an overwrite of a committed block goes
/// to a fresh one, so a cut anywhere in its commit leaves the old block
/// under the old tree or the new block under the new, never new data
/// under the old inode. Written in place, a cut after the data's write
/// and before the superblock's would leave 2s under the old mtime. Both
/// ways a write fills a block: a whole one, from nothing, and a part of
/// one, which checks the old block against its sum and copies it first
/// (write_block's copy_to), so the kept trytes must come through too.
#[test]
fn a_cut_overwrite_is_wholly_old_or_wholly_new() {
    for n in [PAGE_LEN, 100] {
        cut_overwrite(n);
    }
}

/// Overwrite the first `n` trytes of the middle block of a committed
/// file of 1s with 2s, cut after every write of the commit in turn.
fn cut_overwrite(n: usize) {
    let mut fs = Fs::new(MemStore::new(DISK_BLOCKS));
    fs.now = NOW;
    fs.format(w(DISK_BLOCKS as i64)).unwrap();
    let f = fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap().ino;
    for fb in 0..3 {
        put(&mut fs, f.to_i64(), fb, &[1; PAGE_LEN]).unwrap();
    }
    let mut node = fs.iget(f).unwrap();
    node.size = w(3) * PAGE;
    fs.iput(&node).unwrap();
    fs.commit().unwrap();
    let before = fs.store.image();
    let op = Op::Overwrite("/f", 1, 2, n);
    let writes = writes_of(&before, &op);
    let (mut old, mut new) = (0, 0);
    for k in 0..=writes {
        let what = std::format!("{op:?} cut after {k} of {writes}");
        let (result, disk) = cut_run(&before, &op, k, 0);
        assert_eq!(result.is_ok(), k == writes, "{what}");
        let mut fs = mounted(&disk, &what);
        assert!(check(&mut fs).is_empty(), "{what}: {:?}", check(&mut fs));
        let node = fs.iget(f).unwrap();
        // Through read_block, as a reader gets it: a cut must not leave a
        // block whose sum is not its data's.
        let block = |fs: &mut Fs<MemStore>, fb| {
            let s = fs.read_block(f, fb).expect(&what).expect("a block of the file");
            let b = fs.bmap(f, fb).unwrap();
            assert!(fs.store.checked(s));
            fs.store.trytes(b.to_i64())
        };
        for fb in [0, 2] {
            assert!(block(&mut fs, w(fb)).iter().all(|&t| t == 1), "{what}: block {fb} changed");
        }
        let data = block(&mut fs, w(1));
        if data.iter().all(|&t| t == 1) && node.mtime == NOW {
            old += 1;
        } else {
            let (written, kept) = data.split_at(n);
            assert!(
                written.iter().all(|&t| t == 2) && kept.iter().all(|&t| t == 1) && node.mtime == LATER,
                "{what}: neither wholly old nor wholly new"
            );
            new += 1;
        }
    }
    assert_eq!((old, new), (writes, 1), "only the whole commit holds the new block");
}

/// Moving an inline file to a block is one transaction: a cut anywhere
/// in the commit of the write that takes it past INLINE_MAX leaves the
/// old inline file under the old tree or the new block under the new,
/// never both or neither, and the file reads without E_IO either way.
#[test]
fn a_cut_move_to_a_block_is_wholly_old_or_wholly_new() {
    let mut fs = Fs::new(MemStore::new(DISK_BLOCKS));
    fs.now = NOW;
    fs.format(w(DISK_BLOCKS as i64)).unwrap();
    let f = fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap().ino;
    crate::inline_tests::write(&mut fs, f.to_i64(), 0, &[1; 2000]).unwrap();
    fs.commit().unwrap();
    assert!(crate::tests::inline_of(&mut fs, f.to_i64()).is_some(), "precondition: the file is inline");
    let before = fs.store.image();
    let op = Op::WriteAt("/f", 1900, 2, 300);
    let w = writes_of(&before, &op);
    let mut moved = std::vec![1; 1900];
    moved.extend([2; 300]);
    let (mut old, mut new) = (0, 0);
    for k in 0..=w {
        let what = std::format!("{op:?} cut after {k} of {w}");
        let (result, disk) = cut_run(&before, &op, k, 0);
        assert_eq!(result.is_ok(), k == w, "{what}");
        let mut fs = mounted(&disk, &what);
        assert!(check(&mut fs).is_empty(), "{what}: {:?}", check(&mut fs));
        let inline = crate::tests::inline_of(&mut fs, f.to_i64()).is_some();
        let blocks = crate::data_tests::extents(&mut fs, f.to_i64()).len();
        let data = crate::inline_tests::read(&mut fs, f.to_i64()).expect(&what);
        let mtime = fs.iget(f).unwrap().mtime;
        if data == [1; 2000] && inline && blocks == 0 && mtime == NOW {
            old += 1;
        } else {
            assert!(data == moved && !inline && blocks == 1 && mtime == LATER, "{what}: neither wholly old nor wholly new");
            new += 1;
        }
    }
    assert_eq!((old, new), (w, 1), "only the whole commit holds the moved file");
}

/// The script's inline steps do what they are there for: small files
/// inline, a write past INLINE_MAX moving one, a rename and a put
/// replacing inline files, and a value grown by size_value in a leaf
/// with no room, which splits it.
#[test]
fn the_script_keeps_inline_files_moves_one_and_splits_a_leaf_growing_one() {
    let steps = images();
    let after = |op: &str| {
        let i = OPS.iter().position(|o| std::format!("{o:?}") == op).expect(op);
        mounted(&steps[i + 1].0, op)
    };
    let inline = |fs: &mut Fs<MemStore>, p: &str| {
        let ino = fs.resolve(ROOT_INO, &cps(p)).unwrap();
        (crate::tests::inline_of(fs, ino.to_i64()).map(|v| v.len()), crate::data_tests::extents(fs, ino.to_i64()).len())
    };
    let mut fs = after("Put(\"/w\", 2187)");
    assert_eq!(inline(&mut fs, "/w"), (Some(729), 0));
    assert_eq!(inline(&mut fs, "/s"), (Some(34), 0));
    let mut fs = after("WriteAt(\"/s\", 50, 3, 2500)");
    assert_eq!(inline(&mut fs, "/s"), (None, 1), "the write past INLINE_MAX moved /s");
    let mut fs = after("Rename(\"/t\", \"/d/u\")");
    assert_eq!(inline(&mut fs, "/d/u"), (Some(729), 0));
    let mut fs = after("Put(\"/d/u\", 5)");
    assert_eq!(inline(&mut fs, "/d/u"), (Some(2), 0));
    let mut before = after("Put(\"/m17x\", 10)");
    let mut grown = after("WriteAt(\"/m17x\", 10, 7, 2177)");
    assert_eq!(inline(&mut grown, "/m17x"), (Some(729), 0));
    let (was, now) = (crate::reserve_tests::leaves(&mut before).len(), crate::reserve_tests::leaves(&mut grown).len());
    assert_eq!(now, was + 1, "growing /m17x's value split its leaf");
}
