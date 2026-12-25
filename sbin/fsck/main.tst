// fsck [-v]: check the filesystem on the disk, the one the file server has
// mounted at /, as Unix's fsck does, and say what is wrong with it. The
// checks are tryst/tryfs's check.tst: every node's sum and level, no block
// used twice, keys in order, entries naming inodes that are there, links and
// sizes that add up, extents within their files and the disk, every inode
// reachable from the root, and the superblock's counts.
//
// It reads the disk itself, block by block, and writes nothing: the file
// server keeps the disk, and only it may call the disk server (docs/kernel.md,
// The disk), so each block comes through the file server's FS_BLOCK, which
// reads it from the disk, not from the file server's cache, and serves only
// root. That works while the file server works on, because the disk is
// copy-on-write: the tree a superblock names is never written over until a
// newer superblock is on the disk. So fsck reads the newer of the two
// superblocks' commits before and after (the superblocks are written in turn,
// so one alone stays still across every other commit); if it is the same,
// every block it read was the committed tree's and what it found stands. If
// the file server committed in between, it checks again, up to three times.
//
// With -v it also says how many inodes and blocks are in use. Exit with 0 if
// the filesystem is sound, 4 if it is not (each problem on standard output, a
// line each), or 8 if it cannot check: no file server, not root, no
// filesystem on the disk, a read that failed, or a disk that changed under
// every try (said on standard error). Those are the BSD and Linux fsck's
// numbers.

mod disk;

use disk::Disk;
use layout::E_IO;
use layout::E_NOFS;
use layout::E_PERM;
use tryfs::check;
use tryfs::check::CheckError;
use tryfs::fs::Fs;
use trystd::block;
use trystd::env;
use trystd::error;
use trystd::io;
use trystd::io::Out;

const TRIES: Word = 3;
// Exit codes, as fsck(8)'s.
const SOUND: Word = 0;
const UNSOUND: Word = 4;
const CANNOT: Word = 8;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    for i in 1..args.count() {
        if !args.at(i).same("-v") {
            io::eprint("usage: fsck [-v]");
            return CANNOT;
        }
    }
    if !block::served() {
        io::eprint("fsck: no file server");
        return CANNOT;
    }
    let mut fs = Fs::new(Disk::new());
    for _ in 0..TRIES {
        fs.store.clear();
        fs.reset();
        // E_IO is no sound superblock, which the mount says, or a refused
        // read, which is said below.
        let before = fs.newest_seq();
        let mounted = fs.mount();
        let found = match mounted {
            Ok(_) => check::check(inout fs),
            Err(E_IO) => Vec::of([check::why_not_mounted(inout fs)][..]),
            Err(_) => Vec::new(),
        };
        let after = fs.newest_seq();
        // Before anything is said of the disk, the comparison's own read
        // included: a refused block is not a fault in what is on it, nor a
        // commit in between.
        if let Some(e) = fs.store.refused {
            io::eprint(if e == E_PERM { "fsck: only root may read the disk" } else { "fsck: cannot read the disk" });
            return CANNOT;
        }
        if after == before {
            return say(fs, mounted, found[..], args.count() > 1);
        }
    }
    io::eprint("fsck: the disk kept changing while it was checked; try again");
    CANNOT
}

// Say what was found of the filesystem, and how the mount went: the exit code.
fn say(fs: Fs[Disk], mounted: Result[(), Word], found: [CheckError], verbose: bool) -> Word {
    let mut out = Out::to(io::STDOUT);
    for e in found {
        out.str(e.text().text());
        out.put('\n');
    }
    match mounted {
        Ok(_) => if verbose {
            let used = fs.blocks - fs.free_blocks();
            write(inout out, "{} inodes, {} of {} blocks in use, commit {}\n", fs.inodes, used, fs.blocks, fs.seq);
        },
        Err(E_IO) => {}
        Err(E_NOFS) => {
            io::eprint("fsck: no filesystem on the disk");
            return CANNOT;
        }
        Err(e) => {
            error::say(inout out, e);
            out.put('\n');
        }
    }
    let _ = out.flush();
    if mounted.is_ok() && found.len() == 0 { SOUND } else { UNSOUND }
}
