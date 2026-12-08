//! The read and write paths against a model: random calls on one Fs,
//! so that its caches (the inode, extent and inline-place caches) live
//! as long as the file server's do, each call then committed, aborted
//! or cut by a power loss and mounted again. After every call each
//! file's size and trytes, and a read from a random position, must be
//! the model's, and every 200 calls check must find nothing wrong. The
//! random read finds its blocks unchecked, so it checks each against
//! the sum it is given.

use std::collections::BTreeMap;
use std::string::String;
use std::vec::Vec;

use crate::data_tests::extents;
use crate::fs::{Fs, Time};
use crate::inline::Span;
use crate::inline_tests::{read, write};
use crate::consts::*;
use crate::layout;
use crate::mem::MemStore;
use crate::tests::{cps, names, new, ok, w};

/// Every file's trytes, by name; all files are in the root.
type Model = BTreeMap<String, Vec<i64>>;

const NAMES: [&str; 6] = ["f0", "f1", "f2", "f3", "f4", "f5"];
const NOW: Time = Time { secs: w(1_800_000_000), nanos: w(5) };

/// xorshift64*: deterministic, so that a failing seed fails again.
struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 >> 12;
        self.0 ^= self.0 << 25;
        self.0 ^= self.0 >> 27;
        self.0.wrapping_mul(0x2545_f491_4f6c_dd1d)
    }

    /// A number in `lo..=hi`.
    fn range(&mut self, lo: i64, hi: i64) -> i64 {
        lo + (self.next() % (hi - lo + 1) as u64) as i64
    }

    fn pick<'a>(&mut self, of: &[&'a str]) -> &'a str {
        of[self.range(0, of.len() as i64 - 1) as usize]
    }
}

fn ino_of(fs: &mut Fs<MemStore>, name: &str) -> i64 {
    (fs.resolve(ROOT_INO, &cps(name)).unwrap_or_else(|e| panic!("{name}: {e:?}"))).to_i64()
}

/// Every file on `fs` and its trytes, read through read_at.
fn state(fs: &mut Fs<MemStore>) -> Model {
    let mut out = Model::new();
    for name in names(fs, ROOT_INO.to_i64()) {
        let ino = ino_of(fs, &name);
        out.insert(name, read(fs, ino).unwrap());
    }
    out
}

/// A read from a random position of a random file, as the file server
/// makes one: to the end of the position's block or of the file.
fn read_some(fs: &mut Fs<MemStore>, rng: &mut Rng, model: &Model, what: &str) {
    let files: Vec<&str> = model.iter().filter(|(_, d)| !d.is_empty()).map(|(n, _)| n.as_str()).collect();
    if files.is_empty() {
        return;
    }
    let name = rng.pick(&files);
    let data = &model[name];
    let pos = rng.range(0, data.len() as i64 - 1);
    let n = (layout::PAGE - pos % layout::PAGE).min(data.len() as i64 - pos) as usize;
    let ino = ino_of(fs, name);
    let want = &data[pos as usize..pos as usize + n];
    // As if the file's windows had been taken and read again, which a
    // MemStore never does: the read checks the block against the sum the
    // tree or the extent cache gives, so a stale one fails it.
    for (_, e) in extents(fs, ino) {
        for b in e.start.to_i64()..(e.start + e.len).to_i64() {
            fs.store.uncheck(b as usize);
        }
    }
    match fs.read_at(w(ino), w(pos)).unwrap_or_else(|e| panic!("{what}: read {name} at {pos}: {e:?}")) {
        Span::Zeros => assert!(want.iter().all(|&t| t == 0), "{what}: {name} at {pos} read as zeros"),
        // A MemStore's slot is its block.
        Span::At(s, i) => assert_eq!(&fs.store.trytes(s as i64)[i..i + n], want, "{what}: {name} at {pos}"),
    }
}

/// One change to `fs` and to `model` alike; an error is the call's to
/// abort, and only E_NOSPC is one a sound filesystem gives here.
fn change(fs: &mut Fs<MemStore>, rng: &mut Rng, model: &mut Model) -> crate::Result<()> {
    let name = rng.pick(&NAMES);
    let have = model.contains_key(name);
    if !have {
        fs.create(ROOT_INO, &cps(name), T_FILE, MODE_FILE)?;
        model.insert(name.into(), Vec::new());
        return Ok(());
    }
    match rng.range(0, 9) {
        0..=5 => {
            let size = model[name].len() as i64;
            let (pos, n) = match rng.range(0, 4) {
                0 => (rng.range(0, 1500), rng.range(1, 300)),            // within INLINE_MAX
                1 => (rng.range(1800, 2300), rng.range(1, 500)),         // across it
                2 => (rng.range(layout::PAGE, 6 * layout::PAGE - 600), rng.range(1, 500)), // a hole before
                3 => (rng.range(0, 7) * layout::PAGE, layout::PAGE),     // a whole block
                _ => (size, rng.range(1, 400)),                          // an append
            };
            let trytes: Vec<i64> = (0..n).map(|_| rng.range(-(layout::PAGE / 2), layout::PAGE / 2)).collect();
            let ino = ino_of(fs, name);
            write(fs, ino, pos, &trytes)?;
            let data = model.get_mut(name).unwrap();
            let end = (pos + n) as usize;
            if data.len() < end {
                data.resize(end, 0);
            }
            data[pos as usize..end].copy_from_slice(&trytes);
        }
        6 => {
            let ino = ino_of(fs, name);
            fs.truncate(w(ino))?;
            model.get_mut(name).unwrap().clear();
        }
        7 => {
            fs.unlink(ROOT_INO, &cps(name))?;
            model.remove(name);
        }
        _ => {
            let to = rng.pick(&NAMES);
            if to != name {
                fs.rename(ROOT_INO, &cps(name), ROOT_INO, &cps(to))?;
                let data = model.remove(name).unwrap();
                model.insert(to.into(), data);
            }
        }
    }
    Ok(())
}

/// Counts of how the calls of a run ended, so that a run is known to
/// have taken each way.
#[derive(Default, Debug)]
struct Ends {
    commits: usize,
    aborts: usize,
    full: usize,
    cuts: usize,
    cuts_landed: usize,
}

fn run(seed: u64, blocks: usize, steps: usize) -> Ends {
    let mut rng = Rng(seed);
    let mut fs = new(blocks);
    let mut model = Model::new();
    let mut ends = Ends::default();
    for step in 0..steps {
        let what = std::format!("seed {seed}, {blocks} blocks, call {step}");
        fs.settle().unwrap_or_else(|e| panic!("{what}: settle: {e:?}"));
        // How the call ends, chosen first: a power cut is armed before
        // it changes anything, as the store asks.
        let end = rng.range(0, 9);
        let cut = (2..=3).contains(&end);
        if cut {
            fs.store.cut_after(rng.range(0, 6) as usize, 0);
        }
        let mut working = model.clone();
        let mut failed = None;
        for _ in 0..rng.range(1, 3) {
            if let Err(e) = change(&mut fs, &mut rng, &mut working) {
                failed = Some(e);
                break;
            }
            read_some(&mut fs, &mut rng, &working, &what);
        }
        if let Some(e) = failed {
            assert_eq!(e, E_NOSPC, "{what}");
            fs.abort();
            ends.full += 1;
        } else if end <= 1 {
            fs.abort();
            ends.aborts += 1;
        } else if cut {
            // The disk holds the call whole if the commit said Ok, else
            // nothing of it.
            if fs.commit().is_ok() {
                model = working;
                ends.cuts_landed += 1;
            }
            ends.cuts += 1;
        } else {
            fs.commit().unwrap_or_else(|e| panic!("{what}: commit: {e:?}"));
            model = working;
            ends.commits += 1;
        }
        if cut {
            // Mounted again from what reached the disk: afresh, or on the
            // same Fs, caches and all, as the file server mounts again
            // after a refused write.
            let disk = fs.store.disk_image();
            if rng.range(0, 1) == 0 {
                fs = Fs::new(MemStore::from_image(&disk).unwrap());
                fs.now = NOW;
            } else {
                fs.store = MemStore::from_image(&disk).unwrap();
            }
            fs.mount().unwrap_or_else(|e| panic!("{what}: mount after a cut: {e:?}"));
        }
        assert_eq!(state(&mut fs), model, "{what}");
        read_some(&mut fs, &mut rng, &model, &what);
        if step % 200 == 199 {
            ok(&mut fs);
        }
    }
    ok(&mut fs);
    ends
}

#[test]
fn random_calls_read_back_as_the_model_says() {
    let mut total = Ends::default();
    for (seed, blocks) in [(1, 20), (2, 20), (3, 20), (4, 60)] {
        let ends = run(seed, blocks, 2000);
        std::println!("seed {seed}, {blocks} blocks: {ends:?}");
        total.commits += ends.commits;
        total.aborts += ends.aborts;
        total.full += ends.full;
        total.cuts += ends.cuts;
        total.cuts_landed += ends.cuts_landed;
    }
    // Every way a call ends was taken: a run that never filled its disk
    // or never had a cut land would test less than it says.
    assert!(total.commits > 0 && total.aborts > 0 && total.full > 0, "{total:?}");
    assert!(total.cuts_landed > 0 && total.cuts > total.cuts_landed, "{total:?}");
}
