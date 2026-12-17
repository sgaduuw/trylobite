//! fsck [-v]: check the filesystem on the disk, the one the file server
//! has mounted at /, as Unix's fsck does, and say what is wrong with it.
//! The checks are crates/tryfs's checker, the same code as the host's
//! `tools/fs.py check IMAGE`: every node's sum and level, no block used
//! twice, keys in order, entries naming inodes that are there, links and
//! sizes that add up, extents within their files and the disk, every
//! inode reachable from the root, and the superblock's counts.
//!
//! It reads the disk itself, block by block, into its own block windows,
//! and writes nothing: the file server keeps the disk, and only it may
//! call the disk server (docs/kernel.md, The disk), so each block comes
//! through the file server's FS_BLOCK, which reads it from the disk, not
//! from the file server's cache, and serves only root. That works while the file
//! server works on, because the disk is copy-on-write: the tree a
//! superblock names is never written over until a newer superblock is on
//! the disk. So fsck reads the newer of the two superblocks' commits
//! before and after (the superblocks are written in turn, so one alone
//! stays still across every other commit); if it is the same, every block
//! it read was the committed tree's and what it found stands. If the file
//! server committed in between, it checks again, up to three times.
//!
//! With -v it also says how many inodes and blocks are in use. Exit with
//! 0 if the filesystem is sound, 4 if it is not (each problem on
//! standard output, a line each), or 8 if it cannot check: no file
//! server, not root, no filesystem on the disk, a read that failed, or a
//! disk that changed under every try (said on standard error). Those are
//! the BSD and Linux fsck's numbers.
#![no_std]

extern crate alloc;

use alloc::alloc::{Layout, alloc_zeroed};

use trystd::prelude::*;
use trystd::sys::{self, FS, word};
use tryfs::consts::{E_INVAL, E_IO, E_NOBLOCK, E_NOFS, E_PERM};
use tryfs::{Fs, Result, Slot, Store, check};
use trynum::Word;

trystd::main!(run);

const USAGE: &str = "usage: fsck [-v]";
const TRIES: usize = 3;
// Exit codes, as fsck(8)'s.
const SOUND: Word = Word::ZERO;
const UNSOUND: Word = Word::new(4);
const CANNOT: Word = Word::new(8);

unsafe extern "C" {
    // ABI: detrytus docs/rust.md declares lw over `i64`. `Word` is
    // `repr(transparent)` over its `i64`, so the IR is the same, as
    // trysys's lw is; a word loaded is in a word's range.
    #[link_name = "detrytus.lw"]
    fn lw(p: *const u8) -> Word;
}

/// Block windows to read into: the tree needs four at once (tryfs's
/// store.rs); the rest are a cache.
const NS: usize = 6;
const NONE: Word = Word::new(-1);

#[derive(Clone, Copy)]
struct Win {
    block: Word,
    used: Word,
    checked: bool,
    made: bool,
}

/// A read-only store: blocks read from the disk, through the file
/// server, into this process's block windows, the one used least
/// recently replaced.
struct Disk {
    w: [Win; NS],
    clock: Word,
    /// Whether a read failed since the last [`Disk::clear`] for any reason
    /// but E_NOBLOCK, a block past the disk's end: the disk server refused
    /// it (E_IO, E_FAULT, E_INVAL), the file server did (E_PERM, not
    /// root; `denied`), a server was gone (E_NOPROC), or no window could
    /// be had for it. The mount takes a block it cannot read
    /// for a missing superblock, so only this tells a disk that was not
    /// read from one with no filesystem or a damaged one.
    refused: bool,
    /// Whether the refusal was E_PERM: fsck runs as a user who is not root.
    denied: bool,
}

/// Window `k`'s centre, as the disk server takes it.
fn centre(k: usize) -> Word {
    word::V_BLOCK + word::PAGE * sys::len_w(k)
}

impl Disk {
    fn new() -> Disk {
        let w = Win { block: NONE, used: Word::ZERO, checked: false, made: false };
        Disk { w: [w; NS], clock: Word::ZERO, refused: false, denied: false }
    }

    /// Note a failed read: `e` is its error, returned as it is. Only
    /// E_NOBLOCK says something of the disk (it is smaller); every other
    /// error is a read that did not happen.
    fn refuse(&mut self, e: Word) -> tryfs::Error {
        if e != E_NOBLOCK {
            self.refused = true;
        }
        if e == E_PERM {
            self.denied = true;
        }
        e
    }

    /// Forget every block, so that each is read again, and every refusal.
    fn clear(&mut self) {
        self.refused = false;
        self.denied = false;
        for w in self.w.iter_mut() {
            w.block = NONE;
        }
    }
}

impl Store for Disk {
    fn load(&mut self, b: Word) -> Result<Slot> {
        self.clock = self.clock + Word::ONE;
        if let Some(k) = (0..NS).find(|&k| self.w[k].block == b) {
            self.w[k].used = self.clock;
            return Ok(k);
        }
        let k = (0..NS).min_by_key(|&k| self.w[k].used).unwrap_or(0);
        if !self.w[k].made {
            let r = sys::call_w(word::SYS_WINDOW, &[sys::len_w(k)]);
            if r < Word::ZERO {
                return Err(self.refuse(r));
            }
            self.w[k].made = true;
        }
        self.w[k].block = NONE; // nothing, unless the read works
        match FS.call_w(word::FS_BLOCK, &[b, centre(k)]) {
            Ok(r) if r == Word::ZERO => {}
            Ok(r) => return Err(self.refuse(r)),
            Err(e) => return Err(self.refuse(e.raw_os_error().map_or(word::E_IO, |c| Word::new(c.into())))),
        }
        self.w[k] = Win { block: b, used: self.clock, checked: false, made: true };
        Ok(k)
    }

    #[inline(always)]
    fn word(&self, s: Slot, i: usize) -> Word {
        // Above 0: the windows are high in the address space.
        let p = (centre(s) + word::BLOCK_W0).to_usize().unwrap_or(0) as *const u8;
        // SAFETY: p is window s's block, which the disk server filled.
        unsafe { lw(p.wrapping_add(3 * i)) }
    }

    fn forget(&mut self, b: Word) {
        for w in self.w.iter_mut() {
            if w.block == b {
                w.block = NONE;
            }
        }
    }

    fn checked(&self, s: Slot) -> bool {
        self.w[s].checked
    }

    fn set_checked(&mut self, s: Slot) {
        self.w[s].checked = true;
    }

    // Mounting and checking read: nothing below is ever asked of a
    // store that only they use.
    fn zero(&mut self, _b: Word) -> Result<Slot> {
        Err(E_INVAL)
    }

    fn set_word(&mut self, _s: Slot, _i: usize, _w: Word) {}

    fn copy_to(&mut self, _s: Slot, _to: Word) -> Result<Slot> {
        Err(E_INVAL)
    }

    fn set_node(&mut self, _s: Slot) {}

    fn set_seq(&mut self, _seq: Word) {}

    fn flush(&mut self) -> Result<()> {
        Ok(())
    }

    fn discard(&mut self) {}
}

/// What a failed mount means, as well as fsck can say: the checker's
/// finding for E_IO, else the error's own description.
fn why_not(fs: &mut Fs<Disk>, e: tryfs::Error) -> core::result::Result<check::CheckError, &'static str> {
    if e != E_IO {
        return Err(io::Error::from_raw_w(e).description());
    }
    Ok(check::why_not_mounted(fs))
}

/// Write a checker finding and a newline to standard output.
fn say(e: &check::CheckError) {
    let mut out = io::stdout();
    e.describe(&mut |b: &[u8]| {
        let _ = out.write_all(b);
    });
    let _ = out.write_all(b"\n");
}

/// The filesystem, in the heap: its bit sets of blocks are thousands of
/// trytes, more than the stack has room for.
fn filesystem() -> &'static mut Fs<Disk> {
    // SAFETY: Fs<Disk>'s layout has a size above 0, as alloc_zeroed asks.
    let p = unsafe { alloc_zeroed(Layout::new::<Fs<Disk>>()) } as *mut Fs<Disk>;
    if p.is_null() {
        esayln!("fsck: no memory");
        trystd::process::exit_w(CANNOT);
    }
    // SAFETY: p is the zeroed allocation above, sized and aligned for an
    // Fs<Disk> and held by nothing else. The store is written first; the
    // rest is plain data, no pointers, at zero until reset() sets it.
    unsafe {
        (&raw mut (*p).store).write(Disk::new());
        let fs = &mut *p;
        fs.reset();
        fs
    }
}

/// Say why the disk could not be read.
fn unread(d: &Disk) {
    if d.denied {
        esayln!("fsck: only root may read the disk");
    } else {
        esayln!("fsck: cannot read the disk");
    }
}

fn run() -> Word {
    let mut verbose = false;
    for arg in env::args().skip(1) {
        match arg {
            "-v" => verbose = true,
            _ => {
                esayln!(USAGE);
                return CANNOT;
            }
        }
    }
    if FS.pid_w().is_err() {
        esayln!("fsck: no file server");
        return CANNOT;
    }
    let fs = filesystem();
    for _ in 0..TRIES {
        fs.store.clear();
        fs.reset();
        // E_IO is no sound superblock, which the mount below says (a
        // refused read, which the check after it says); any other error
        // is the disk not being read.
        let before = fs.newest_seq();
        if matches!(before, Err(e) if e != E_IO) {
            unread(&fs.store);
            return CANNOT;
        }
        let found = match fs.mount() {
            Ok(()) => Ok(check::check(fs)),
            Err(e) => Err((e, why_not(fs, e))),
        };
        let after = fs.newest_seq();
        // Before anything is said of the disk, the comparison's own read
        // included: a refused block is not a fault in what is on it, nor
        // a commit in between.
        if fs.store.refused {
            unread(&fs.store);
            return CANNOT;
        }
        if after != before {
            continue; // the file server committed: look again
        }
        return match found {
            Err((e, _)) if e == E_NOFS => {
                esayln!("fsck: no filesystem on the disk");
                CANNOT
            }
            Err((_, why)) => {
                match why {
                    Ok(why) => say(&why),
                    Err(text) => sayln!(text),
                }
                UNSOUND
            }
            Ok(bad) => {
                for b in &bad {
                    say(b);
                }
                if verbose {
                    let used = fs.blocks - fs.free_blocks();
                    sayln!(fs.inodes, " inodes, ", used, " of ", fs.blocks, " blocks in use, commit ", fs.seq);
                }
                if bad.is_empty() { SOUND } else { UNSOUND }
            }
        };
    }
    esayln!("fsck: the disk kept changing while it was checked; try again");
    CANNOT
}
