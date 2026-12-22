// The file server (docs/filesystem.md) in Tryst: the Rust server's lib.rs
// (servers/fsd/src, removed 2026-12-22) ported, built as a section of the
// kernel image (tools/server.py). Its entry is fsd_main, which
// servers/fsd/fsd.s calls. "The Rust" in these files is that server, the
// shape a port kept or left, and why. A process that owns
// the filesystem on the disk and answers other processes' calls to open,
// read, write, make and remove its files and directories. The filesystem
// itself is tryst/tryfs, the port of crates/tryfs; this is the protocol
// around it (FS_PROTOCOL, include/layout.s) and the store under it, the
// block windows (win.tst).
//
// It registers as "fs" before it takes its first call, and takes one call
// at a time. Each call is a transaction: it changes the tree in fresh
// blocks and commits before the reply, so a call that is answered is on
// the disk, and one that fails leaves the disk as it was.
//
// An open file is a record here whose index is a handle: open gives the
// caller a kernel descriptor for it (SYS_RESERVE before it changes
// anything, SYS_FILL once the change is on the disk), and reading,
// writing, seeking and listing come as descriptor calls (IO_ operations)
// from whoever holds a copy. The record goes when the kernel says no
// descriptor names it any more (NOTE_CLOSED). Each process's current
// directory is kept here too, and dropped when the kernel says the
// process ended (NOTE_ENDED).
//
// /dev is kept here, in memory: an empty directory on the disk, whose
// names come from a table of the devices their servers registered, never
// from the disk. init takes the devices descriptor (FS_DEVICES, once, as
// this server's parent), grants each device's server a descriptor for its
// one name (IO_GRANT), and the server registers it with that (IO_MKDEV).
// Nothing else can be made there, so output sent to a device whose server
// is not running fails rather than fill the disk. An open of a device is
// checked against its mode here and passed to its server (SYS_PASS), which
// gives the descriptor.
//
// Where the Rust lends a value to a closure inside tryfs (`with_inode`,
// `walk_path_with`, `note_read`, `write_at`), tryst/tryfs has its own
// shape (ops.tst and inline.tst say why), and the calls here follow it:
// a cache slot read in place, a `Search`, a `Clock`, and a write begun
// and ended around the copy.

mod sys;
mod mode;
mod who;
mod win;

use tryfs::fs::Fs;
use tryfs::fs::Inode;
use tryfs::fs::Time;
use tryfs::inline::Span;
use tryfs::key::Key;
use tryfs::key::NAME_LEN;
use tryfs::ops::Clock;
use tryfs::ops::Last;
use tryfs::ops::Search;
use tryfs::ops::is_dots;
use tryfs::tree::Item;
use tryfs::layout::BLOCK_T0;
use tryfs::layout::BRK_QUERY;
use tryfs::layout::CR_EGID;
use tryfs::layout::CR_EUID;
use tryfs::layout::CR_GROUPS;
use tryfs::layout::CR_NGROUPS;
use tryfs::layout::CR_RUID;
use tryfs::layout::DE_INO;
use tryfs::layout::EXEC_HEAD;
use tryfs::layout::EXEC_MAGIC;
use tryfs::layout::EX_LEN;
use tryfs::layout::E_ACCES;
use tryfs::layout::E_BADF;
use tryfs::layout::E_BUSY;
use tryfs::layout::E_EXIST;
use tryfs::layout::E_FAULT;
use tryfs::layout::E_INVAL;
use tryfs::layout::E_IO;
use tryfs::layout::E_ISDIR;
use tryfs::layout::E_MFILE;
use tryfs::layout::E_NAMETOOLONG;
use tryfs::layout::E_NOENT;
use tryfs::layout::E_NOEXEC;
use tryfs::layout::E_NOFS;
use tryfs::layout::E_NOMEM;
use tryfs::layout::E_NOPROC;
use tryfs::layout::E_NOROOM;
use tryfs::layout::E_NOTDIR;
use tryfs::layout::E_PERM;
use tryfs::layout::FROM_KERNEL;
use tryfs::layout::FS_BLOCK;
use tryfs::layout::FS_CHDIR;
use tryfs::layout::FS_CHMOD;
use tryfs::layout::FS_CHOWN;
use tryfs::layout::FS_DEVICES;
use tryfs::layout::FS_GETCWD;
use tryfs::layout::FS_MKDIR;
use tryfs::layout::FS_OPEN;
use tryfs::layout::FS_PROTOCOL;
use tryfs::layout::FS_RENAME;
use tryfs::layout::FS_RMDIR;
use tryfs::layout::FS_SPAWN;
use tryfs::layout::FS_SPAWNAS;
use tryfs::layout::FS_STAT;
use tryfs::layout::FS_STATFS;
use tryfs::layout::FS_UMASK;
use tryfs::layout::FS_UNLINK;
use tryfs::layout::FS_UTIMES;
use tryfs::layout::INODES_PER_BLOCK;
use tryfs::layout::IO_GRANT;
use tryfs::layout::IO_LSEEK;
use tryfs::layout::IO_MKDEV;
use tryfs::layout::IO_READ;
use tryfs::layout::IO_READDIR;
use tryfs::layout::IO_WRITE;
use tryfs::layout::KEEP_ID;
use tryfs::layout::K_EXTENT;
use tryfs::layout::LOADW_ABANDON;
use tryfs::layout::MAY_EXEC;
use tryfs::layout::MAY_READ;
use tryfs::layout::MAY_WRITE;
use tryfs::layout::MODE_MAX;
use tryfs::layout::MODE_SETGID;
use tryfs::layout::MODE_SETUID;
use tryfs::layout::MODE_STICKY;
use tryfs::layout::NAME_MAX;
use tryfs::layout::NFILE;
use tryfs::layout::NGROUPS;
use tryfs::layout::NHANDLE;
use tryfs::layout::NOTE_CLOSED;
use tryfs::layout::NOTE_ENDED;
use tryfs::layout::NO_BLOCK;
use tryfs::layout::NO_INO;
use tryfs::layout::NPROC;
use tryfs::layout::NWIN;
use tryfs::layout::O_APPEND;
use tryfs::layout::O_CREAT;
use tryfs::layout::O_RDONLY;
use tryfs::layout::O_TRUNC;
use tryfs::layout::O_WRONLY;
use tryfs::layout::PAGE;
use tryfs::layout::PATH_MAX;
use tryfs::layout::PI_PARENT;
use tryfs::layout::PI_STATE;
use tryfs::layout::RA_GID;
use tryfs::layout::RA_UID;
use tryfs::layout::ROOT_INO;
use tryfs::layout::ROOT_UID;
use tryfs::layout::RUNAS;
use tryfs::layout::SA_ARGS;
use tryfs::layout::SA_N;
use tryfs::layout::SA_RUNAS;
use tryfs::layout::SEEK_CUR;
use tryfs::layout::SEEK_END;
use tryfs::layout::SEEK_SET;
use tryfs::layout::SF_BFREE;
use tryfs::layout::SF_BLOCKS;
use tryfs::layout::SF_IFREE;
use tryfs::layout::SF_INODES;
use tryfs::layout::SPAWNAS;
use tryfs::layout::STAT;
use tryfs::layout::STATFS;
use tryfs::layout::ST_ATIME;
use tryfs::layout::ST_BLOCKS;
use tryfs::layout::ST_BTIME;
use tryfs::layout::ST_CTIME;
use tryfs::layout::ST_GID;
use tryfs::layout::ST_INO;
use tryfs::layout::ST_LINKS;
use tryfs::layout::ST_MODE;
use tryfs::layout::ST_MTIME;
use tryfs::layout::ST_SIZE;
use tryfs::layout::ST_TYPE;
use tryfs::layout::ST_UID;
use tryfs::layout::SYS_BRK;
use tryfs::layout::SYS_COPYIN;
use tryfs::layout::SYS_COPYOUT;
use tryfs::layout::SYS_FILL;
use tryfs::layout::SYS_GETCRED;
use tryfs::layout::SYS_GETPID;
use tryfs::layout::SYS_GIVE;
use tryfs::layout::SYS_LOADW;
use tryfs::layout::SYS_NAME;
use tryfs::layout::SYS_PASS;
use tryfs::layout::SYS_PROC;
use tryfs::layout::SYS_RECEIVE;
use tryfs::layout::SYS_REGISTER;
use tryfs::layout::SYS_REPLY;
use tryfs::layout::SYS_RESERVE;
use tryfs::layout::SYS_SPAWNAS;
use tryfs::layout::T_DEV;
use tryfs::layout::T_DIR;
use tryfs::layout::T_FILE;
use tryfs::layout::UMASK_DEFAULT;
use tryfs::layout::UMASK_MAX;
use tryfs::layout::UTIME_NOW;
use tryfs::layout::UTIME_OMIT;
use mode::SPECIAL;
use mode::TWO_32;
use who::Who;
use win::Windows;

// Code points: '.' and '/'.
const DOT: Tryte = 46;
const SLASH: Tryte = 47;

const NF: Word = NFILE;
const NP: Word = NPROC;
const PATH: Word = PATH_MAX + 1;
const NG: Word = NGROUPS;
const WORD_MAX: Word = 3812798742493;

// The handles past the files': the devices descriptor's, then one for
// each device name granted, to NHANDLE.
const H_DEVICES: Word = NF;
const NDEV: Word = NHANDLE - NF - 1;
// Code points in a device's name.
const DEV_NAME: Word = 27;
// The permission bits a device may have, 0o777.
const DEV_PERMS: Word = 511;
// /dev's mode when this server makes it, 0o755.
const DEV_DIR_MODE: Word = 493;
// MAY_READ and MAY_WRITE: two different bits, so their sum is both.
const MAY_READ_WRITE: Word = MAY_READ + MAY_WRITE;

// The words of the run-as buffer (sys::runas(), an FS_SPAWNAS record)
// that hold its RA_ record, every one an id.
const IDS_START: Word = SA_RUNAS / 3;
const IDS_END: Word = (SA_RUNAS + RUNAS) / 3;

// A device's inode number, as stat and a listing give it: past every
// inode a disk can have (FS_MAX_BLOCKS blocks of INODES_PER_BLOCK each is
// under 3^15), one for each slot.
fn dev_ino(k: Word) -> Word {
    14348907 + k // 3^15
}

// A word as the Rust's `to_usize` reads it on detrytus's 32-bit target:
// None for a negative word or one past 32 bits. Where the Rust takes a
// word a caller or the kernel gave as an index, and treats one that is
// no usize apart.
fn as_index(w: Word) -> Option[Word] {
    if w >= 0 && w < TWO_32 { Some(w) } else { None }
}

// A device in /dev: a name granted, and the server that registered it.
#[derive(Copy, Clone)]
struct Dev {
    len: Word, // 0 when the slot is free
    name: [Tryte; DEV_NAME],
    server: Word, // its server's process + 1; 0 until it registers
    mode: Word,
    size: Word, // what its server says stat should report, or 0
    time: Time,
}

impl Dev {
    fn free() -> Dev {
        Dev { len: 0, name: [0; DEV_NAME], server: 0, mode: 0, size: 0, time: Time { secs: 0, nanos: 0 } }
    }

    // Whether this is device `name`.
    fn named(self, name: [Tryte]) -> bool {
        if self.len != name.len() {
            return false;
        }
        // name's positions, which are this name's too: `all` takes its
        // iterator inout, which a range (0..self.len) cannot be, as it is
        // neither a place nor can be bound to one.
        let mut each = name.indices();
        each.all(fn(i) self.name[i] == name[i])
    }
}

// Where a directory's listing has got to.
#[derive(Copy, Clone, Eq)]
enum Cursor {
    Dot,
    DotDot,
    First,
    After,
}

#[derive(Copy, Clone)]
struct File {
    ino: Word, // NO_INO when the record is free
    pos: Word,
    flags: Word,
    cursor: Cursor,
    after: Key,
}

// What a call on an open file needs of it, without its directory
// cursor's key, which is big to copy.
#[derive(Copy, Clone)]
struct Basics {
    ino: Word,
    pos: Word,
    flags: Word,
}

fn closed() -> File {
    File { ino: NO_INO, pos: 0, flags: 0, cursor: Cursor::Dot, after: Key::empty() }
}

// An address a caller gave, moved by `off`: past a word's end it wraps,
// as the machine's add does, to an address the kernel refuses with
// E_FAULT, as any bad one.
fn moved(at: Word, off: Word) -> Word {
    at.wrapping_add(off)
}

// Whether a directory may be searched on a path's walk: the caller may
// run it (the Rust's closure for walk_path_with).
struct MayExec {
    who: Who,
}

impl Search for MayExec {
    fn may(self, dir: Inode) -> bool {
        self.who.may(dir, MAY_EXEC)
    }
}

// The time of day, asked of the kernel only when tryfs wants it (the
// Rust's closure for note_read).
struct Now {}

impl Clock for Now {
    fn now(inout self) -> Time {
        now()
    }
}

struct Server {
    fs: Fs[Windows],
    files: [File; NF],
    cwd: [Word; NP], // each process's current directory; NO_INO for the root
    // Each process's file creation mask. Set to UMASK_DEFAULT in server()
    // rather than zero meaning the default: zero is a real mask, and would
    // leave every process's files open to all.
    umask: [Word; NP],
    caller: Word,
    whose: Word,
    who: Who,
    // The call's words after its operation.
    a: [Word; 3],
    // Where a write leaves its file's position: (handle, position),
    // applied by serve once the write's commit lands, since a write the
    // disk refused did not happen and must not move it.
    moved: Option[(Word, Word)],
    // Where a read, a seek or a listing leaves its file: (handle,
    // position, the listing's cursor if it moves), applied by serve only
    // once the reply has reached the caller. Such a call changes nothing
    // on the disk, so what it did happen is its answer: a caller ended
    // before it, and the descriptor's other holders must find the file
    // where it was. Not `moved`: a write has happened once its commit
    // lands, answered or not.
    taken: Option[(Word, Word, Option[Cursor])],
    // The key a listing's cursor moves after, with `taken`.
    listed: Key,
    // FS_BLOCK's page, which the disk reads a block into for fsck: its
    // centre, or 0 until the first FS_BLOCK takes one from the heap.
    raw: Word,
    // The devices in /dev, a slot for each name granted.
    devs: [Dev; NDEV],
    // /dev's inode, once init has taken the devices descriptor
    // (`dev_set`): its names come from `devs`.
    dev_ino: Word,
    dev_set: bool,
    // Whether init has taken the devices descriptor: it is given once.
    devices_given: bool,
    // The call was passed to a device's server, which answers it.
    passed: bool,
    // The record's last word, laid out last (abi.md 1.2), so that its
    // address says how much heap the record takes.
    end: Word,
}

// The server's state, a few pages (the sets of which blocks are in use, a
// record for each of NFILE files and a directory for each of NPROC
// processes), in its heap rather than its image, where those words would
// take pages, and so twice as many of RAM. brk gives zeroed pages, but a
// Tryst `false` is not zero (abi.md 1.1), so every field is written here
// before the record is used: Fs::reset sets Fs's but its store and its
// sets of blocks, whose words zero is the empty set of.
fn server() -> *mut Server {
    let start = sys::call(SYS_BRK, [BRK_QUERY][..]); // the heap's start
    if as_index(start).is_none() {
        sys::exit(E_NOMEM); // no address: no heap
    }
    // A word-aligned record is centred on a multiple of 3, its first tryte
    // one below (abi.md 1.2): the first such centre past the heap's start.
    let at = (start + 3) / 3 * 3;
    let p = at as *mut Server;
    // SAFETY: only the address of the record's last word is taken, which
    // reads nothing; brk then gives the heap up to the tryte past it and
    // never takes it back, so p is a Server's room, mapped, writable and
    // aligned, for the rest of the server's life. The server has one
    // thread and calls this once, so nothing else reaches it.
    unsafe {
        let end = builtin::addr((*p).end) as Word + 2;
        if sys::call(SYS_BRK, [end][..]) < 0 {
            sys::exit(E_NOMEM);
        }
        (*p).fs.store = Windows::new();
        (*p).fs.reset();
        for k in 0..NF {
            (*p).files[k] = closed();
        }
        for k in 0..NP {
            (*p).cwd[k] = NO_INO;
            (*p).umask[k] = UMASK_DEFAULT;
        }
        (*p).caller = 0;
        (*p).whose = 0;
        (*p).who = Who::zeroed();
        (*p).a = [0; 3];
        (*p).moved = None;
        (*p).taken = None;
        (*p).listed = Key::empty();
        (*p).raw = 0;
        for k in 0..NDEV {
            (*p).devs[k] = Dev::free();
        }
        (*p).dev_ino = 0;
        (*p).dev_set = false;
        (*p).devices_given = false;
        (*p).passed = false;
        (*p).end = 0;
    }
    p
}

// A path, as code points.
struct Path {
    len: Word,
    c: [Tryte; PATH],
}

impl Path {
    fn new() -> Path {
        Path { len: 0, c: [0; PATH] }
    }

    fn cps(self) -> [Tryte] from self {
        self.c[0..self.len]
    }
}

// Where in its file block a position is: the word's remainder.
fn in_block(pos: Word) -> Word {
    pos % PAGE
}

// Whether call `op` only reads: it changes nothing but now and then an
// access time, which is its own best-effort commit (Server::accessed).
// Such a call takes no time stamp and does not settle.
fn reads_only(op: Word) -> bool {
    op == IO_READ || op == IO_LSEEK || op == IO_READDIR || op == FS_STAT || op == FS_GETCWD || op == FS_STATFS || op == FS_BLOCK
}

// The time of day, as tryfs keeps it.
fn now() -> Time {
    let (secs, nanos) = sys::clock();
    Time { secs: secs, nanos: nanos }
}

// Word `offset / 3` of the words buffer at `out`: a stat or statfs field.
fn put(out: Word, offset: Word, w: Word) {
    sys::set_word(out, offset / 3, w);
}

// A time's two words, at `offset` and the word after.
fn put_time(out: Word, offset: Word, t: Time) {
    put(out, offset, t.secs);
    put(out, offset + 3, t.nanos);
}

// The mode an access asks for: read, write, or both.
fn want_of(access: Word) -> Word {
    if access == O_RDONLY {
        MAY_READ
    } else if access == O_WRONLY {
        MAY_WRITE
    } else {
        MAY_READ_WRITE
    }
}

// The text "fsd", "fs" and "dev" as code points, the first two ended
// with 0 for the kernel, which reads them in place.
static FSD_NAME: [Tryte; 4] = [102, 115, 100, 0];
static FS_NAME: [Tryte; 3] = [102, 115, 0];

// Zeros for a hole's trytes to be copied from.
static ZEROS: [Tryte; 729] = [0; 729];

// Start here (servers/fsd/fsd.s): register, then answer calls for ever.
// The disk comes as DISK_FD, inherited from init, which checked the disk
// server's protocol when it registered; without it every disk call fails,
// and there is no filesystem. A second file server finds the name taken,
// and leaves with why.
pub fn fsd_main() {
    let srv = server();
    // SAFETY: only the addresses of two statics are taken, which the
    // kernel reads up to their 0.
    let (me, fs) = unsafe { (builtin::addr(FSD_NAME[0]) as Word, builtin::addr(FS_NAME[0]) as Word) };
    sys::call(SYS_NAME, [me][..]);
    let r = sys::call(SYS_REGISTER, [fs, FS_PROTOCOL][..]);
    if r < 0 {
        sys::exit(r);
    }
    loop {
        // SAFETY: srv is the server's record, which server() made and
        // nothing else reaches.
        unsafe { (*srv).serve() };
    }
}

impl Server {
    // Take one call or notice and answer it.
    fn serve(inout self) {
        let who = sys::call0(SYS_RECEIVE);
        let op = sys::more(0);
        self.a = [sys::more(1), sys::more(2), sys::more(3)];
        if who == FROM_KERNEL {
            let x = self.a[0];
            self.notice(op, x);
            return;
        }
        self.caller = who;
        self.whose = sys::more(4);
        if op >= 0 || op == IO_WRITE {
            // A file call: whom it is for. A write is the one descriptor
            // call that also needs it, for it clears setuid and setgid for
            // anyone but root, and that is the process writing now, not
            // whoever opened the descriptor or called last. Other
            // descriptor calls were checked when the file was opened.
            if let Err(e) = self.whom() {
                sys::call(SYS_REPLY, [self.caller, e][..]);
                return;
            }
        }
        // The time, for what the call changes.
        if !reads_only(op) {
            self.stamp();
        }
        self.moved = None;
        self.taken = None;
        self.passed = false;
        let mut result = self.call(op);
        if result.is_ok() {
            if let Err(e) = self.fs.commit() {
                // All or nothing here too, not only in the crate: a call
                // that returns Ok without mounting again (lseek) commits
                // next, and must find nothing of this one.
                self.fs.abort();
                result = Err(e);
            } else {
                let m = self.moved;
                if let Some((h, pos)) = m {
                    self.files[h].pos = pos;
                }
            }
        } else {
            self.fs.abort();
        }
        // A block that failed its sum is named in the kernel log, where an
        // operator looks, since the caller hears only E_IO. The crate only
        // sets bad_block, so it is set back here after every call: a later
        // E_IO from the disk itself must not name this one.
        if self.fs.bad_block != NO_BLOCK {
            if result == Err(E_IO) {
                sys::bad_sum(self.fs.bad_block);
            }
            self.fs.bad_block = NO_BLOCK;
        }
        if self.passed {
            return; // the device's server answers it
        }
        let answer = match result {
            Ok(v) => v,
            Err(e) => e,
        };
        if sys::call(SYS_REPLY, [self.caller, answer][..]) == 0 && result.is_ok() {
            self.take();
        }
    }

    // Move the file a read, a seek or a listing staged in `taken`, now that
    // its caller has the answer.
    fn take(inout self) {
        let taken = self.taken;
        if let Some((h, pos, cursor)) = taken {
            self.files[h].pos = pos;
            if let Some(next) = cursor {
                if next == Cursor::After {
                    self.files[h].after = self.listed;
                }
                self.files[h].cursor = next;
            }
        }
    }

    // Learn whom the call is for: its process's ids, which also own what
    // the call makes.
    fn whom(inout self) -> Result[(), Word] {
        let buf = sys::words();
        if sys::call(SYS_GETCRED, [self.whose, buf + CR_RUID][..]) != 0 {
            return Err(E_NOPROC);
        }
        // The kernel's count, 0 to NGROUPS: a count no index is is none.
        let ngroups = as_index(sys::word(buf, CR_NGROUPS / 3)).unwrap_or(0).min(NG);
        let mut groups: [Word; NG] = [0; NG];
        for k in 0..ngroups {
            groups[k] = sys::word(buf, (CR_GROUPS + 3 * k) / 3);
        }
        let uid = sys::word(buf, CR_EUID / 3);
        let gid = sys::word(buf, CR_EGID / 3);
        self.who = Who { uid: uid, gid: gid, ngroups: ngroups, groups: groups };
        self.fs.owner = (uid, gid);
        Ok(())
    }

    // Take the time of day as the call's.
    fn stamp(inout self) {
        self.fs.now = now();
    }

    // The file was read: bring its access time up if it is due
    // (relatime), taking the time only then, and commit it on its own. It
    // cannot fail: the read has delivered its data, so whatever stops the
    // time (a full disk, a disk refusing the commit) drops it rather than
    // turn the read into an error (Fs::note_read).
    fn accessed(inout self, ino: Word) {
        let mut clock = Now {};
        self.fs.note_read(ino, inout clock);
    }

    // A handle no descriptor names any more: its file is closed. A process
    // ended: forget its current directory and its umask.
    fn notice(inout self, what: Word, x: Word) {
        if as_index(x).is_none() {
            return;
        }
        if what == NOTE_CLOSED && x < NF {
            self.files[x].ino = NO_INO;
        } else if what == NOTE_ENDED && x < NP {
            self.cwd[x] = NO_INO;
            self.umask[x] = UMASK_DEFAULT;
            // Its devices are gone from /dev with it.
            let server = x + 1;
            for inout d in self.devs[..] {
                if d.server == server {
                    d.server = 0;
                }
            }
        }
    }

    fn call(inout self, op: Word) -> Result[Word, Word] {
        if op < 0 {
            return self.io(op);
        }
        if op == FS_BLOCK {
            // The disk as it is: no mount, which fsck may find fails.
            return self.block();
        }
        self.enter(op)?;
        // Operations are constants of layout.tst: compared, since a name in
        // a pattern would bind.
        if op == FS_OPEN {
            self.open()
        } else if op == FS_STAT {
            self.stat()
        } else if op == FS_SPAWN {
            self.spawnf()
        } else if op == FS_SPAWNAS {
            self.spawnfas()
        } else if op == FS_UNLINK {
            self.unlink()
        } else if op == FS_MKDIR {
            self.mkdir()
        } else if op == FS_RMDIR {
            self.rmdir()
        } else if op == FS_CHDIR {
            self.chdir()
        } else if op == FS_GETCWD {
            self.getcwd()
        } else if op == FS_STATFS {
            self.statfs()
        } else if op == FS_RENAME {
            self.rename()
        } else if op == FS_UTIMES {
            self.utimes()
        } else if op == FS_CHMOD {
            self.chmod()
        } else if op == FS_CHOWN {
            self.chown()
        } else if op == FS_UMASK {
            self.umask()
        } else if op == FS_DEVICES {
            self.devices()
        } else {
            Err(E_INVAL)
        }
    }

    // A descriptor call, from a descriptor this server gave: the handle in
    // the first word.
    fn io(inout self, op: Word) -> Result[Word, Word] {
        let h = self.a[0];
        if h >= H_DEVICES && h < NHANDLE {
            return self.dev_io(op, h);
        }
        if h < 0 || h >= NF || self.files[h].ino == NO_INO {
            return Err(E_BADF);
        }
        if op == IO_LSEEK {
            return self.lseek(h);
        }
        self.enter(op)?;
        if op == IO_READ {
            self.read(h)
        } else if op == IO_WRITE {
            self.write(h)
        } else if op == IO_READDIR {
            self.readdir(h)
        } else {
            Err(E_INVAL)
        }
    }

    // Make sure the disk holds a filesystem, mounting it the first time:
    // E_NOFS if it does not. A call that may change it settles first
    // (Fs::settle): the release a delete's commit left due is written
    // before this call changes anything, so a disk that refuses it fails
    // this call with nothing done, and the delete's own answer, given when
    // its commit landed, stays true.
    fn enter(inout self, op: Word) -> Result[(), Word] {
        if !self.fs.mounted {
            if let Err(e) = self.fs.mount() {
                return Err(if e == E_IO || e == E_NOMEM { e } else { E_NOFS });
            }
        }
        if !reads_only(op) {
            self.fs.settle()?;
        }
        Ok(())
    }

    // The caller's process's current directory.
    fn cwd(self) -> Word {
        let p = self.whose;
        if p >= 0 && p < NP && self.cwd[p] != NO_INO { self.cwd[p] } else { ROOT_INO }
    }

    // The caller's process's umask.
    fn mask(self) -> Word {
        let p = self.whose;
        if p >= 0 && p < NP { self.umask[p] } else { UMASK_DEFAULT }
    }

    // The mode a new file or directory gets: what the caller asked for
    // less the umask. Checked only where a name is about to be made, so
    // that an old caller's junk register, or the argument of an open of a
    // file already there, never fails a call. The mask holds only the
    // 0o777 bits, so a special bit asked for survives it.
    fn new_mode(self, asked: Word) -> Result[Word, Word] {
        if asked < 0 || asked > MODE_MAX {
            return Err(E_INVAL);
        }
        Ok(mode::without(asked, self.mask()))
    }

    // Make `name` in `dir`, a file or directory (`typ`), asked for with mode
    // `asked`: the one path of open's O_CREAT and mkdir, so that the group
    // and the setgid bit are decided once. The mode goes through new_mode
    // (the umask). The name's group is the directory's if that is setgid,
    // else the caller's; a directory made in a setgid one is setgid too
    // (after the umask, which cannot reach the bit); and a file asked for
    // with the bit loses it unless the caller may keep it
    // (Who::keeps_setgid). The group goes through Fs's `owner`, put back
    // after, so tryfs and the host tool stay as they are.
    fn make(inout self, dir: Inode, name: [Tryte], typ: Word, asked: Word) -> Result[Inode, Word] {
        let mut m = self.new_mode(asked)?;
        let inherit = mode::has_one(dir.mode, MODE_SETGID);
        // The caller's group is fs.owner's, which whom() set.
        let gid = if inherit { dir.gid } else { self.fs.owner.1 };
        if typ == T_DIR && inherit {
            m = mode::with(m, MODE_SETGID);
        }
        if mode::has_one(m, MODE_SETGID) && !self.who.keeps_setgid(gid, typ == T_DIR) {
            m = mode::without_one(m, MODE_SETGID);
        }
        let owner = self.fs.owner;
        self.fs.owner = (owner.0, gid);
        let made = self.fs.create(dir.ino, name, typ, m);
        self.fs.owner = owner;
        made
    }

    // Copy the path at `src` in the caller's memory: E_FAULT if it is not
    // all there, E_NAMETOOLONG if it has no 0 within PATH_MAX + 1 trytes.
    fn path_in(inout self, src: Word, inout out: Path) -> Result[(), Word] {
        let buf = sys::pathbuf();
        let mut n = PATH;
        if sys::call(SYS_COPYIN, [self.caller, src, buf, PATH][..]) != 0 {
            // It may end near the end of the caller's memory: a tryte at a
            // time, up to its 0.
            n = 0;
            loop {
                let theirs = moved(src, n);
                if sys::call(SYS_COPYIN, [self.caller, theirs, buf + n, 1][..]) != 0 {
                    return Err(E_FAULT);
                }
                if tryte_at(n) == 0 {
                    break;
                }
                n += 1;
                if n == PATH {
                    return Err(E_NAMETOOLONG);
                }
            }
        }
        for i in 0..n {
            let c = tryte_at(i);
            if c == 0 {
                out.len = i;
                return Ok(());
            }
            out.c[i] = c;
        }
        Err(E_NAMETOOLONG)
    }

    // The call's path argument `k`, followed up to its last name.
    fn last(inout self, k: Word, inout path: Path) -> Result[Last, Word] {
        let src = self.a[k];
        self.path_in(src, inout path)?;
        let cwd = self.cwd();
        let search = MayExec { who: self.who };
        self.fs.walk_path_with(cwd, path.cps(), search)
    }

    // The inode the call's path argument `k` names.
    fn resolve(inout self, k: Word) -> Result[Word, Word] {
        let mut path = Path::new();
        let last = self.last(k, inout path)?;
        match self.dev_of(last, path) {
            // A device is no inode: what runs, enters or changes one
            // cannot have it.
            Some(dev) => Err(if dev.is_none() { E_NOENT } else { E_PERM }),
            None => self.ino_of(last, path),
        }
    }

    // The inode `last` names in `path`.
    fn ino_of(inout self, last: Last, path: Path) -> Result[Word, Word] {
        if last.start == last.end {
            return Ok(last.dir); // the root, or a path of slashes
        }
        let dir = self.fs.iget(last.dir)?;
        self.fs.lookup(dir, path.c[last.start..last.end])?.ok_or(E_NOENT)
    }

    // --- /dev -----------------------------------------------------------

    // For a path whose last name is in /dev, the slot of the device it
    // names: Some(None) for a name no server has registered, which is
    // nothing, whatever the disk keeps there. None for any other path.
    fn dev_of(self, last: Last, path: Path) -> Option[Option[Word]] {
        if !self.dev_set || last.dir != self.dev_ino || last.start == last.end {
            return None;
        }
        let name = path.c[last.start..last.end];
        Some(self.devs[..].position(fn(d) d.server != 0 && d.named(name)))
    }

    // E_PERM for a name in /dev: nothing but a registered device is there,
    // and nothing makes, removes or renames one.
    fn not_in_dev(self, last: Last) -> Result[(), Word] {
        if self.dev_set && last.dir == self.dev_ino && last.start != last.end {
            return Err(E_PERM);
        }
        Ok(())
    }

    // devices(): the devices descriptor, to this server's parent (init)
    // alone, once. /dev is made then if the disk has none: root's, 0o755.
    fn devices(inout self) -> Result[Word, Word] {
        if self.devices_given || self.whose != self.parent()? {
            return Err(E_PERM);
        }
        let root = self.fs.iget(ROOT_INO)?;
        let name: [Tryte; 3] = [100, 101, 118]; // dev
        // The Rust's match guard (an inode that is a directory) as a test
        // in the arm, which Tryst has no guard for.
        let ino = match self.fs.lookup(root, name[..])? {
            Some(ino) => {
                if !self.fs.iget(ino)?.is_dir() {
                    return Err(E_NOTDIR);
                }
                ino
            }
            None => {
                let owner = self.fs.owner;
                self.fs.owner = (ROOT_UID, 0);
                let made = self.fs.create(ROOT_INO, name[..], T_DIR, DEV_DIR_MODE);
                self.fs.owner = owner;
                made?.ino
            }
        };
        self.fs.commit()?;
        let fd = sys::call(SYS_GIVE, [self.caller, H_DEVICES][..]);
        if fd < 0 {
            return Err(fd);
        }
        self.dev_ino = ino;
        self.dev_set = true;
        self.devices_given = true;
        Ok(fd)
    }

    // This server's parent, the process the devices descriptor is for.
    fn parent(self) -> Result[Word, Word] {
        let me = sys::call0(SYS_GETPID);
        let buf = sys::words();
        if sys::call(SYS_PROC, [me, buf + PI_STATE][..]) != 0 {
            return Err(E_PERM);
        }
        Ok(sys::word(buf, PI_PARENT / 3))
    }

    // A call on the devices descriptor (IO_GRANT) or on a name's grant
    // (IO_MKDEV).
    fn dev_io(inout self, op: Word, h: Word) -> Result[Word, Word] {
        if h == H_DEVICES {
            return if op == IO_GRANT { self.grant() } else { Err(E_INVAL) };
        }
        if op != IO_MKDEV {
            return Err(E_INVAL);
        }
        let m = self.a[1];
        let size = self.a[2];
        if m < 0 || m > DEV_PERMS || size < 0 {
            return Err(E_INVAL);
        }
        let server = self.whose + 1;
        let k = h - H_DEVICES - 1;
        if self.devs[k].server != 0 && self.devs[k].server != server {
            return Err(E_BUSY);
        }
        self.devs[k].server = server;
        self.devs[k].mode = m;
        self.devs[k].size = size;
        self.devs[k].time = now();
        Ok(0)
    }

    // grant(name): a descriptor for registering device `name`, its slot
    // taken now (the same slot for a name granted again).
    fn grant(inout self) -> Result[Word, Word] {
        let mut path = Path::new();
        let src = self.a[1];
        self.path_in(src, inout path)?;
        let name = path.cps();
        if name.len() == 0 || name.len() > DEV_NAME || is_dots(name) || name.any(fn(c) c == SLASH) {
            return Err(E_INVAL);
        }
        let k = match self.devs[..].position(fn(d) d.len != 0 && d.named(name)) {
            Some(k) => k,
            None => self.devs[..].position(fn(d) d.len == 0).ok_or(E_NOROOM)?,
        };
        if self.devs[k].len == 0 {
            self.devs[k].len = name.len();
            for i in 0..name.len() {
                self.devs[k].name[i] = name[i];
            }
        }
        let fd = sys::call(SYS_GIVE, [self.caller, H_DEVICES + 1 + k][..]);
        if fd < 0 {
            return Err(fd);
        }
        Ok(fd)
    }

    // Open device `k`, checked against its mode as a file's is, by passing
    // the call to its server, which gives the descriptor and answers. Its
    // server ended since: E_NOENT, as it is gone.
    fn open_dev(inout self, k: Word, access: Word, flags: Word) -> Result[Word, Word] {
        let d = self.devs[k];
        if !self.who.may_as(d.mode, ROOT_UID, 0, false, want_of(access)) {
            return Err(E_ACCES);
        }
        if sys::call(SYS_PASS, [self.caller, d.server - 1, flags, 0][..]) != 0 {
            return Err(E_NOENT);
        }
        self.passed = true;
        Ok(0)
    }

    // stat for device `k`: T_DEV, root's, the size its server registered
    // (0 if none), its registration's time.
    fn stat_dev(inout self, k: Word, to: Word) -> Result[Word, Word] {
        let d = self.devs[k];
        let out = sys::words();
        for i in 0..STAT / 3 {
            sys::set_word(out, i, 0);
        }
        put(out, ST_INO, dev_ino(k));
        put(out, ST_TYPE, T_DEV);
        put(out, ST_LINKS, 1);
        put(out, ST_MODE, d.mode);
        put(out, ST_UID, ROOT_UID);
        put(out, ST_SIZE, d.size);
        put_time(out, ST_ATIME, d.time);
        put_time(out, ST_MTIME, d.time);
        put_time(out, ST_CTIME, d.time);
        put_time(out, ST_BTIME, d.time);
        self.copy_out(out + ST_INO - 1, moved(to, ST_INO - 1), STAT)?;
        Ok(0)
    }

    // The next entry of /dev's listing from position `pos`: the registered
    // devices, in slot order, after . and .. (positions 0 and 1); a device
    // at slot k leaves the listing at k + 3.
    fn readdir_dev(inout self, h: Word, pos: Word) -> Result[Word, Word] {
        let first = as_index(pos - 2).unwrap_or(0);
        // The Rust's (first..NDEV).find(..), as a loop: `find` takes its
        // iterator inout, which a range is not (neither a place nor can be
        // bound to one), so the gap is `find` on a temporary range.
        let mut found: Option[Word] = None;
        let mut k = first;
        while found.is_none() && k < NDEV {
            if self.devs[k].server != 0 {
                found = Some(k);
            }
            k += 1;
        }
        let k = match found {
            Some(k) => k,
            None => return Ok(0),
        };
        let d = self.devs[k];
        let mut name: [Tryte; NAME_LEN + 1] = [0; NAME_LEN + 1];
        for i in 0..d.len {
            name[i] = d.name[i];
        }
        let buf = out_trytes(name[..]);
        let to = self.a[1];
        self.copy_out(buf, to, NAME_MAX + 1)?;
        self.taken = Some((h, k + 3, None));
        Ok(dev_ino(k))
    }

    // E_ACCES unless the caller may write in directory `dir`: add, remove
    // or rename a name there.
    fn writable(inout self, dir: Word) -> Result[Inode, Word] {
        let d = self.fs.iget(dir)?;
        self.who.check(d, MAY_WRITE)?;
        Ok(d)
    }

    // The caller may remove (or rename) `ino` from directory `dir`, which
    // it may write in: unless the directory is sticky, where only the
    // file's owner, the directory's or root may (E_PERM, as Unix's).
    fn removable(inout self, dir: Inode, ino: Word) -> Result[(), Word] {
        if !mode::has_one(dir.mode, MODE_STICKY) || self.who.owns(dir) {
            return Ok(());
        }
        let node = self.fs.iget(ino)?;
        if self.who.owns(node) { Ok(()) } else { Err(E_PERM) }
    }

    fn basics(self, h: Word) -> Basics {
        Basics { ino: self.files[h].ino, pos: self.files[h].pos, flags: self.files[h].flags }
    }

    // E_BUSY if some process has inode `ino` open or as its current
    // directory: a descriptor or a directory must not name a gone inode.
    fn busy(self, ino: Word) -> Result[(), Word] {
        if self.dev_set && ino == self.dev_ino {
            return Err(E_BUSY); // /dev, which init's devices are in
        }
        if self.files[..].any(fn(f) f.ino == ino) || self.cwd[..].any(fn(d) d == ino) {
            return Err(E_BUSY);
        }
        Ok(())
    }

    // Copy `n` trytes from `src` here to `to` in the caller's memory:
    // E_FAULT if they do not all fit there.
    fn copy_out(self, src: Word, to: Word, n: Word) -> Result[(), Word] {
        if sys::call(SYS_COPYOUT, [self.caller, src, to, n][..]) != 0 {
            return Err(E_FAULT);
        }
        Ok(())
    }

    // --- the FS_ calls ---------------------------------------------------

    // open(path, flags, mode): the caller's lowest free descriptor, at the
    // start of the file or directory, for reading, writing or both (flags
    // mod 3). O_CREAT makes an empty file if the name is free, O_TRUNC
    // empties a file opened for writing, and O_APPEND writes at the end
    // each time. A file O_CREAT makes has the mode in a5 less the umask
    // (E_INVAL outside 0..=MODE_MAX, only when it is made). A directory
    // opens for reading only. An open that fails has made and emptied
    // nothing: the descriptor is reserved before the work and filled after
    // its commit, last.
    fn open(inout self) -> Result[Word, Word] {
        let h = self.files[..].position(fn(f) f.ino == NO_INO).ok_or(E_MFILE)?;
        // Four trits: the access, then O_CREAT, O_TRUNC and O_APPEND, each
        // 0 or 1. Word division, the machine's own.
        let flags = self.a[1];
        if flags < 0 || flags >= O_APPEND * 3 {
            return Err(E_INVAL);
        }
        if (flags / O_CREAT) % 3 > 1 || (flags / O_TRUNC) % 3 > 1 {
            return Err(E_INVAL);
        }
        // The caller's descriptor, kept for it before anything changes, so
        // that no free one is E_MFILE with nothing done. Any error from here
        // on is answered, and the answer frees it.
        let fd = sys::call(SYS_RESERVE, [self.caller][..]);
        if fd < 0 {
            return Err(fd);
        }
        let access = flags % 3;
        let creat = (flags / O_CREAT) % 3 == 1;
        let trunc = (flags / O_TRUNC) % 3 == 1;
        let mut path = Path::new();
        let mut made = false;
        let last = self.last(0, inout path)?;
        if let Some(dev) = self.dev_of(last, path) {
            // A device, or no file at all: nothing is made in /dev, so
            // output sent to a device nobody serves fails here.
            return self.open_dev(dev.ok_or(E_NOENT)?, access, flags);
        }
        let ino = if creat {
            let name = path.c[last.start..last.end];
            if name.len() == 0 {
                last.dir // the root, which is there
            } else {
                let dir = self.fs.iget(last.dir)?;
                match self.fs.lookup(dir, name)? {
                    Some(ino) => ino,
                    None => {
                        self.who.check(dir, MAY_WRITE)?;
                        let asked = self.a[2];
                        made = true;
                        self.make(dir, name, T_FILE, asked)?.ino
                    }
                }
            }
        } else {
            self.ino_of(last, path)?
        };
        let node = self.fs.iget(ino)?;
        if node.is_dir() && access != O_RDONLY {
            return Err(E_ISDIR);
        }
        if !made {
            // One the call made is the caller's to read and write, as on
            // Unix, whatever the mode.
            self.who.check(node, want_of(access))?;
        }
        if !node.is_dir() && access != O_RDONLY && trunc && !made && node.size > 0 {
            self.fs.truncate(ino)?;
            let special = mode::has_one(node.mode, MODE_SETUID) || mode::has_one(node.mode, MODE_SETGID);
            if !self.who.root() && special {
                // The same rule as write: emptying a file is changing it.
                let mut emptied = self.fs.iget(ino)?;
                emptied.mode = mode::without(emptied.mode, SPECIAL);
                self.fs.iput(emptied)?;
            }
        }
        // On the disk before the caller has a descriptor for it.
        self.fs.commit()?;
        // Last: nothing after the fill can fail before the reply (serve's
        // commit finds nothing to write), so a caller holding the
        // descriptor has the whole open. E_NOPROC if the caller's process
        // ended meanwhile: the open is on the disk, and nobody holds it.
        let filled = sys::call(SYS_FILL, [self.caller, fd, h][..]);
        if filled < 0 {
            return Err(filled);
        }
        self.files[h] = File { ino: ino, pos: 0, flags: flags, cursor: Cursor::Dot, after: Key::empty() };
        Ok(fd)
    }

    // stat(path, buffer): what path names, as the ST_ words at the buffer.
    fn stat(inout self) -> Result[Word, Word] {
        let to = self.a[1];
        aligned(to)?;
        let mut path = Path::new();
        let last = self.last(0, inout path)?;
        if let Some(dev) = self.dev_of(last, path) {
            return self.stat_dev(dev.ok_or(E_NOENT)?, to);
        }
        let ino = self.ino_of(last, path)?;
        let node = self.fs.iget(ino)?;
        let blocks = self.blocks_of(ino)?;
        let out = sys::words();
        for i in 0..STAT / 3 {
            sys::set_word(out, i, 0);
        }
        put(out, ST_INO, ino);
        put(out, ST_TYPE, node.typ);
        put(out, ST_LINKS, node.links);
        put(out, ST_SIZE, node.size);
        put(out, ST_MODE, node.mode);
        put(out, ST_UID, node.uid);
        put(out, ST_GID, node.gid);
        put_time(out, ST_ATIME, node.atime);
        put_time(out, ST_MTIME, node.mtime);
        put_time(out, ST_CTIME, node.ctime);
        put_time(out, ST_BTIME, node.btime);
        put(out, ST_BLOCKS, blocks);
        self.copy_out(out + ST_INO - 1, moved(to, ST_INO - 1), STAT)?;
        Ok(0)
    }

    // The data blocks inode `ino` has.
    fn blocks_of(inout self, ino: Word) -> Result[Word, Word] {
        let mut it = Item::new();
        let mut n = 0;
        let mut k = Key::extent(ino, -1);
        while self.fs.seek(k, true, inout it)? && it.key.ino() == ino && it.key.kind() == K_EXTENT {
            // A length is the disk's word, unchecked by the seek: damage
            // can make it anything, and a sum of words wraps. No file has
            // more blocks than the disk, so n stays within fs.blocks (at
            // most FS_MAX_BLOCKS), and a length past what is left is E_IO.
            let len = it.value[EX_LEN];
            if len < 0 || len > self.fs.blocks - n {
                return Err(E_IO);
            }
            n += len;
            k = it.key;
        }
        Ok(n)
    }

    // spawnf(path, args, n): spawn as the caller, the record its arguments
    // with every id KEEP_ID.
    fn spawnf(inout self) -> Result[Word, Word] {
        let runas = sys::runas();
        sys::set_word(runas, SA_ARGS / 3, self.a[1]);
        sys::set_word(runas, SA_N / 3, self.a[2]);
        for k in IDS_START..IDS_END {
            sys::set_word(runas, k, KEEP_ID);
        }
        self.spawn()
    }

    // spawnfas(path, how): spawnf, with the arguments and the ids to run
    // the child as in the record at how (SA_ words, the ids an RA_ record
    // at SA_RUNAS), which only a root caller may name: svcd starts each
    // service wholly as its own user so. The record is read and checked
    // before the path is looked up, so a call that fails starts nothing.
    fn spawnfas(inout self) -> Result[Word, Word] {
        let src = self.a[1];
        aligned(src)?;
        // Into the run-as buffer whole, so that its RA_ record is the one
        // the kernel reads, with no copying of fields.
        let buf = sys::runas();
        let theirs = moved(src, SA_ARGS - 1);
        if sys::call(SYS_COPYIN, [self.caller, theirs, buf - 1, SPAWNAS][..]) != 0 {
            return Err(E_FAULT);
        }
        // Every id before any is used, as the kernel checks its record: a
        // bad one is E_INVAL whoever asks. The server is root to the
        // kernel, so the kernel's spawnas would take any id from it:
        // whether the caller may name one is asked here.
        let mut named = false;
        for k in IDS_START..IDS_END {
            let id = sys::word(buf, k);
            if id < KEEP_ID {
                return Err(E_INVAL);
            }
            named = named || id != KEEP_ID;
        }
        if named && !self.who.root() {
            return Err(E_PERM);
        }
        self.spawn()
    }

    // Start the program file path names as the caller's child, with the
    // arguments (SA_N trytes at SA_ARGS in the caller's memory) and the ids
    // (each KEEP_ID to keep the caller's) of the FS_SPAWNAS record in the
    // run-as buffer, which spawnf or spawnfas has filled. A file of any
    // length: its blocks go through the windows NWIN at a time, the first
    // lot to spawnas and each next to loadw, until the child has its whole
    // image and starts. The child starts in the caller's current
    // directory.
    fn spawn(inout self) -> Result[Word, Word] {
        let ino = self.resolve(0)?;
        let node = self.fs.iget(ino)?;
        if node.is_dir() {
            return Err(E_ACCES); // as Unix says for a directory
        }
        self.who.check(node, MAY_EXEC)?;
        if node.size < EXEC_HEAD {
            return Err(E_NOEXEC);
        }
        // A setuid program runs as its owner and a setgid one in its file's
        // group, whatever user and group it was asked to run as, as a Unix
        // exec after setresuid would: the real ids are what was asked (the
        // caller's for spawnf), the supplementary groups the caller's.
        let runas = sys::runas();
        if mode::has_one(node.mode, MODE_SETUID) {
            sys::set_word(runas, (SA_RUNAS + RA_UID) / 3, node.uid);
        }
        if mode::has_one(node.mode, MODE_SETGID) {
            sys::set_word(runas, (SA_RUNAS + RA_GID) / 3, node.gid);
        }
        // The first block is checked like any read (damage would pass for a
        // file that is no program, unlogged), and read straight into window
        // 0, where the first lot wants it, so that it is read and summed
        // once, not again by the lot. read_into asks that the window not be
        // dirty: nothing is yet, as this call has changed nothing and every
        // call before it committed or was aborted. A file with no block 0
        // may be an inline program: its value goes to window 0 instead, so
        // that the header is read from window 0 whatever holds the file.
        let (first, sum) = self.fs.bmap_sum(ino, 0)?;
        let inline = first == NO_BLOCK;
        if inline {
            self.inline_lot(ino)?;
        } else {
            self.fs.store.read_into(first, 0)?;
            self.fs.check_data(0, first, sum)?;
        }
        let magic = self.fs.store.word(0, 0);
        let size = self.fs.store.word(0, 1); // EXEC_SIZE
        // Not size + EXEC_HEAD: a damaged size near a word's end would wrap.
        if magic != EXEC_MAGIC || size < 0 || size > node.size - EXEC_HEAD {
            return Err(E_NOEXEC);
        }
        let end = size + EXEC_HEAD; // the file's trytes that matter
        // The access time goes first, committed or dropped: the windows are
        // about to hold the program, so none may be dirty.
        self.accessed(ino);
        let mut child = E_NOPROC;
        let mut fb = 0; // the next block to hand over
        loop {
            // The blocks the trytes still to come take, NWIN at most: the
            // ceiling of rest / PAGE as (rest - 1) / PAGE + 1, which cannot
            // wrap, where rest + PAGE - 1 does for an end near the largest
            // word (a damaged size). rest is at least 1 at every turn: end
            // is at least EXEC_HEAD at the first, and after it fb's blocks
            // end before the kernel's left, which the check below holds to
            // 1 to end.
            let rest = end - fb * PAGE;
            let n = ((rest - 1) / PAGE + 1).min(NWIN);
            // An inline program is at most INLINE_MAX trytes: one lot of one
            // window, copied again since the access time's commit may have
            // taken window 0.
            let got = if inline { self.inline_lot(ino) } else { self.lot(ino, fb, n) };
            if let Err(e) = got {
                // A child waiting for the rest would wait for good: the
                // kernel ends one only when its loader ends, and this server
                // does not. It is given up as nobody's child, since the
                // caller hears only the error and never its number, and its
                // slot and pages go back once it ends.
                if child >= 0 {
                    sys::call(SYS_LOADW, [child, LOADW_ABANDON][..]);
                }
                return Err(e);
            }
            let left = if fb == 0 {
                // spawnas reads the ids from memory, so they sit in a buffer
                // of their own: words() is the out-buffer of every node sum
                // and stat, and a read in between would have overwritten
                // them.
                let args = [0, self.caller, sys::word(runas, SA_ARGS / 3), sys::word(runas, SA_N / 3), runas + SA_RUNAS];
                child = sys::call(SYS_SPAWNAS, args[..]);
                if child < 0 {
                    return Err(child);
                }
                let p = self.whose;
                let here = if p >= 0 && p < NP { self.cwd[p] } else { NO_INO };
                // A process number, 0 to NPROC - 1: the slots are found by
                // index, and one no index is has none.
                if child < NP {
                    self.cwd[child] = here;
                    self.umask[child] = self.mask();
                }
                sys::more(0) // a1: the trytes of its image still to come
            } else {
                sys::call(SYS_LOADW, [child][..])
            };
            if left <= 0 {
                // Started, or killed before it had all of it (its parent
                // hears how it ended, as of any child).
                return Ok(child);
            }
            // The kernel's count is of the header's EXEC_SIZE, so below end.
            // One past it would put fb before the file, and the next count
            // wrong: given up, as a lot that fails.
            if left > end {
                sys::call(SYS_LOADW, [child, LOADW_ABANDON][..]);
                return Err(E_IO);
            }
            fb = (end - left) / PAGE; // the kernel took whole windows
        }
    }

    // Read the `n` blocks of program file `ino` from file block `fb` into
    // windows 0 to n - 1, each checked against its sum before the kernel
    // takes it, so that a damaged program never runs. Every block and sum
    // is looked up first, an extent a lookup: the lookups may use any
    // window.
    fn lot(inout self, ino: Word, fb: Word, n: Word) -> Result[(), Word] {
        let mut blocks: [Word; NWIN] = [NO_BLOCK; NWIN];
        let mut sums: [Word; NWIN] = [0; NWIN];
        self.fs.bmap_sums(ino, fb, inout blocks[0..n], inout sums[0..n])?;
        if blocks[0..n].any(fn(b) b == NO_BLOCK) {
            return Err(E_NOEXEC); // a hole: not one the tools make
        }
        for k in 0..n {
            self.fs.store.read_into(blocks[k], k)?;
            self.fs.check_data(k, blocks[k], sums[k])?;
        }
        Ok(())
    }

    // Copy inline program `ino`'s value into window 0, a scratch window
    // tied to no block, laid out as a first block would be (word k holds
    // trytes 3k to 3k + 2): E_NOEXEC if it has none, a file with neither
    // block 0 nor a value. No sum to check: the leaf's covers the value,
    // and was checked when the leaf was loaded.
    fn inline_lot(inout self, ino: Word) -> Result[(), Word] {
        // Window 0 is made scratch before the walk, so that the leaf the
        // copy reads is the one the walk loaded, checked against its
        // parent's record of it. Made after, it could drop the leaf if the
        // leaf was in window 0, and node() would read it again checking
        // only its own sum, which a sound node in the wrong place passes.
        // Every window is clean (no call has changed anything yet) and
        // window 0 is the one used last, so the walk's loads, at most DEPTH
        // (8) of NWIN (9), take the others first; copy_to_scratch refuses
        // with E_IO if the leaf took window 0.
        self.fs.store.scratch(0)?;
        let (leaf, at, n) = self.fs.find_value(Key::inline(ino))?.ok_or(E_NOEXEC)?;
        let l = self.fs.node(leaf)?;
        self.fs.store.copy_to_scratch(l, at, 0, n)
    }

    // unlink(path): remove a file's name, and the file once it has no
    // other. A directory is E_ISDIR, and a file some process has open
    // E_BUSY.
    fn unlink(inout self) -> Result[Word, Word] {
        let mut path = Path::new();
        let last = self.last(0, inout path)?;
        self.not_in_dev(last)?;
        let name = path.c[last.start..last.end];
        if name.len() == 0 {
            return Err(E_ISDIR); // the root
        }
        if is_dots(name) {
            return Err(E_INVAL);
        }
        let dir = self.fs.iget(last.dir)?;
        let ino = self.fs.lookup(dir, name)?.ok_or(E_NOENT)?;
        self.who.check(dir, MAY_WRITE)?;
        self.removable(dir, ino)?;
        if !self.fs.iget(ino)?.is_dir() {
            self.busy(ino)?;
        }
        self.fs.unlink(last.dir, name)?;
        Ok(0)
    }

    // mkdir(path, mode): a new, empty directory with `mode` less the umask.
    fn mkdir(inout self) -> Result[Word, Word] {
        let mut path = Path::new();
        let last = self.last(0, inout path)?;
        self.not_in_dev(last)?;
        let name = path.c[last.start..last.end];
        if name.len() == 0 {
            return Err(E_EXIST); // the root
        }
        let dir = self.fs.iget(last.dir)?;
        if self.fs.lookup(dir, name)?.is_some() {
            return Err(E_EXIST); // before E_ACCES, as on Unix
        }
        self.who.check(dir, MAY_WRITE)?;
        let asked = self.a[1];
        self.make(dir, name, T_DIR, asked)?;
        Ok(0)
    }

    // rmdir(path): remove a directory holding nothing but . and .. . One a
    // process has open, or as its current directory, is E_BUSY, as is the
    // root.
    fn rmdir(inout self) -> Result[Word, Word] {
        let mut path = Path::new();
        let last = self.last(0, inout path)?;
        self.not_in_dev(last)?;
        let name = path.c[last.start..last.end];
        if name.len() == 0 {
            return Err(E_BUSY);
        }
        if is_dots(name) {
            return Err(E_INVAL);
        }
        let dir = self.fs.iget(last.dir)?;
        if let Some(ino) = self.fs.lookup(dir, name)? {
            self.who.check(dir, MAY_WRITE)?;
            self.removable(dir, ino)?;
            // Not empty before busy, as the shell's own directory with
            // files in it is "not empty" on Unix too.
            if self.fs.iget(ino)?.is_dir() && self.fs.dir_empty(ino)? {
                self.busy(ino)?;
            }
        }
        self.fs.rmdir(last.dir, name)?;
        Ok(0)
    }

    // chdir(path): make the directory path names the caller's current one.
    fn chdir(inout self) -> Result[Word, Word] {
        let ino = self.resolve(0)?;
        let node = self.fs.iget(ino)?;
        if !node.is_dir() {
            return Err(E_NOTDIR);
        }
        self.who.check(node, MAY_EXEC)?;
        let p = self.whose;
        if p >= 0 && p < NP {
            self.cwd[p] = ino;
        }
        Ok(0)
    }

    // umask(mask): the caller's process's mask becomes `mask`, or stays
    // when it is KEEP_ID; the previous one.
    fn umask(inout self) -> Result[Word, Word] {
        let m = self.a[0];
        if m != KEEP_ID && (m < 0 || m > UMASK_MAX) {
            return Err(E_INVAL);
        }
        let old = self.mask();
        let p = self.whose;
        if m != KEEP_ID && p >= 0 && p < NP {
            self.umask[p] = m;
        }
        Ok(old)
    }

    // getcwd(buffer, n): the path from the root to the caller's current
    // directory, ended with 0, to the buffer if n trytes hold it: its
    // length. It is put together from the end back, a name at a time, each
    // directory's parent's entry for it giving its name.
    fn getcwd(inout self) -> Result[Word, Word] {
        let mut path = Path::new();
        let mut start = PATH - 1; // path.c[start..PATH - 1] so far
        let mut dir = self.cwd();
        let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
        while dir != ROOT_INO {
            let n = self.fs.name_in_parent(dir, inout name)?;
            if start < n + 1 {
                return Err(E_NAMETOOLONG);
            }
            start -= n;
            for i in 0..n {
                path.c[start + i] = name[i];
            }
            start -= 1;
            path.c[start] = SLASH;
            dir = self.fs.iget(dir)?.parent;
        }
        if start == PATH - 1 {
            start -= 1;
            path.c[start] = SLASH; // the root alone is /
        }
        let len = PATH - 1 - start;
        if len + 1 > self.a[1] {
            return Err(E_NOROOM);
        }
        path.c[PATH - 1] = 0;
        let buf = out_trytes(path.c[start..]);
        let to = self.a[0];
        self.copy_out(buf, to, len + 1)?;
        Ok(len)
    }

    // block(block, buffer): the block as the disk holds it, for fsck, which
    // may not call the disk server itself (only the file server has its
    // descriptor). Root only: it reads past every file's permissions. Not
    // from the windows, whose blocks may be ahead of the disk, but into a
    // page of its own, taken from the heap the first time, then copied out
    // whole.
    fn block(inout self) -> Result[Word, Word] {
        if !self.who.root() {
            return Err(E_PERM);
        }
        if self.raw == 0 {
            let end = sys::call(SYS_BRK, [BRK_QUERY][..]);
            if sys::call(SYS_BRK, [end + PAGE][..]) < 0 {
                return Err(E_NOMEM);
            }
            self.raw = end - BLOCK_T0; // its first tryte at the old break
        }
        let r = win::disk(IO_READ, self.a[0], self.raw);
        if r != 0 {
            return Err(r);
        }
        let to = self.a[1];
        if sys::call(SYS_COPYOUT, [self.caller, self.raw + BLOCK_T0, to + BLOCK_T0, PAGE][..]) != 0 {
            return Err(E_FAULT);
        }
        Ok(0)
    }

    // statfs(buffer): how full the disk is, as the SF_ words at the buffer.
    fn statfs(inout self) -> Result[Word, Word] {
        let to = self.a[0];
        aligned(to)?;
        let out = sys::words();
        // What an ordinary call can use, as Unix's f_bavail: the reserve is
        // for the calls that free space (unlink, truncate, rename), so a
        // program that reads "free" to decide whether to write stops about
        // where the server would refuse it: a write also copies its path.
        let free = (self.fs.free_blocks() - self.fs.reserve()).max(0);
        let ifree = free * INODES_PER_BLOCK;
        put(out, SF_BLOCKS, self.fs.blocks);
        put(out, SF_BFREE, free);
        // The superblock's count is the disk's word, which no mount checks;
        // ifree is at most FS_MAX_BLOCKS times INODES_PER_BLOCK. A count
        // damage made too large says the largest word, not a wrapped one.
        put(out, SF_INODES, self.fs.inodes.min(WORD_MAX - ifree) + ifree);
        put(out, SF_IFREE, ifree);
        self.copy_out(out + SF_BLOCKS - 1, moved(to, SF_BLOCKS - 1), STATFS)?;
        Ok(0)
    }

    // rename(from, to): give what from names the name to, replacing a file
    // of that name unless a process has it open (E_BUSY). The root can
    // neither move (E_BUSY) nor be replaced (E_EXIST).
    fn rename(inout self) -> Result[Word, Word] {
        let mut src = Path::new();
        let a = self.last(0, inout src)?;
        if a.start == a.end {
            return Err(E_BUSY);
        }
        let mut dst = Path::new();
        let b = self.last(1, inout dst)?;
        if b.start == b.end {
            return Err(E_EXIST);
        }
        self.not_in_dev(a)?;
        self.not_in_dev(b)?;
        let fname = src.c[a.start..a.end];
        let tname = dst.c[b.start..b.end];
        let sdir = self.writable(a.dir)?;
        let tdir = self.writable(b.dir)?;
        if self.dev_set {
            // /dev neither moves nor is replaced.
            let dev = Some(self.dev_ino);
            if self.fs.lookup(sdir, fname)? == dev || self.fs.lookup(tdir, tname)? == dev {
                return Err(E_BUSY);
            }
        }
        if !is_dots(fname) {
            let moving = self.fs.lookup(sdir, fname)?.ok_or(E_NOENT)?;
            self.removable(sdir, moving)?;
            if a.dir != b.dir {
                // A directory moving elsewhere has its .. rewritten.
                let m = self.fs.iget(moving)?;
                if m.is_dir() {
                    self.who.check(m, MAY_WRITE)?;
                }
            }
        }
        if !is_dots(tname) {
            if let Some(old) = self.fs.lookup(tdir, tname)? {
                self.removable(tdir, old)?;
            }
        }
        if !is_dots(tname) {
            if let Some(old) = self.fs.lookup(tdir, tname)? {
                let from_dir = self.fs.iget(a.dir)?;
                if self.fs.lookup(from_dir, fname)? != Some(old) {
                    self.busy(old)?;
                }
            }
        }
        self.fs.rename(a.dir, fname, b.dir, tname)?;
        Ok(0)
    }

    // utimes(path, times): its access and modification times.
    fn utimes(inout self) -> Result[Word, Word] {
        let src = self.a[1];
        aligned(src)?;
        let ino = self.resolve(0)?;
        let buf = sys::words();
        // Two times, two words each: 12 trytes.
        if sys::call(SYS_COPYIN, [self.caller, moved(src, -1), buf - 1, 12][..]) != 0 {
            return Err(E_FAULT);
        }
        let mut node = self.fs.iget(ino)?;
        // Its owner (or root) may set any times; anyone who may write it,
        // only now for both, as touch does.
        let to_now = sys::word(buf, 1) == UTIME_NOW && sys::word(buf, 3) == UTIME_NOW;
        if !self.who.owns(node) {
            if !to_now {
                return Err(E_PERM);
            }
            self.who.check(node, MAY_WRITE)?;
        }
        let t = self.fs.now;
        set_time(inout node.atime, buf, 0, t)?;
        set_time(inout node.mtime, buf, 2, t)?;
        node.ctime = t;
        self.fs.iput(node)?;
        Ok(0)
    }

    // chmod(path, mode): its permissions.
    fn chmod(inout self) -> Result[Word, Word] {
        let m = self.a[1];
        if m < 0 || m > MODE_MAX {
            return Err(E_INVAL);
        }
        let who = self.who;
        self.change(fn(node) {
            if !who.owns(node) {
                return Err(E_PERM);
            }
            node.mode = m;
            // As Linux does, an owner outside the file's group cannot set
            // its setgid bit: it would run the file with a group it is not
            // in. The same predicate as creation (Who::keeps_setgid).
            if !who.keeps_setgid(node.gid, node.is_dir()) {
                node.mode = mode::without_one(node.mode, MODE_SETGID);
            }
            Ok(())
        })
    }

    // chown(path, uid, gid): its owner and group.
    fn chown(inout self) -> Result[Word, Word] {
        let uid = self.a[1];
        let gid = self.a[2];
        if (uid < 0 && uid != KEEP_ID) || (gid < 0 && gid != KEEP_ID) {
            return Err(E_INVAL);
        }
        let who = self.who;
        self.change(fn(node) {
            if !who.root() {
                // Its owner may give it one of its own groups, and that is
                // all: no one but root gives a file away.
                let to_self = uid == KEEP_ID || uid == node.uid;
                if node.uid != who.uid || !to_self || (gid != KEEP_ID && !who.in_group(gid)) {
                    return Err(E_PERM);
                }
                // As Unix does, a file that changes hands is no longer
                // setuid.
                node.mode = mode::without(node.mode, SPECIAL);
            }
            if uid != KEEP_ID {
                node.uid = uid;
            }
            if gid != KEEP_ID {
                node.gid = gid;
            }
            Ok(())
        })
    }

    // Change what the path names, which changes its change time.
    fn change[F: FnOnce(inout Inode) -> Result[(), Word]](inout self, sink f: F) -> Result[Word, Word] {
        let ino = self.resolve(0)?;
        let mut node = self.fs.iget(ino)?;
        f(inout node)?;
        node.ctime = self.fs.now;
        self.fs.iput(node)?;
        Ok(0)
    }

    // --- the descriptor calls ----------------------------------------------

    // Inode `ino`'s type and size, read where the inode cache holds the
    // record rather than copied out: what a read and a write want of it,
    // on the calls a cached file is read and written by, over and over.
    fn dir_and_size(inout self, ino: Word) -> Result[(bool, Word), Word] {
        let k = self.fs.with_inode(ino)?;
        match self.fs.icache[k] {
            Some(node) => Ok((node.is_dir(), node.size)),
            None => Err(E_IO),
        }
    }

    // read(handle, buffer, n): copy up to n trytes from the position, no
    // further than its block's end: how many, 0 at the end.
    fn read(inout self, h: Word) -> Result[Word, Word] {
        let f = self.basics(h);
        if f.flags % 3 == O_WRONLY {
            return Err(E_BADF);
        }
        let n = self.a[2];
        if n < 0 {
            return Err(E_INVAL);
        }
        let (dir, size) = self.dir_and_size(f.ino)?;
        if dir {
            return Err(E_ISDIR);
        }
        // At or past the end, even of a size damage made negative, or for
        // nothing: no trytes. Before the end, size - pos is 1 to the
        // largest word (pos is not negative), so it cannot wrap, and count
        // is at least 1.
        if f.pos >= size || n == 0 {
            return Ok(0);
        }
        let count = n.min(size - f.pos).min(PAGE - in_block(f.pos));
        // Through read_at, inline or in a block: E_IO for trytes that are
        // not the ones written (the leaf's sum or the block's), checked
        // once a load, not once a read.
        let to = self.a[1];
        match self.fs.read_at(f.ino, f.pos)? {
            Span::Zeros => self.zeros_out(to, count)?,
            Span::At(s, t) => self.copy_out(win::first_tryte(s) + t, to, count)?,
        }
        self.accessed(f.ino);
        self.taken = Some((h, f.pos + count, None));
        Ok(count)
    }

    // Copy `n` zeros to `to` in the caller's memory: a hole.
    fn zeros_out(self, to: Word, n: Word) -> Result[(), Word] {
        // SAFETY: only the address of ZEROS is taken, which the kernel
        // reads.
        let zeros = unsafe { builtin::addr(ZEROS[0]) } as Word;
        let mut done = 0;
        while done < n {
            let k = (n - done).min(ZEROS.len());
            self.copy_out(zeros, moved(to, done), k)?;
            done += k;
        }
        Ok(())
    }

    // write(handle, buffer, n): copy up to n trytes from the buffer to the
    // file at the position (its end, with O_APPEND), no further than the
    // end of the block the position is in: how many.
    fn write(inout self, h: Word) -> Result[Word, Word] {
        let f = self.basics(h);
        if f.flags % 3 == O_RDONLY {
            return Err(E_BADF);
        }
        let n = self.a[2];
        if n < 0 {
            return Err(E_INVAL);
        }
        if n == 0 {
            return Ok(0);
        }
        // Only the size is wanted here: the inode that is changed is the one
        // read again after the data is in, as the write may have moved it.
        let (_, size) = self.dir_and_size(f.ino)?;
        let pos = if (f.flags / O_APPEND) % 3 == 1 { size } else { f.pos };
        let count = n.min(PAGE - in_block(pos));
        // A buffer that is not all the caller's fails the call, which is
        // then aborted, so nothing of it stays. Through write_at_begin and
        // write_at_end, which keep a small file inline and move one that
        // outgrows that; the copy between them is the Rust's closure.
        let caller = self.caller;
        let src = self.a[1];
        let w = self.fs.write_at_begin(f.ino, pos, count)?;
        if sys::call(SYS_COPYIN, [caller, src, win::first_tryte(w.slot) + w.at, count][..]) != 0 {
            return Err(E_FAULT);
        }
        self.fs.store.mark_dirty(w.slot);
        self.fs.write_at_end(w)?;
        let mut node = self.fs.iget(f.ino)?;
        node.size = node.size.max(pos + count);
        node.mtime = self.fs.now;
        node.ctime = self.fs.now;
        // As Linux does, a write by anyone but root ends a setuid or setgid
        // program: whoever may write it could otherwise run their own code
        // as its owner. This call's caller, not the descriptor's opener.
        if !self.who.root() {
            node.mode = mode::without(node.mode, SPECIAL);
        }
        self.fs.iput(node)?;
        self.moved = Some((h, pos + count));
        Ok(count)
    }

    // lseek(handle, offset, whence): the position, set from the start,
    // where it is or the end. It may pass the end of a file, but not its
    // start; a directory may only go back to its start.
    fn lseek(inout self, h: Word) -> Result[Word, Word] {
        let f = self.basics(h);
        let whence = self.a[2];
        let base = if whence == SEEK_SET {
            0
        } else if whence == SEEK_CUR {
            f.pos
        } else if whence == SEEK_END {
            self.enter(IO_LSEEK)?;
            self.dir_and_size(f.ino)?.1
        } else {
            return Err(E_INVAL);
        };
        // A position is a word, which the answer carries whole and tryfs
        // takes, and not negative. The bounds on the offset are words, so
        // the sum cannot wrap: -base is one for any base (the range is
        // symmetric), and the largest word less base is for a base not
        // negative. A negative base, a size damage made, has no upper bound
        // that is a word, and needs none: the sum of it and any word is one.
        let off = self.a[1];
        if off < -base || (base > 0 && off > WORD_MAX - base) {
            return Err(E_INVAL);
        }
        let pos = base + off;
        // Back at the start, a listing starts again.
        let cursor = if pos == 0 { Some(Cursor::Dot) } else { None };
        self.taken = Some((h, pos, cursor));
        Ok(pos)
    }

    // readdir(handle, buffer): the next entry of a directory, `.` and `..`
    // first: its name to the buffer, NAME_MAX + 1 trytes, and its inode as
    // the result; 0 at the end.
    fn readdir(inout self, h: Word) -> Result[Word, Word] {
        let f = self.files[h];
        let dir = self.fs.iget(f.ino)?;
        if !dir.is_dir() {
            return Err(E_NOTDIR);
        }
        // The position after an entry here would be past a word: refused,
        // with nothing given or moved, rather than wrapped.
        if f.pos == WORD_MAX {
            return Err(E_INVAL);
        }
        if self.dev_set && dir.ino == self.dev_ino && (f.cursor == Cursor::First || f.cursor == Cursor::After) {
            return self.readdir_dev(h, f.pos);
        }
        let mut name: [Tryte; NAME_LEN + 1] = [0; NAME_LEN + 1];
        let mut it = Item::new();
        let (ino, n, next) = match f.cursor {
            Cursor::Dot => {
                name[0] = DOT;
                (dir.ino, 1, Cursor::DotDot)
            }
            Cursor::DotDot => {
                name[0] = DOT;
                name[1] = DOT;
                (dir.parent, 2, Cursor::First)
            }
            _ => {
                let after = if f.cursor == Cursor::After { Some(f.after) } else { None };
                if !self.fs.next_entry(dir.ino, after, inout it)? {
                    return Ok(0);
                }
                let mut cps: [Tryte; NAME_LEN] = [0; NAME_LEN];
                let n = it.key.name(inout cps);
                for i in 0..n {
                    name[i] = cps[i];
                }
                (it.value[DE_INO], n, Cursor::After)
            }
        };
        name[n] = 0;
        let buf = out_trytes(name[..]);
        // The cursor moves only once the name is out and answered: a
        // listing that reports E_FAULT, or whose caller has gone, gives the
        // same entry again.
        let to = self.a[1];
        self.copy_out(buf, to, NAME_MAX + 1)?;
        if next == Cursor::After {
            self.listed = it.key;
        }
        self.taken = Some((h, f.pos + 1, Some(next)));
        Ok(ino)
    }
}

// E_FAULT unless `at` is a word's address.
fn aligned(at: Word) -> Result[(), Word] {
    if at < 0 || at % 3 != 0 {
        return Err(E_FAULT);
    }
    Ok(())
}

// Tryte `i` of the path buffer.
fn tryte_at(i: Word) -> Tryte {
    // The buffer's first word is centred one tryte past its start.
    let w = sys::word(sys::pathbuf() + 1, i / 3);
    sys::trytes(w)[i % 3]
}

// Lay code points out as trytes in the words buffer: its first tryte.
fn out_trytes(cps: [Tryte]) -> Word {
    let out = sys::words();
    // A tryte up is nine trits up: the machine's shift, one instruction.
    for j in 0..(cps.len() + 2) / 3 {
        let w = cp(cps, 3 * j) + ((cp(cps, 3 * j + 1) + (cp(cps, 3 * j + 2) << 9)) << 9);
        sys::set_word(out, j, w);
    }
    out - 1
}

// Code point `i` of `cps` as a word, 0 past its end.
fn cp(cps: [Tryte], i: Word) -> Word {
    if i < cps.len() { cps[i] as Word } else { 0 }
}

// Time `t` from the two words at `i` of the times buffer `buf`: now for
// UTIME_NOW, left as it is for UTIME_OMIT, else as given, its nanoseconds
// 0 to 999,999,999 (E_INVAL otherwise).
fn set_time(inout t: Time, buf: Word, i: Word, now: Time) -> Result[(), Word] {
    let secs = sys::word(buf, i);
    let nanos = sys::word(buf, i + 1);
    if nanos == UTIME_NOW {
        t = now;
    } else if nanos >= 0 && nanos <= 999999999 {
        t = Time { secs: secs, nanos: nanos };
    } else if nanos != UTIME_OMIT {
        return Err(E_INVAL);
    }
    Ok(())
}
