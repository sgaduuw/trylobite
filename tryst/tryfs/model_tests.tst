// crates/tryfs/src/model_tests.rs: the read and write paths against a
// model: random calls on one Fs, so that its caches (the inode, extent
// and inline-place caches) live as long as the file server's do, each
// call then committed, aborted or cut by a power loss and mounted again.
// After every call each file's size and trytes, and a read from a random
// position, must be the model's, and every 200 calls check must find
// nothing wrong. The random read finds its blocks unchecked, so it
// checks each against the sum it is given.
//
// What differs from the Rust:
// - The generator is ternary (common.tst's `Rand`, an LCG modulo 3^27)
//   where the Rust's is xorshift64*, which is binary: the draws differ,
//   the kinds of call and how often each comes do not, and the test
//   still asserts that every way a call ends was taken.
// - The model is no map of Vecs (Tryst has no heap yet, stage 3): each
//   of the six names has a slot of a fixed pool, or none, and a slot
//   holds a file's trytes, FILE_MAX at most. A call's working model
//   shares the slots of the committed one until it changes a file,
//   which it copies first, so that an abort or a cut drops the copy.
// - The model holds a file's trytes three to a word, as a block does,
//   so that a file is compared with it a word at a time where the read
//   gives words; the Rust compares Vecs of trytes. Tryte by tryte, the
//   comparison is most of the test's steps.

use layout::PAGE;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
use layout::E_NOSPC;
use extent::Extent;
use fs::Fs;
use fs::Time;
use inline::Span;
use mem::MemStore;
use mem::join;
use key::trytes;
use store::Store;
use common::new;
use common::ok;
use common::when;
use common::count_names;
use common::extents;
use common::no_extent;
use common::Rand;
use common::EXTENTS;

// The names, f0 to f5; all files are in the root.
const FILES: Word = 6;
// Trytes a file may hold here, and the slots of them. A file holds what
// the model's six names and a call's copies of three of them need.
const FILE_MAX: Word = 27 * PAGE;
const FILE_WORDS: Word = FILE_MAX / 3;
const SLOTS: Word = 12;

// SAFETY, for every use below: the tests run on one hart, and only the
// model reaches these. A slot's trytes past its length are not kept
// zero: a slot is reused as it is, and a write zeroes what it skips.
static mut DATA: [[Word; FILE_WORDS]; SLOTS] = [[0; FILE_WORDS]; SLOTS];
static mut LEN: [Word; SLOTS] = [0; SLOTS];

// Tryte `p` of slot `s`.
fn tryte_of(s: Word, p: Word) -> Tryte {
    // SAFETY: see DATA.
    unsafe { trytes(DATA[s][p / 3])[p % 3] }
}

fn set_tryte(s: Word, p: Word, t: Tryte) {
    // SAFETY: see DATA.
    unsafe {
        let mut w = trytes(DATA[s][p / 3]);
        w[p % 3] = t;
        DATA[s][p / 3] = join(w);
    }
}

// Zero trytes `lo` to `hi` - 1 of slot `s`, a word at a time where they
// cover one.
fn clear(s: Word, lo: Word, hi: Word) {
    let mut p = lo;
    while p < hi {
        if p % 3 == 0 && p + 3 <= hi {
            // SAFETY: see DATA.
            unsafe {
                DATA[s][p / 3] = 0;
            }
            p += 3;
        } else {
            set_tryte(s, p, 0);
            p += 1;
        }
    }
}

// Every file's trytes, by name: the slot each name's file is in, -1 for
// none.
#[derive(Copy, Clone)]
struct Model {
    slot: [Word; FILES],
}

impl Model {
    fn new() -> Model {
        Model { slot: [-1; FILES] }
    }

    fn uses(self, s: Word) -> bool {
        for i in 0..FILES {
            if self.slot[i] == s {
                return true;
            }
        }
        false
    }

    fn len(self, i: Word) -> Word {
        // SAFETY: see DATA.
        unsafe { LEN[self.slot[i]] }
    }

    fn at(self, i: Word, p: Word) -> Tryte {
        tryte_of(self.slot[i], p)
    }
}

// A slot neither model uses, empty.
fn free_slot(a: Model, b: Model) -> Word {
    for s in 0..SLOTS {
        if !a.uses(s) && !b.uses(s) {
            // SAFETY: see DATA.
            unsafe {
                LEN[s] = 0;
            }
            return s;
        }
    }
    panic("tryfs: the model's slots are all in use")
}

// Give name `i` of `working` a slot of its own, a copy of the one it
// shares with `model`, before a change to its file.
fn own(inout working: Model, model: Model, i: Word) {
    let s = working.slot[i];
    if !model.uses(s) {
        return;
    }
    let t = free_slot(working, model);
    // SAFETY: see DATA.
    unsafe {
        for w in 0..(LEN[s] + 2) / 3 {
            DATA[t][w] = DATA[s][w];
        }
        LEN[t] = LEN[s];
    }
    working.slot[i] = t;
}

// Name `i`, `f0` to `f5`.
fn name(i: Word) -> [Tryte; 2] {
    ['f', ('0' as Word + i) as Tryte]
}

// The Rust's Rng::range: a number in `lo..=hi`.
fn range(inout rng: Rand, lo: Word, hi: Word) -> Word {
    lo + rng.below(hi - lo + 1)
}

fn ino_of(inout fs: Fs[MemStore], i: Word) -> Word {
    let n = name(i);
    fs.resolve(ROOT_INO, n[..]).unwrap()
}

// Write `t` at `pos` of file `ino` as a caller does: through write_at, no
// further than a block's end a call, then its size. The Rust's
// inline_tests::write.
fn write(inout fs: Fs[MemStore], ino: Word, pos: Word, t: [Tryte]) -> Result[(), Word] {
    let n = t.len();
    let mut done = 0;
    while done < n {
        let at = pos + done;
        let m = (PAGE - at % PAGE).min(n - done);
        let w = fs.write_at_begin(ino, at, m)?;
        fs.store.set_trytes_at(w.slot, w.at, t[done..done + m]);
        fs.write_at_end(w)?;
        done += m;
    }
    let mut node = fs.iget(ino)?;
    node.size = node.size.max(pos + n);
    fs.iput(node)
}

// Whether `n` trytes of slot `sl` from `pos` are what `span` reads: a
// word at a time where they cover one, tryte by tryte at the ends.
fn span_ok(store: MemStore, span: Span, sl: Word, pos: Word, n: Word) -> bool {
    let mut k = 0;
    match span {
        Span::Zeros => {
            while k < n {
                let p = pos + k;
                if p % 3 == 0 && k + 3 <= n {
                    // SAFETY: see DATA.
                    if unsafe { DATA[sl][p / 3] } != 0 {
                        return false;
                    }
                    k += 3;
                } else {
                    if tryte_of(sl, p) != 0 {
                        return false;
                    }
                    k += 1;
                }
            }
        }
        // A MemStore's slot is its block.
        Span::At(s, t) => {
            // A block or an inline value starts at a word, so the file's
            // words are the block's.
            assert((t - pos) % 3 == 0);
            while k < n {
                let p = pos + k;
                if p % 3 == 0 && k + 3 <= n {
                    // SAFETY: see DATA.
                    if store.word(s, (t + k) / 3) != unsafe { DATA[sl][p / 3] } {
                        return false;
                    }
                    k += 3;
                } else {
                    if store.tryte(s, t + k) != tryte_of(sl, p) {
                        return false;
                    }
                    k += 1;
                }
            }
        }
    }
    true
}

// Whether file `i` of `m` reads, through read_at, as the model says: its
// size and every tryte.
fn file_ok(inout fs: Fs[MemStore], m: Model, i: Word) -> bool {
    let n = name(i);
    let ino = match fs.resolve(ROOT_INO, n[..]) {
        Ok(ino) => ino,
        Err(_) => return false,
    };
    let size = m.len(i);
    if fs.iget(ino).unwrap().size != size {
        return false;
    }
    let mut pos = 0;
    while pos < size {
        let n = (PAGE - pos % PAGE).min(size - pos);
        let span = fs.read_at(ino, pos).unwrap();
        if !span_ok(fs.store, span, m.slot[i], pos, n) {
            return false;
        }
        pos += n;
    }
    true
}

// Whether the files on `fs` are the model's: the Rust's `state(fs) ==
// model`.
fn state_ok(inout fs: Fs[MemStore], m: Model) -> bool {
    let mut files = 0;
    for i in 0..FILES {
        if m.slot[i] >= 0 {
            files += 1;
            if !file_ok(inout fs, m, i) {
                return false;
            }
        }
    }
    count_names(inout fs, ROOT_INO) == files
}

// A read from a random position of a random file, as the file server
// makes one: to the end of the position's block or of the file.
fn read_some(inout fs: Fs[MemStore], inout rng: Rand, m: Model) {
    let mut files: [Word; FILES] = [0; FILES];
    let mut nfiles = 0;
    for i in 0..FILES {
        if m.slot[i] >= 0 && m.len(i) > 0 {
            files[nfiles] = i;
            nfiles += 1;
        }
    }
    if nfiles == 0 {
        return;
    }
    let i = files[range(inout rng, 0, nfiles - 1)];
    let len = m.len(i);
    let pos = range(inout rng, 0, len - 1);
    let n = (PAGE - pos % PAGE).min(len - pos);
    let ino = ino_of(inout fs, i);
    // As if the file's windows had been taken and read again, which a
    // MemStore never does: the read checks the block against the sum the
    // tree or the extent cache gives, so a stale one fails it.
    let mut firsts = [0; EXTENTS];
    let mut es: [Extent; EXTENTS] = [no_extent(); EXTENTS];
    let ne = extents(inout fs, ino, inout firsts, inout es);
    for e in 0..ne {
        for b in es[e].start..es[e].start + es[e].len {
            fs.store.uncheck(b);
        }
    }
    let span = fs.read_at(ino, pos).unwrap();
    assert(span_ok(fs.store, span, m.slot[i], pos, n));
}

// One change to `fs` and to `working` alike; an error is the call's to
// abort, and only E_NOSPC is one a sound filesystem gives here.
fn change(inout fs: Fs[MemStore], inout rng: Rand, inout working: Model, model: Model) -> Result[(), Word] {
    let i = range(inout rng, 0, FILES - 1);
    let nm = name(i);
    if working.slot[i] < 0 {
        fs.create(ROOT_INO, nm[..], T_FILE, MODE_FILE)?;
        working.slot[i] = free_slot(working, model);
        return Ok(());
    }
    let r = range(inout rng, 0, 9);
    if r <= 5 {
        let size = working.len(i);
        let kind = range(inout rng, 0, 4);
        let (pos, n) = if kind == 0 {
            (range(inout rng, 0, 1500), range(inout rng, 1, 300)) // within INLINE_MAX
        } else if kind == 1 {
            (range(inout rng, 1800, 2300), range(inout rng, 1, 500)) // across it
        } else if kind == 2 {
            (range(inout rng, PAGE, 6 * PAGE - 600), range(inout rng, 1, 500)) // a hole before
        } else if kind == 3 {
            (range(inout rng, 0, 7) * PAGE, PAGE) // a whole block
        } else {
            (size, range(inout rng, 1, 400)) // an append
        };
        let mut data: [Tryte; PAGE] = [0; PAGE];
        for k in 0..n {
            data[k] = range(inout rng, -(PAGE / 2), PAGE / 2) as Tryte;
        }
        let ino = ino_of(inout fs, i);
        write(inout fs, ino, pos, data[0..n])?;
        let end = pos + n;
        if end > FILE_MAX {
            panic("tryfs: a file of the model past FILE_MAX");
        }
        own(inout working, model, i);
        let s = working.slot[i];
        // SAFETY: see DATA.
        let len = unsafe { LEN[s] };
        clear(s, len, end);
        let mut k = 0;
        while k < n {
            let p = pos + k;
            if p % 3 == 0 && k + 3 <= n {
                // SAFETY: see DATA.
                unsafe {
                    DATA[s][p / 3] = join([data[k], data[k + 1], data[k + 2]]);
                }
                k += 3;
            } else {
                set_tryte(s, p, data[k]);
                k += 1;
            }
        }
        // SAFETY: see DATA.
        unsafe {
            LEN[s] = len.max(end);
        }
    } else if r == 6 {
        let ino = ino_of(inout fs, i);
        fs.truncate(ino)?;
        working.slot[i] = free_slot(working, model);
    } else if r == 7 {
        fs.unlink(ROOT_INO, nm[..])?;
        working.slot[i] = -1;
    } else {
        let to = range(inout rng, 0, FILES - 1);
        if to != i {
            let tn = name(to);
            fs.rename(ROOT_INO, nm[..], ROOT_INO, tn[..])?;
            working.slot[to] = working.slot[i];
            working.slot[i] = -1;
        }
    }
    Ok(())
}

// Counts of how the calls of a run ended, so that a run is known to have
// taken each way.
struct Ends {
    commits: Word,
    aborts: Word,
    full: Word,
    cuts: Word,
    cuts_landed: Word,
}

fn run(seed: Word, blocks: Word, steps: Word, inout ends: Ends) {
    let mut rng = Rand { seed: seed };
    let mut fs = new(blocks);
    let mut spare = MemStore::new(blocks);
    let mut model = Model::new();
    for step in 0..steps {
        fs.settle().unwrap();
        // How the call ends, chosen first: a power cut is armed before
        // it changes anything, as the store asks.
        let end = range(inout rng, 0, 9);
        let cut = end >= 2 && end <= 3;
        if cut {
            let k = range(inout rng, 0, 6);
            fs.store.cut_after(k, 0);
        }
        let mut working = model;
        let mut failed = 0;
        let calls = range(inout rng, 1, 3);
        for _ in 0..calls {
            if failed == 0 {
                match change(inout fs, inout rng, inout working, model) {
                    Err(e) => failed = e,
                    Ok(_) => read_some(inout fs, inout rng, working),
                }
            }
        }
        if failed != 0 {
            assert_eq(failed, E_NOSPC);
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
            fs.commit().unwrap();
            model = working;
            ends.commits += 1;
        }
        if cut {
            // Mounted again from what reached the disk: afresh, or on the
            // same Fs, caches and all, as the file server mounts again
            // after a refused write.
            spare.assign_disk_image(fs.store);
            if range(inout rng, 0, 1) == 0 {
                fs.reset();
                fs.now = when();
            }
            fs.store.assign(spare);
            fs.mount().unwrap();
        }
        assert(state_ok(inout fs, model));
        read_some(inout fs, inout rng, model);
        if step % 200 == 199 {
            ok(inout fs);
        }
    }
    ok(inout fs);
}

#[test]
fn random_calls_read_back_as_the_model_says() {
    let mut total = Ends { commits: 0, aborts: 0, full: 0, cuts: 0, cuts_landed: 0 };
    let runs = [(1, 20), (2, 20), (3, 20), (4, 60)];
    for r in 0..4 {
        let (seed, blocks) = runs[r];
        run(seed, blocks, 2000, inout total);
    }
    // Every way a call ends was taken: a run that never filled its disk
    // or never had a cut land would test less than it says.
    assert(total.commits > 0 && total.aborts > 0 && total.full > 0);
    assert(total.cuts_landed > 0 && total.cuts > total.cuts_landed);
}
