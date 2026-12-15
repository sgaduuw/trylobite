//! The file server (docs/filesystem.md): a process that owns the
//! filesystem on the disk and answers other processes' calls to open,
//! read, write, make and remove its files and directories. The
//! filesystem itself is crates/tryfs, shared with the host's disk
//! tool; this is the protocol around it (FS_PROTOCOL, include/layout.s)
//! and the store under it, the block windows (win.rs).
//!
//! It registers as "fs" before it takes its first call, and takes one
//! call at a time. Each call is a transaction: it changes the tree in
//! fresh blocks and commits before the reply, so a call that is answered
//! is on the disk, and one that fails leaves the disk as it was.
//!
//! An open file is a record here whose index is a handle: open gives the
//! caller a kernel descriptor for it (SYS_RESERVE before it changes
//! anything, SYS_FILL once the change is on the disk), and reading, writing,
//! seeking and listing come as descriptor calls (IO_ operations) from
//! whoever holds a copy. The record goes when the kernel says no
//! descriptor names it any more (NOTE_CLOSED). Each process's current
//! directory is kept here too, and dropped when the kernel says the
//! process ended (NOTE_ENDED).
//!
//! /dev is kept here, in memory (#297): an empty directory on the disk,
//! whose names come from a table of the devices their servers
//! registered, never from the disk. init takes the devices descriptor
//! (FS_DEVICES, once, as this server's parent), grants each device's
//! server a descriptor for its one name (IO_GRANT), and the server
//! registers it with that (IO_MKDEV). Nothing else can be made there, so
//! output sent to a device whose server is not running fails rather than
//! fill the disk. An open of a device is checked against its mode here
//! and passed to its server (SYS_PASS), which gives the descriptor.

#![no_std]

mod sys;
mod win;

use tryfs::consts::{index, word};
use tryfs::consts::{DE_INO, EX_LEN, K_EXTENT, NO_BLOCK, NO_INO, ROOT_INO, T_DIR, T_FILE};
use tryfs::consts::{E_ACCES, E_BADF, E_BUSY, E_EXIST, E_FAULT, E_INVAL, E_IO, E_ISDIR, E_MFILE, E_NAMETOOLONG, E_NOENT, E_NOEXEC, E_NOFS, E_NOMEM, E_NOPROC, E_NOROOM, E_NOTDIR, E_PERM};
use tryfs::inline::Span;
use tryfs::key::NAME_LEN;
use tryfs::layout::index as at;
use tryfs::layout::word::*;
use tryfs::ops::is_dots;
use tryfs::tree::Item;
use tryfs::{Fs, Inode, Key, Result, Store, Time};

use trynum::{B32, Tryte, Word};
use win::Windows;

// Code points: '.' and '/'.
const DOT: Tryte = Tryte::new(46);
const SLASH: Tryte = Tryte::new(47);

const NF: usize = at::NFILE;
const NP: usize = at::NPROC;
const PATH: usize = at::PATH_MAX + 1;
const NG: usize = at::NGROUPS;
const THREE: Word = Word::new(3);

/// The handles past the files': the devices descriptor's, then one for
/// each device name granted, to NHANDLE.
const H_DEVICES: usize = NF;
const NDEV: usize = at::NHANDLE - NF - 1;
/// Code points in a device's name.
const DEV_NAME: usize = 27;
/// A device's inode number, as stat and a listing give it: past every
/// inode a disk can have (FS_MAX_BLOCKS blocks of INODES_PER_BLOCK each
/// is under 3^15), one for each slot.
fn dev_ino(k: usize) -> Word {
    Word::new(14_348_907) + word(k) // 3^15
}

/// A device in /dev: a name granted, and the server that registered it.
#[derive(Clone, Copy)]
struct Dev {
    len: usize, // 0 when the slot is free
    name: [Tryte; DEV_NAME],
    server: Word, // its server's process + 1; 0 until it registers
    mode: Word,
    size: Word, // what its server says stat should report, or 0
    time: Time,
}

impl Dev {
    /// Whether this is device `name`. A loop of word compares: a slice's
    /// == calls into trynum, which the file server never does
    /// (tests/test_fsd_calls.py).
    fn named(&self, name: &[Tryte]) -> bool {
        self.len == name.len() && (0..self.len).all(|i| self.name[i] == name[i])
    }
}

/// Where a directory's listing has got to.
#[derive(Clone, Copy, PartialEq)]
enum Cursor {
    Dot,
    DotDot,
    First,
    After,
}

#[derive(Clone, Copy)]
struct File {
    ino: Word, // NO_INO when the record is free
    pos: Word,
    flags: Word,
    cursor: Cursor,
    after: Key,
}

/// What a call on an open file needs of it, without its directory
/// cursor's key, which is big to copy.
#[derive(Clone, Copy)]
struct Basics {
    ino: Word,
    pos: Word,
    flags: Word,
}

const CLOSED: File = File { ino: NO_INO, pos: Word::ZERO, flags: Word::ZERO, cursor: Cursor::Dot, after: Key::empty() };

/// The words of the run-as buffer (`sys::runas()`, an FS_SPAWNAS record)
/// that hold its RA_ record, every one an id: indices, as usize, which
/// the 32-bit target counts with in half the instructions of a word.
const IDS: core::ops::Range<usize> = at::SA_RUNAS / 3..(at::SA_RUNAS + at::RUNAS) / 3;

/// A mode's bits, as the binary set they are: the inode's edge, and a
/// caller's. A word no mode can be (negative, or past 32 bits, which
/// only damage leaves on the disk) has none set.
#[inline(always)]
fn bits(mode: Word) -> B32 {
    B32::from_word(mode).unwrap_or_default()
}

/// Whether `mode` has any of the bits `set`.
#[inline(always)]
fn any(mode: Word, set: B32) -> bool {
    bits(mode) & set != B32::default()
}

/// `mode` less the bits `set`. A word no mode can be stays as it is: it
/// has no bits to take away.
fn without(mode: Word, set: B32) -> Word {
    match B32::from_word(mode) {
        Some(m) => Word::from(m & !set),
        None => mode,
    }
}

/// The setuid and setgid bits, which a change of hands or of contents
/// takes away.
#[inline(always)]
fn special() -> B32 {
    bits(MODE_SETUID) | bits(MODE_SETGID)
}

/// An address a caller gave, moved by `off`: past a word's end it wraps,
/// as the machine's add does, to an address the kernel refuses with
/// E_FAULT, as any bad one.
#[inline(always)]
fn moved(at: Word, off: Word) -> Word {
    at.wrapping_add(off)
}

/// Who a call is for: its process's effective ids and supplementary
/// groups (getcred), which the permissions are checked against.
#[derive(Clone, Copy)]
struct Who {
    uid: Word,
    gid: Word,
    ngroups: usize,
    groups: [Word; NG],
}

impl Who {
    fn root(&self) -> bool {
        self.uid == ROOT_UID
    }

    fn in_group(&self, g: Word) -> bool {
        // A loop, not the slice's contains: core's over Word stays a call.
        self.gid == g || self.groups[..self.ngroups].iter().any(|&x| x == g)
    }

    /// Whether it may do `want` (MAY_ bits) to `node`, as Unix decides:
    /// the owner's bits if it owns it, else the group's if it is in the
    /// group, else the others'. Root may do anything but run a file no
    /// class may run.
    fn may(&self, node: &Inode, want: Word) -> bool {
        self.may_as(node.mode, node.uid, node.gid, node.is_dir(), want)
    }

    /// `may` for what has `mode`, `uid` and `gid`, and is a directory or not.
    fn may_as(&self, mode: Word, uid: Word, gid: Word, is_dir: bool, want: Word) -> bool {
        let (mode, want) = (bits(mode), bits(want));
        if self.root() {
            // Anyone's execute bit: the others' MAY_EXEC, and the group's
            // and the owner's, shifted up to theirs.
            let exec = bits(MAY_EXEC);
            let any_exec = exec | exec.shl(3) | exec.shl(6);
            return want & exec == B32::default() || is_dir || mode & any_exec != B32::default();
        }
        let class = if uid == self.uid {
            mode.shr(6)
        } else if self.in_group(gid) {
            mode.shr(3)
        } else {
            mode
        };
        class & want == want
    }

    /// E_ACCES unless it may do `want` to `node`.
    fn check(&self, node: &Inode, want: Word) -> Result<()> {
        if self.may(node, want) { Ok(()) } else { Err(E_ACCES) }
    }

    /// Whether a new name of group `gid` may keep a setgid bit it asked
    /// for: root may, a directory does (the design clears the bit on a
    /// file only), and so does a caller in `gid`. Without that, someone
    /// could make a file in another group's setgid directory, with the
    /// bit and any program in it, and run it in a group it is not in.
    fn keeps_setgid(&self, gid: Word, is_dir: bool) -> bool {
        self.root() || is_dir || self.in_group(gid)
    }

    /// Whether it may change `node`'s permissions and times: its owner or root.
    fn owns(&self, node: &Inode) -> bool {
        self.root() || node.uid == self.uid
    }
}

struct Server {
    fs: Fs<Windows>,
    files: [File; NF],
    cwd: [Word; NP], // each process's current directory; NO_INO for the root
    /// Each process's file creation mask. Initialised to UMASK_DEFAULT in
    /// server() rather than zero meaning the default: zero is a real
    /// mask, and would leave every process's files open to all.
    umask: [Word; NP],
    caller: Word,
    whose: Word,
    who: Who,
    /// The call's words after its operation.
    a: [Word; 3],
    /// Where a write leaves its file's position: (handle, position),
    /// applied by serve once the write's commit lands, since a write the
    /// disk refused did not happen and must not move it.
    moved: Option<(usize, Word)>,
    /// Where a read, a seek or a listing leaves its file: (handle,
    /// position, the listing's cursor if it moves), applied by serve only
    /// once the reply has reached the caller. Such a call changes nothing
    /// on the disk, so what it did happen is its answer: a caller ended
    /// before it, and the descriptor's other holders must find the file
    /// where it was. Not `moved`: a write has happened once its commit
    /// lands, answered or not.
    taken: Option<(usize, Word, Option<Cursor>)>,
    /// The key a listing's cursor moves after, with `taken`.
    listed: Key,
    /// FS_BLOCK's page, which the disk reads a block into for fsck: its
    /// centre, or 0 until the first FS_BLOCK takes one from the heap.
    raw: Word,
    /// The devices in /dev, a slot for each name granted.
    devs: [Dev; NDEV],
    /// /dev's inode, once init has taken the devices descriptor
    /// (`dev_set`): its names come from `devs`.
    dev_ino: Word,
    dev_set: bool,
    /// Whether init has taken the devices descriptor: it is given once.
    devices_given: bool,
    /// The call was passed to a device's server, which answers it.
    passed: bool,
}

/// The server's state, a few pages (the bit sets of which blocks are in
/// use, a record for each of NFILE files and a directory for each of
/// NPROC processes), in its heap rather than its image, where those
/// zeros would take pages, and so twice as many of RAM. brk's pages are
/// zeroed, so only what is not zero in a new server is set.
fn server() -> &'static mut Server {
    let start = sys::call(SYS_BRK, &[BRK_QUERY]); // the heap's start
    // As Rust aligns a Server. Not a usize, an address: E_NOMEM.
    let Some(at) = start.to_usize().map(|a| a.next_multiple_of(core::mem::align_of::<Server>())) else {
        sys::exit(E_NOMEM)
    };
    let end = word(at + core::mem::size_of::<Server>());
    if sys::call(SYS_BRK, &[end]) < Word::ZERO {
        sys::exit(E_NOMEM);
    }
    let p = at as *mut Server;
    // brk's pages are zeroed. The windows and the files' records are
    // written here before the reference is made; every other field is an
    // integer, a Word, a bool, or an array, tuple or struct of those, or
    // an enum or Option of them. None is a reference, Box, NonZero or fn
    // pointer, which zero is not. Zero is a variant of each enum under
    // rustc's layout (the first, or Some for `taken`, through Cursor's
    // niche), and each is written before it is read: Fs::reset sets Fs's
    // (supers, boot, the caches), serve sets moved and taken to None at
    // each call. The server has one thread and calls this once.
    // SAFETY: brk gave the heap up to end and never takes it back, so p is
    // a Server's room, mapped, writable and aligned, all 'static, and the
    // &mut made here is the only reference to it, valid as said above.
    unsafe {
        (&raw mut (*p).fs.store).write(Windows::new());
        for k in 0..NF {
            (&raw mut (*p).files[k]).write(CLOSED);
        }
        let srv = &mut *p;
        srv.fs.reset();
        srv.umask = [UMASK_DEFAULT; NP];
        srv
    }
}

/// A path, as code points.
struct Path {
    len: usize,
    c: [Tryte; PATH],
}

impl Path {
    const fn new() -> Path {
        Path { len: 0, c: [Tryte::ZERO; PATH] }
    }

    fn cps(&self) -> &[Tryte] {
        &self.c[..self.len]
    }
}

/// Where in its file block a position is: the word's remainder, one
/// instruction on detrytus.
fn in_block(pos: Word) -> Word {
    pos % PAGE
}

/// Whether call `op` only reads: it changes nothing but now and then an
/// access time, which is its own best-effort commit (Server::accessed).
/// Such a call takes no time stamp and does not settle.
fn reads_only(op: Word) -> bool {
    matches!(op, IO_READ | IO_LSEEK | IO_READDIR | FS_STAT | FS_GETCWD | FS_STATFS | FS_BLOCK)
}

/// The time of day, as tryfs keeps it.
fn now() -> Time {
    let (secs, nanos) = sys::clock();
    Time { secs, nanos }
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    trysys::abort()
}

/// Start here (servers/fsd/fsd.s): register, then answer calls for
/// ever. The disk comes as DISK_FD, inherited from init, which checked
/// the disk server's protocol when it registered; without it every disk
/// call fails, and there is no filesystem. A second file server finds the
/// name taken, and leaves with why.
#[unsafe(no_mangle)]
pub extern "C" fn fsd_main() -> ! {
    let srv = server();
    sys::call(SYS_NAME, &[sys::addr(b"fsd\0".as_ptr())]);
    let r = sys::call(SYS_REGISTER, &[sys::addr(b"fs\0".as_ptr()), FS_PROTOCOL]);
    if r < Word::ZERO {
        sys::exit(r);
    }
    loop {
        srv.serve();
    }
}

impl Server {
    /// Take one call or notice and answer it.
    fn serve(&mut self) {
        let who = sys::call(SYS_RECEIVE, &[]);
        let op = sys::more(0);
        self.a = [sys::more(1), sys::more(2), sys::more(3)];
        if who == FROM_KERNEL {
            self.notice(op, self.a[0]);
            return;
        }
        self.caller = who;
        self.whose = sys::more(4);
        if op >= Word::ZERO || op == IO_WRITE {
            // A file call: whom it is for. A write is the one descriptor
            // call that also needs it, for it clears setuid and setgid
            // for anyone but root, and that is the process writing now,
            // not whoever opened the descriptor or called last. Other
            // descriptor calls were checked when the file was opened.
            if let Err(e) = self.whom() {
                sys::call(SYS_REPLY, &[self.caller, e]);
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
        match result {
            Ok(_) => {
                if let Err(e) = self.fs.commit() {
                    // All or nothing here too, not only in the crate: a
                    // call that returns Ok without mounting again (lseek)
                    // commits next, and must find nothing of this one.
                    self.fs.abort();
                    result = Err(e);
                } else if let Some((h, pos)) = self.moved {
                    self.files[h].pos = pos;
                }
            }
            Err(_) => self.fs.abort(),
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
        if sys::call(SYS_REPLY, &[self.caller, answer]) == Word::ZERO && result.is_ok() {
            self.take();
        }
    }

    /// Move the file a read, a seek or a listing staged in `taken`, now
    /// that its caller has the answer.
    fn take(&mut self) {
        if let Some((h, pos, cursor)) = self.taken {
            let f = &mut self.files[h];
            f.pos = pos;
            if let Some(next) = cursor {
                if next == Cursor::After {
                    f.after = self.listed;
                }
                f.cursor = next;
            }
        }
    }

    /// Learn whom the call is for: its process's ids, which also own
    /// what the call makes.
    fn whom(&mut self) -> Result<()> {
        let buf = sys::words();
        if sys::call(SYS_GETCRED, &[self.whose, sys::addr(buf) + CR_RUID]) != Word::ZERO {
            return Err(E_NOPROC);
        }
        let w = |offset: usize| sys::word(buf, offset / 3);
        // The kernel's count, 0 to NGROUPS: a count no index is is none.
        let ngroups = w(at::CR_NGROUPS).to_usize().unwrap_or(0).min(NG);
        let mut groups = [Word::ZERO; NG];
        for (k, g) in groups.iter_mut().enumerate().take(ngroups) {
            *g = w(at::CR_GROUPS + 3 * k);
        }
        self.who = Who { uid: w(at::CR_EUID), gid: w(at::CR_EGID), ngroups, groups };
        self.fs.owner = (self.who.uid, self.who.gid);
        Ok(())
    }

    /// Take the time of day as the call's.
    fn stamp(&mut self) {
        self.fs.now = now();
    }

    /// The file was read: bring its access time up if it is due
    /// (relatime), taking the time only then, and commit it on its own.
    /// It cannot fail: the read has delivered its data, so whatever
    /// stops the time (a full disk, a disk refusing the commit) drops it
    /// rather than turn the read into an error (`Fs::note_read`).
    fn accessed(&mut self, ino: Word) {
        self.fs.note_read(ino, now);
    }

    /// A handle no descriptor names any more: its file is closed. A
    /// process ended: forget its current directory and its umask.
    fn notice(&mut self, what: Word, x: Word) {
        let Some(x) = x.to_usize() else {
            return;
        };
        if what == NOTE_CLOSED && x < NF {
            self.files[x].ino = NO_INO;
        } else if what == NOTE_ENDED && x < NP {
            self.cwd[x] = NO_INO;
            self.umask[x] = UMASK_DEFAULT;
            // Its devices are gone from /dev with it.
            let server = word(x) + Word::ONE;
            for d in self.devs.iter_mut().filter(|d| d.server == server) {
                d.server = Word::ZERO;
            }
        }
    }

    fn call(&mut self, op: Word) -> Result<Word> {
        if op < Word::ZERO {
            return self.io(op);
        }
        if op == FS_BLOCK {
            // The disk as it is: no mount, which fsck may find fails.
            return self.block();
        }
        self.enter(op)?;
        match op {
            FS_OPEN => self.open(),
            FS_STAT => self.stat(),
            FS_SPAWN => self.spawnf(),
            FS_SPAWNAS => self.spawnfas(),
            FS_UNLINK => self.unlink(),
            FS_MKDIR => self.mkdir(),
            FS_RMDIR => self.rmdir(),
            FS_CHDIR => self.chdir(),
            FS_GETCWD => self.getcwd(),
            FS_STATFS => self.statfs(),
            FS_RENAME => self.rename(),
            FS_UTIMES => self.utimes(),
            FS_CHMOD => self.chmod(),
            FS_CHOWN => self.chown(),
            FS_UMASK => self.umask(),
            FS_DEVICES => self.devices(),
            _ => Err(E_INVAL),
        }
    }

    /// A descriptor call, from a descriptor this server gave: the handle
    /// in the first word.
    fn io(&mut self, op: Word) -> Result<Word> {
        if let Some(h) = self.a[0].to_usize().filter(|&h| (H_DEVICES..at::NHANDLE).contains(&h)) {
            return self.dev_io(op, h);
        }
        let h = self.a[0].to_usize().filter(|&h| h < NF && self.files[h].ino != NO_INO).ok_or(E_BADF)?;
        if op == IO_LSEEK {
            return self.lseek(h);
        }
        self.enter(op)?;
        match op {
            IO_READ => self.read(h),
            IO_WRITE => self.write(h),
            IO_READDIR => self.readdir(h),
            _ => Err(E_INVAL),
        }
    }

    /// Make sure the disk holds a filesystem, mounting it the first time:
    /// E_NOFS if it does not. A call that may change it settles first
    /// (`Fs::settle`): the release a delete's commit left due is written
    /// before this call changes anything, so a disk that refuses it fails
    /// this call with nothing done, and the delete's own answer, given
    /// when its commit landed, stays true.
    fn enter(&mut self, op: Word) -> Result<()> {
        if !self.fs.mounted {
            self.fs.mount().map_err(|e| if e == E_IO || e == E_NOMEM { e } else { E_NOFS })?;
        }
        if !reads_only(op) {
            self.fs.settle()?;
        }
        Ok(())
    }

    /// The caller's process's current directory.
    fn cwd(&self) -> Word {
        match self.whose.to_usize().and_then(|p| self.cwd.get(p)) {
            Some(&d) if d != NO_INO => d,
            _ => ROOT_INO,
        }
    }

    /// The caller's process's umask.
    fn mask(&self) -> Word {
        match self.whose.to_usize().and_then(|p| self.umask.get(p)) {
            Some(&m) => m,
            None => UMASK_DEFAULT,
        }
    }

    /// The mode a new file or directory gets: what the caller asked for
    /// less the umask. Checked only where a name is about to be made, so
    /// that an old caller's junk register, or the argument of an open of
    /// a file already there, never fails a call. The mask holds only the
    /// 0o777 bits, so a special bit asked for survives it. A binary set,
    /// B32, as the other mode arithmetic here.
    fn new_mode(&self, asked: Word) -> Result<Word> {
        if asked < Word::ZERO || asked > MODE_MAX {
            return Err(E_INVAL);
        }
        Ok(without(asked, bits(self.mask())))
    }

    /// Make `name` in `dir`, a file or directory (`typ`), asked for with
    /// mode `asked`: the one path of open's O_CREAT and mkdir, so that the
    /// group and the setgid bit are decided once. The mode goes through
    /// new_mode (the umask). The name's group is the directory's if that is
    /// setgid, else the caller's; a directory made in a setgid one is
    /// setgid too (after the umask, which cannot reach the bit); and a file
    /// asked for with the bit loses it unless the caller may keep it
    /// (Who::keeps_setgid). The group goes through Fs's `owner`, put back
    /// after, so tryfs and the host tool stay as they are.
    #[inline(never)]
    fn make(&mut self, dir: &Inode, name: &[Tryte], typ: Word, asked: Word) -> Result<Inode> {
        let mut mode = self.new_mode(asked)?;
        let inherit = any(dir.mode, bits(MODE_SETGID));
        // The caller's group is fs.owner's, which whom() set.
        let gid = if inherit { dir.gid } else { self.fs.owner.1 };
        if typ == T_DIR && inherit {
            mode = Word::from(bits(mode) | bits(MODE_SETGID));
        }
        if any(mode, bits(MODE_SETGID)) && !self.who.keeps_setgid(gid, typ == T_DIR) {
            mode = without(mode, bits(MODE_SETGID));
        }
        let owner = self.fs.owner;
        self.fs.owner.1 = gid;
        let made = self.fs.create(dir.ino, name, typ, mode);
        self.fs.owner = owner;
        made
    }

    /// Copy the path at `at` in the caller's memory: E_FAULT if it is not
    /// all there, E_NAMETOOLONG if it has no 0 within PATH_MAX + 1 trytes.
    fn path_in(&mut self, from: Word, out: &mut Path) -> Result<()> {
        let buf = sys::pathbuf();
        let mut n = PATH;
        if sys::call(SYS_COPYIN, &[self.caller, from, sys::addr(buf), word(PATH)]) != Word::ZERO {
            // It may end near the end of the caller's memory: a tryte at
            // a time, up to its 0.
            n = 0;
            loop {
                let (theirs, ours) = (moved(from, word(n)), sys::addr(buf.wrapping_add(n)));
                let r = sys::call(SYS_COPYIN, &[self.caller, theirs, ours, Word::ONE]);
                if r != Word::ZERO {
                    return Err(E_FAULT);
                }
                if self.tryte_at(n) == Tryte::ZERO {
                    break;
                }
                n += 1;
                if n == PATH {
                    return Err(E_NAMETOOLONG);
                }
            }
        }
        for i in 0..n {
            let c = self.tryte_at(i);
            if c == Tryte::ZERO {
                out.len = i;
                return Ok(());
            }
            out.c[i] = c;
        }
        Err(E_NAMETOOLONG)
    }

    /// Tryte `i` of the path buffer.
    fn tryte_at(&self, i: usize) -> Tryte {
        // The buffer's first word is centred one tryte past its start.
        let w = sys::word(sys::pathbuf().wrapping_add(1), i / 3);
        sys::trytes(w)[i % 3]
    }

    /// The call's path argument `k`, followed up to its last name.
    fn last(&mut self, k: usize, path: &mut Path) -> Result<tryfs::ops::Last> {
        self.path_in(self.a[k], path)?;
        let (cwd, who) = (self.cwd(), self.who);
        self.fs.walk_path_with(cwd, path.cps(), |d| who.may(d, MAY_EXEC))
    }

    /// The inode the call's path argument `k` names.
    #[inline(never)]
    fn resolve(&mut self, k: usize) -> Result<Word> {
        let mut path = Path::new();
        let path = &mut path;
        let last = self.last(k, path)?;
        match self.dev_of(&last, path) {
            // A device is no inode: what runs, enters or changes one
            // cannot have it.
            Some(dev) => Err(dev.map_or(E_NOENT, |_| E_PERM)),
            None => self.ino_of(&last, path),
        }
    }

    /// The inode `last` names in `path`.
    fn ino_of(&mut self, last: &tryfs::ops::Last, path: &Path) -> Result<Word> {
        if last.start == last.end {
            return Ok(last.dir); // the root, or a path of slashes
        }
        let dir = self.fs.iget(last.dir)?;
        self.fs.lookup(&dir, &path.c[last.start..last.end])?.ok_or(E_NOENT)
    }

    // --- /dev (#297) --------------------------------------------------------

    /// For a path whose last name is in /dev, the slot of the device it
    /// names: Some(None) for a name no server has registered, which is
    /// nothing, whatever the disk keeps there. None for any other path.
    fn dev_of(&self, last: &tryfs::ops::Last, path: &Path) -> Option<Option<usize>> {
        if !self.dev_set || last.dir != self.dev_ino || last.start == last.end {
            return None;
        }
        let name = &path.c[last.start..last.end];
        Some(self.devs.iter().position(|d| d.server != Word::ZERO && d.named(name)))
    }

    /// E_PERM for a name in /dev: nothing but a registered device is there,
    /// and nothing makes, removes or renames one.
    fn not_in_dev(&self, last: &tryfs::ops::Last) -> Result<()> {
        if self.dev_set && last.dir == self.dev_ino && last.start != last.end {
            return Err(E_PERM);
        }
        Ok(())
    }

    /// devices(): the devices descriptor, to this server's parent (init)
    /// alone, once. /dev is made then if the disk has none: root's, 0o755.
    fn devices(&mut self) -> Result<Word> {
        if self.devices_given || self.whose != self.parent()? {
            return Err(E_PERM);
        }
        let root = self.fs.iget(ROOT_INO)?;
        let name = [Tryte::new(100), Tryte::new(101), Tryte::new(118)]; // dev
        let ino = match self.fs.lookup(&root, &name)? {
            Some(ino) if self.fs.iget(ino)?.is_dir() => ino,
            Some(_) => return Err(E_NOTDIR),
            None => {
                let owner = self.fs.owner;
                self.fs.owner = (ROOT_UID, Word::ZERO);
                let made = self.fs.create(ROOT_INO, &name, T_DIR, Word::new(0o755));
                self.fs.owner = owner;
                made?.ino
            }
        };
        self.fs.commit()?;
        let fd = sys::call(SYS_GIVE, &[self.caller, word(H_DEVICES)]);
        if fd < Word::ZERO {
            return Err(fd);
        }
        (self.dev_ino, self.dev_set, self.devices_given) = (ino, true, true);
        Ok(fd)
    }

    /// This server's parent, the process the devices descriptor is for.
    fn parent(&self) -> Result<Word> {
        let me = sys::call(SYS_GETPID, &[]);
        let buf = sys::words();
        if sys::call(SYS_PROC, &[me, sys::addr(buf) + PI_STATE]) != Word::ZERO {
            return Err(E_PERM);
        }
        Ok(sys::word(buf, at::PI_PARENT / 3))
    }

    /// A call on the devices descriptor (IO_GRANT) or on a name's grant
    /// (IO_MKDEV).
    fn dev_io(&mut self, op: Word, h: usize) -> Result<Word> {
        if h == H_DEVICES {
            return if op == IO_GRANT { self.grant() } else { Err(E_INVAL) };
        }
        if op != IO_MKDEV {
            return Err(E_INVAL);
        }
        let (mode, size) = (self.a[1], self.a[2]);
        if mode < Word::ZERO || mode > Word::new(0o777) || size < Word::ZERO {
            return Err(E_INVAL);
        }
        let server = self.whose + Word::ONE;
        let d = &mut self.devs[h - H_DEVICES - 1];
        if d.server != Word::ZERO && d.server != server {
            return Err(E_BUSY);
        }
        (d.server, d.mode, d.size, d.time) = (server, mode, size, now());
        Ok(Word::ZERO)
    }

    /// grant(name): a descriptor for registering device `name`, its slot
    /// taken now (the same slot for a name granted again).
    fn grant(&mut self) -> Result<Word> {
        let mut path = Path::new();
        let path = &mut path;
        self.path_in(self.a[1], path)?;
        let name = path.cps();
        if name.is_empty() || name.len() > DEV_NAME || is_dots(name) || name.iter().any(|&c| c == SLASH) {
            return Err(E_INVAL);
        }
        let k = match self.devs.iter().position(|d| d.len != 0 && d.named(name)) {
            Some(k) => k,
            None => self.devs.iter().position(|d| d.len == 0).ok_or(E_NOROOM)?,
        };
        let d = &mut self.devs[k];
        if d.len == 0 {
            d.len = name.len();
            d.name[..d.len].copy_from_slice(name);
        }
        let fd = sys::call(SYS_GIVE, &[self.caller, word(H_DEVICES + 1 + k)]);
        if fd < Word::ZERO {
            return Err(fd);
        }
        Ok(fd)
    }

    /// Open device `k`, checked against its mode as a file's is, by
    /// passing the call to its server, which gives the descriptor and
    /// answers. Its server ended since: E_NOENT, as it is gone.
    fn open_dev(&mut self, k: usize, access: Word, flags: Word) -> Result<Word> {
        let d = self.devs[k];
        let want = match access {
            O_RDONLY => MAY_READ,
            O_WRONLY => MAY_WRITE,
            _ => Word::from(bits(MAY_READ) | bits(MAY_WRITE)),
        };
        if !self.who.may_as(d.mode, ROOT_UID, Word::ZERO, false, want) {
            return Err(E_ACCES);
        }
        if sys::call(SYS_PASS, &[self.caller, d.server - Word::ONE, flags, Word::ZERO]) != Word::ZERO {
            return Err(E_NOENT);
        }
        self.passed = true;
        Ok(Word::ZERO)
    }

    /// stat for device `k`: T_DEV, root's, the size its server registered
    /// (0 if none), its registration's time.
    fn stat_dev(&mut self, k: usize, to: Word) -> Result<Word> {
        let d = self.devs[k];
        let out = sys::words();
        for i in 0..at::STAT / 3 {
            sys::set_word(out, i, Word::ZERO);
        }
        let put = |offset: usize, w: Word| sys::set_word(out, offset / 3, w);
        put(at::ST_INO, dev_ino(k));
        put(at::ST_TYPE, T_DEV);
        put(at::ST_LINKS, Word::ONE);
        put(at::ST_MODE, d.mode);
        put(at::ST_UID, ROOT_UID);
        put(at::ST_SIZE, d.size);
        for offset in [at::ST_ATIME, at::ST_MTIME, at::ST_CTIME, at::ST_BTIME] {
            put(offset, d.time.secs);
            put(offset + 3, d.time.nanos);
        }
        self.copy_out(sys::addr(out) + ST_INO - Word::ONE, moved(to, ST_INO - Word::ONE), STAT)?;
        Ok(Word::ZERO)
    }

    /// The next entry of /dev's listing from position `pos`: the
    /// registered devices, in slot order, after . and .. (positions 0 and
    /// 1); a device at slot k leaves the listing at k + 3.
    fn readdir_dev(&mut self, h: usize, pos: Word) -> Result<Word> {
        let from = (pos - Word::new(2)).to_usize().unwrap_or(0);
        let Some(k) = (from..NDEV).find(|&k| self.devs[k].server != Word::ZERO) else {
            return Ok(Word::ZERO);
        };
        let d = self.devs[k];
        let mut name = [Tryte::ZERO; NAME_LEN + 1];
        name[..d.len].copy_from_slice(&d.name[..d.len]);
        let buf = self.out_trytes(&name);
        self.copy_out(buf, self.a[1], NAME_MAX + Word::ONE)?;
        self.taken = Some((h, word(k) + THREE, None));
        Ok(dev_ino(k))
    }

    /// E_ACCES unless the caller may write in directory `dir`: add,
    /// remove or rename a name there.
    fn writable(&mut self, dir: Word) -> Result<Inode> {
        let d = self.fs.iget(dir)?;
        self.who.check(&d, MAY_WRITE)?;
        Ok(d)
    }

    /// The caller may remove (or rename) `ino` from directory `dir`, which
    /// it may write in: unless the directory is sticky, where only the
    /// file's owner, the directory's or root may (E_PERM, as Unix's).
    fn removable(&mut self, dir: &Inode, ino: Word) -> Result<()> {
        if !any(dir.mode, bits(MODE_STICKY)) || self.who.owns(dir) {
            return Ok(());
        }
        if self.who.owns(&self.fs.iget(ino)?) { Ok(()) } else { Err(E_PERM) }
    }

    /// E_BUSY if some process has inode `ino` open or as its current
    /// directory: a descriptor or a directory must not name a gone inode.
    fn basics(&self, h: usize) -> Basics {
        let f = &self.files[h];
        Basics { ino: f.ino, pos: f.pos, flags: f.flags }
    }

    fn busy(&self, ino: Word) -> Result<()> {
        if self.dev_set && ino == self.dev_ino {
            return Err(E_BUSY); // /dev, which init's devices are in
        }
        // A loop, not the slice's contains: core's over Word stays a call.
        if self.files.iter().any(|f| f.ino == ino) || self.cwd.iter().any(|&d| d == ino) {
            return Err(E_BUSY);
        }
        Ok(())
    }

    /// Copy `n` trytes from `from` here to `to` in the caller's memory:
    /// E_FAULT if they do not all fit there.
    fn copy_out(&self, from: Word, to: Word, n: Word) -> Result<()> {
        if sys::call(SYS_COPYOUT, &[self.caller, from, to, n]) != Word::ZERO {
            return Err(E_FAULT);
        }
        Ok(())
    }

    /// E_FAULT unless `at` is a word's address.
    fn aligned(at: Word) -> Result<()> {
        if at < Word::ZERO || at % THREE != Word::ZERO {
            return Err(E_FAULT);
        }
        Ok(())
    }

    // --- the FS_ calls ------------------------------------------------------

    /// open(path, flags, mode): the caller's lowest free descriptor, at the start
    /// of the file or directory, for reading, writing or both (flags mod
    /// 3). O_CREAT makes an empty file if the name is free, O_TRUNC
    /// empties a file opened for writing, and O_APPEND writes at the end
    /// each time. A file O_CREAT makes has the mode in a5 less the umask
    /// (E_INVAL outside 0..=MODE_MAX, only when it is made). A directory
    /// opens for reading only. An open that fails has made and emptied
    /// nothing: the descriptor is reserved before the work and filled
    /// after its commit, last.
    #[inline(never)]
    fn open(&mut self) -> Result<Word> {
        let h = self.files.iter().position(|f| f.ino == NO_INO).ok_or(E_MFILE)?;
        // Four trits: the access, then O_CREAT, O_TRUNC and O_APPEND,
        // each 0 or 1. Word division, the machine's own.
        let flags = self.a[1];
        if flags < Word::ZERO || flags >= O_APPEND * THREE {
            return Err(E_INVAL);
        }
        if (flags / O_CREAT) % THREE > Word::ONE || (flags / O_TRUNC) % THREE > Word::ONE {
            return Err(E_INVAL);
        }
        // The caller's descriptor, kept for it before anything changes, so
        // that no free one is E_MFILE with nothing done. Any error from here
        // on is answered, and the answer frees it.
        let fd = sys::call(SYS_RESERVE, &[self.caller]);
        if fd < Word::ZERO {
            return Err(fd);
        }
        let access = flags % THREE;
        let creat = (flags / O_CREAT) % THREE == Word::ONE;
        let trunc = (flags / O_TRUNC) % THREE == Word::ONE;
        let mut path = Path::new();
        let path = &mut path;
        let mut made = false;
        let last = self.last(0, path)?;
        if let Some(dev) = self.dev_of(&last, path) {
            // A device, or no file at all: nothing is made in /dev, so
            // output sent to a device nobody serves fails here (#297).
            return self.open_dev(dev.ok_or(E_NOENT)?, access, flags);
        }
        let ino = if creat {
            let name = &path.c[last.start..last.end];
            if name.is_empty() {
                last.dir // the root, which is there
            } else {
                let dir = self.fs.iget(last.dir)?;
                match self.fs.lookup(&dir, name)? {
                    Some(ino) => ino,
                    None => {
                        self.who.check(&dir, MAY_WRITE)?;
                        let asked = self.a[2];
                        made = true;
                        self.make(&dir, name, T_FILE, asked)?.ino
                    }
                }
            }
        } else {
            self.ino_of(&last, path)?
        };
        let node = self.fs.iget(ino)?;
        if node.is_dir() && access != O_RDONLY {
            return Err(E_ISDIR);
        }
        if !made {
            // One the call made is the caller's to read and write, as on
            // Unix, whatever the mode.
            let want = match access {
                O_RDONLY => MAY_READ,
                O_WRONLY => MAY_WRITE,
                _ => Word::from(bits(MAY_READ) | bits(MAY_WRITE)),
            };
            self.who.check(&node, want)?;
        }
        if !node.is_dir() && access != O_RDONLY && trunc && !made && node.size > Word::ZERO {
            self.fs.truncate(ino)?;
            if !self.who.root() && any(node.mode, special()) {
                // The same rule as write: emptying a file is changing it.
                let mut emptied = self.fs.iget(ino)?;
                emptied.mode = without(emptied.mode, special());
                self.fs.iput(&emptied)?;
            }
        }
        // On the disk before the caller has a descriptor for it.
        self.fs.commit()?;
        // Last: nothing after the fill can fail before the reply (serve's
        // commit finds nothing to write), so a caller holding the
        // descriptor has the whole open. E_NOPROC if the caller's process
        // ended meanwhile: the open is on the disk, and nobody holds it.
        let filled = sys::call(SYS_FILL, &[self.caller, fd, word(h)]);
        if filled < Word::ZERO {
            return Err(filled);
        }
        self.files[h] = File { ino, pos: Word::ZERO, flags, cursor: Cursor::Dot, after: Key::empty() };
        Ok(fd)
    }

    /// stat(path, buffer): what path names, as the ST_ words at the buffer.
    #[inline(never)]
    fn stat(&mut self) -> Result<Word> {
        let to = self.a[1];
        Self::aligned(to)?;
        let mut path = Path::new();
        let path = &mut path;
        let last = self.last(0, path)?;
        if let Some(dev) = self.dev_of(&last, path) {
            return self.stat_dev(dev.ok_or(E_NOENT)?, to);
        }
        let ino = self.ino_of(&last, path)?;
        let node = self.fs.iget(ino)?;
        let blocks = self.blocks_of(ino)?;
        let out = sys::words();
        for i in 0..at::STAT / 3 {
            sys::set_word(out, i, Word::ZERO);
        }
        let put = |offset: usize, w: Word| sys::set_word(out, offset / 3, w);
        put(at::ST_INO, ino);
        put(at::ST_TYPE, node.typ);
        put(at::ST_LINKS, node.links);
        put(at::ST_SIZE, node.size);
        put(at::ST_MODE, node.mode);
        put(at::ST_UID, node.uid);
        put(at::ST_GID, node.gid);
        for (offset, t) in [(at::ST_ATIME, node.atime), (at::ST_MTIME, node.mtime), (at::ST_CTIME, node.ctime), (at::ST_BTIME, node.btime)] {
            put(offset, t.secs);
            put(offset + 3, t.nanos);
        }
        put(at::ST_BLOCKS, blocks);
        self.copy_out(sys::addr(out) + ST_INO - Word::ONE, moved(to, ST_INO - Word::ONE), STAT)?;
        Ok(Word::ZERO)
    }

    /// The data blocks inode `ino` has.
    fn blocks_of(&mut self, ino: Word) -> Result<Word> {
        let mut it = Item::new();
        let mut n = Word::ZERO;
        let mut k = Key::extent(ino, -Word::ONE);
        while self.fs.seek(&k, true, &mut it)? && it.key.ino() == ino && it.key.kind() == K_EXTENT {
            // A length is the disk's word, unchecked by the seek: damage
            // can make it anything, and a sum of words wraps. No file has
            // more blocks than the disk, so n stays within fs.blocks (at
            // most FS_MAX_BLOCKS), and a length past what is left is E_IO.
            let len = it.value[EX_LEN];
            if len < Word::ZERO || len > self.fs.blocks - n {
                return Err(E_IO);
            }
            n += len;
            k = it.key;
        }
        Ok(n)
    }

    /// spawnf(path, args, n): spawn as the caller, the record its
    /// arguments with every id KEEP_ID.
    #[inline(never)]
    fn spawnf(&mut self) -> Result<Word> {
        let runas = sys::runas();
        sys::set_word(runas, at::SA_ARGS / 3, self.a[1]);
        sys::set_word(runas, at::SA_N / 3, self.a[2]);
        for k in IDS {
            sys::set_word(runas, k, KEEP_ID);
        }
        self.spawn()
    }

    /// spawnfas(path, how): spawnf, with the arguments and the ids to run
    /// the child as in the record at how (SA_ words, the ids an RA_ record
    /// at SA_RUNAS), which only a root caller may name: svcd starts each
    /// service wholly as its own user so. The record is read and checked
    /// before the path is looked up, so a call that fails starts nothing.
    #[inline(never)]
    fn spawnfas(&mut self) -> Result<Word> {
        let from = self.a[1];
        Self::aligned(from)?;
        // Into the run-as buffer whole, so that its RA_ record is the one
        // the kernel reads, with no copying of fields.
        let buf = sys::runas();
        let theirs = moved(from, SA_ARGS - Word::ONE);
        if sys::call(SYS_COPYIN, &[self.caller, theirs, sys::addr(buf) - Word::ONE, SPAWNAS]) != Word::ZERO {
            return Err(E_FAULT);
        }
        // Every id before any is used, as the kernel checks its record: a
        // bad one is E_INVAL whoever asks. The server is root to the
        // kernel, so the kernel's spawnas would take any id from it:
        // whether the caller may name one is asked here.
        let mut named = false;
        for k in IDS {
            let id = sys::word(buf, k);
            if id < KEEP_ID {
                return Err(E_INVAL);
            }
            named |= id != KEEP_ID;
        }
        if named && !self.who.root() {
            return Err(E_PERM);
        }
        self.spawn()
    }

    /// Start the program file path names as the caller's child, with the
    /// arguments (SA_N trytes at SA_ARGS in the caller's memory) and the
    /// ids (each KEEP_ID to keep the caller's) of the FS_SPAWNAS record in
    /// the run-as buffer, which spawnf or spawnfas has filled. A file of
    /// any length: its blocks go through the windows NWIN at a time, the
    /// first lot to spawnas and each next to loadw, until the child has
    /// its whole image and starts. The child starts in the caller's
    /// current directory.
    #[inline(never)]
    fn spawn(&mut self) -> Result<Word> {
        let ino = self.resolve(0)?;
        let node = self.fs.iget(ino)?;
        if node.is_dir() {
            return Err(E_ACCES); // as Unix says for a directory
        }
        self.who.check(&node, MAY_EXEC)?;
        if node.size < EXEC_HEAD {
            return Err(E_NOEXEC);
        }
        // A setuid program runs as its owner and a setgid one in its
        // file's group, whatever user and group it was asked to run as,
        // as a Unix exec after setresuid would: the real ids are what was
        // asked (the caller's for spawnf), the supplementary groups the
        // caller's.
        let runas = sys::runas();
        if any(node.mode, bits(MODE_SETUID)) {
            sys::set_word(runas, (at::SA_RUNAS + at::RA_UID) / 3, node.uid);
        }
        if any(node.mode, bits(MODE_SETGID)) {
            sys::set_word(runas, (at::SA_RUNAS + at::RA_GID) / 3, node.gid);
        }
        // The first block is checked like any read (damage would pass for
        // a file that is no program, unlogged), and read straight into
        // window 0, where the first lot wants it, so that it is read and
        // summed once, not again by the lot. read_into asks that the
        // window not be dirty: nothing is yet, as this call has changed
        // nothing and every call before it committed or was aborted. A
        // file with no block 0 may be an inline program: its value goes
        // to window 0 instead, so that the header is read from window 0
        // whatever holds the file.
        let (first, sum) = self.fs.bmap_sum(ino, Word::ZERO)?;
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
        if magic != EXEC_MAGIC || size < Word::ZERO || size > node.size - EXEC_HEAD {
            return Err(E_NOEXEC);
        }
        let end = size + EXEC_HEAD; // the file's trytes that matter
        // The access time goes first, committed or dropped: the windows
        // are about to hold the program, so none may be dirty.
        self.accessed(ino);
        let mut child = E_NOPROC;
        let mut fb = Word::ZERO; // the next block to hand over
        loop {
            // The blocks the trytes still to come take, NWIN at most: the
            // ceiling of rest / PAGE as (rest - 1) / PAGE + 1, which cannot
            // wrap, where rest + PAGE - 1 does for an end near Word::MAX
            // (a damaged size). rest is at least 1 at every turn: end is
            // at least EXEC_HEAD at the first, and after it fb's blocks
            // end before the kernel's left, which the check below holds
            // to 1 to end. A word's division is one instruction; an
            // i64's is the translator's 64-bit helper, a long loop.
            let rest = end - fb * PAGE;
            let n = index(((rest - Word::ONE) / PAGE + Word::ONE).min(NWIN));
            // An inline program is at most INLINE_MAX trytes: one lot of
            // one window, copied again since the access time's commit may
            // have taken window 0.
            let got = if inline { self.inline_lot(ino) } else { self.lot(ino, fb, n) };
            if let Err(e) = got {
                // A child waiting for the rest would wait for good: the
                // kernel ends one only when its loader ends, and this
                // server does not. It is given up as nobody's child, since
                // the caller hears only the error and never its number,
                // and its slot and pages go back once it ends.
                if child >= Word::ZERO {
                    sys::call(SYS_LOADW, &[child, LOADW_ABANDON]);
                }
                return Err(e);
            }
            let left = if fb == Word::ZERO {
                // spawnas reads the ids from memory, so they sit in a
                // buffer of their own: words() is the out-buffer of every
                // node sum and stat, and a read in between would have
                // overwritten them.
                let args = [
                    Word::ZERO,
                    self.caller,
                    sys::word(runas, at::SA_ARGS / 3),
                    sys::word(runas, at::SA_N / 3),
                    sys::addr(runas) + SA_RUNAS,
                ];
                child = sys::call(SYS_SPAWNAS, &args);
                if child < Word::ZERO {
                    return Err(child);
                }
                let here = self.whose.to_usize().and_then(|p| self.cwd.get(p)).copied().unwrap_or(NO_INO);
                // A process number, 0 to NPROC - 1: the slots are found
                // by index, and one no index is has none.
                let c = child.to_usize().unwrap_or(NP);
                if let Some(d) = self.cwd.get_mut(c) {
                    *d = here;
                }
                let mask = self.mask();
                if let Some(m) = self.umask.get_mut(c) {
                    *m = mask;
                }
                sys::more(0) // a1: the trytes of its image still to come
            } else {
                sys::call(SYS_LOADW, &[child])
            };
            if left <= Word::ZERO {
                // Started, or killed before it had all of it (its parent
                // hears how it ended, as of any child).
                return Ok(child);
            }
            // The kernel's count is of the header's EXEC_SIZE, so below
            // end. One past it would put fb before the file, and the next
            // count wrong: given up, as a lot that fails.
            if left > end {
                sys::call(SYS_LOADW, &[child, LOADW_ABANDON]);
                return Err(E_IO);
            }
            fb = (end - left) / PAGE; // the kernel took whole windows
        }
    }

    /// Read the `n` blocks of program file `ino` from file block `fb` into
    /// windows 0 to n - 1, each checked against its sum before the kernel
    /// takes it, so that a damaged program never runs. Every block and
    /// sum is looked up first, an extent a lookup: the lookups may use
    /// any window.
    #[inline(never)]
    fn lot(&mut self, ino: Word, fb: Word, n: usize) -> Result<()> {
        let mut blocks = [NO_BLOCK; at::NWIN];
        let mut sums = [Word::ZERO; at::NWIN];
        self.fs.bmap_sums(ino, fb, &mut blocks[..n], &mut sums[..n])?;
        // A loop, not the slice's contains: core's over Word stays a call.
        if blocks[..n].iter().any(|&b| b == NO_BLOCK) {
            return Err(E_NOEXEC); // a hole: not one the tools make
        }
        for k in 0..n {
            self.fs.store.read_into(blocks[k], k)?;
            self.fs.check_data(k, blocks[k], sums[k])?;
        }
        Ok(())
    }

    /// Copy inline program `ino`'s value into window 0, a scratch window
    /// tied to no block, laid out as a first block would be (word k
    /// holds trytes 3k to 3k + 2): E_NOEXEC if it has none, a file with
    /// neither block 0 nor a value. No sum to check: the leaf's covers
    /// the value, and was checked when the leaf was loaded.
    #[inline(never)]
    fn inline_lot(&mut self, ino: Word) -> Result<()> {
        // Window 0 is made scratch before the walk, so that the leaf the
        // copy reads is the one the walk loaded, checked against its
        // parent's record of it. Made after, it could drop the leaf if
        // the leaf was in window 0, and node() would read it again
        // checking only its own sum, which a sound node in the wrong
        // place passes. Every window is clean (no call has changed
        // anything yet) and window 0 is the one used last, so the walk's
        // loads, at most DEPTH (8) of NWIN (9), take the others first;
        // copy_to_scratch refuses with E_IO if the leaf took window 0.
        self.fs.store.scratch(0)?;
        let (leaf, at, n) = self.fs.find_value(&Key::inline(ino))?.ok_or(E_NOEXEC)?;
        let l = self.fs.node(leaf)?;
        self.fs.store.copy_to_scratch(l, at, 0, n)
    }

    /// unlink(path): remove a file's name, and the file once it has no
    /// other. A directory is E_ISDIR, and a file some process has open
    /// E_BUSY.
    #[inline(never)]
    fn unlink(&mut self) -> Result<Word> {
        let mut path = Path::new();
        let path = &mut path;
        let last = self.last(0, path)?;
        self.not_in_dev(&last)?;
        let name = &path.c[last.start..last.end];
        if name.is_empty() {
            return Err(E_ISDIR); // the root
        }
        if is_dots(name) {
            return Err(E_INVAL);
        }
        let dir = self.fs.iget(last.dir)?;
        let ino = self.fs.lookup(&dir, name)?.ok_or(E_NOENT)?;
        self.who.check(&dir, MAY_WRITE)?;
        self.removable(&dir, ino)?;
        if !self.fs.iget(ino)?.is_dir() {
            self.busy(ino)?;
        }
        self.fs.unlink(last.dir, name)?;
        Ok(Word::ZERO)
    }

    /// mkdir(path, mode): a new, empty directory with `mode` less the umask.
    #[inline(never)]
    fn mkdir(&mut self) -> Result<Word> {
        let mut path = Path::new();
        let path = &mut path;
        let last = self.last(0, path)?;
        self.not_in_dev(&last)?;
        let name = &path.c[last.start..last.end];
        if name.is_empty() {
            return Err(E_EXIST); // the root
        }
        let dir = self.fs.iget(last.dir)?;
        if self.fs.lookup(&dir, name)?.is_some() {
            return Err(E_EXIST); // before E_ACCES, as on Unix
        }
        self.who.check(&dir, MAY_WRITE)?;
        let asked = self.a[1];
        self.make(&dir, name, T_DIR, asked)?;
        Ok(Word::ZERO)
    }

    /// rmdir(path): remove a directory holding nothing but . and .. . One
    /// a process has open, or as its current directory, is E_BUSY, as is
    /// the root.
    #[inline(never)]
    fn rmdir(&mut self) -> Result<Word> {
        let mut path = Path::new();
        let path = &mut path;
        let last = self.last(0, path)?;
        self.not_in_dev(&last)?;
        let name = &path.c[last.start..last.end];
        if name.is_empty() {
            return Err(E_BUSY);
        }
        if is_dots(name) {
            return Err(E_INVAL);
        }
        let dir = self.fs.iget(last.dir)?;
        if let Some(ino) = self.fs.lookup(&dir, name)? {
            self.who.check(&dir, MAY_WRITE)?;
            self.removable(&dir, ino)?;
            // Not empty before busy, as the shell's own directory with
            // files in it is "not empty" on Unix too.
            if self.fs.iget(ino)?.is_dir() && self.fs.dir_empty(ino)? {
                self.busy(ino)?;
            }
        }
        self.fs.rmdir(last.dir, name)?;
        Ok(Word::ZERO)
    }

    /// chdir(path): make the directory path names the caller's current one.
    #[inline(never)]
    fn chdir(&mut self) -> Result<Word> {
        let ino = self.resolve(0)?;
        let node = self.fs.iget(ino)?;
        if !node.is_dir() {
            return Err(E_NOTDIR);
        }
        self.who.check(&node, MAY_EXEC)?;
        if let Some(c) = self.whose.to_usize().and_then(|p| self.cwd.get_mut(p)) {
            *c = ino;
        }
        Ok(Word::ZERO)
    }

    /// umask(mask): the caller's process's mask becomes `mask`, or stays
    /// when it is KEEP_ID; the previous one.
    #[inline(never)]
    fn umask(&mut self) -> Result<Word> {
        let mask = self.a[0];
        if mask != KEEP_ID && (mask < Word::ZERO || mask > UMASK_MAX) {
            return Err(E_INVAL);
        }
        let old = self.mask();
        if mask != KEEP_ID {
            if let Some(m) = self.whose.to_usize().and_then(|p| self.umask.get_mut(p)) {
                *m = mask;
            }
        }
        Ok(old)
    }

    /// getcwd(buffer, n): the path from the root to the caller's current
    /// directory, ended with 0, to the buffer if n trytes hold it: its
    /// length. It is put together from the end back, a name at a time,
    /// each directory's parent's entry for it giving its name.
    #[inline(never)]
    fn getcwd(&mut self) -> Result<Word> {
        let mut path = Path::new();
        let path = &mut path;
        let mut start = PATH - 1; // path.c[start..PATH - 1] so far
        let mut dir = self.cwd();
        let mut name = [Tryte::ZERO; NAME_LEN];
        while dir != ROOT_INO {
            let n = self.fs.name_in_parent(dir, &mut name)?;
            if start < n + 1 {
                return Err(E_NAMETOOLONG);
            }
            start -= n;
            path.c[start..start + n].copy_from_slice(&name[..n]);
            start -= 1;
            path.c[start] = SLASH;
            dir = self.fs.iget(dir)?.parent;
        }
        if start == PATH - 1 {
            start -= 1;
            path.c[start] = SLASH; // the root alone is /
        }
        let len = word(PATH - 1 - start);
        if len + Word::ONE > self.a[1] {
            return Err(E_NOROOM);
        }
        path.c[PATH - 1] = Tryte::ZERO;
        let buf = self.out_trytes(&path.c[start..]);
        self.copy_out(buf, self.a[0], len + Word::ONE)?;
        Ok(len)
    }

    /// Lay code points out as trytes in the words buffer: its first tryte.
    fn out_trytes(&self, cps: &[Tryte]) -> Word {
        let out = sys::words();
        let c = |i: usize| cps.get(i).map_or(Word::ZERO, |&t| Word::from(t));
        // A tryte up is nine trits up: the machine's shift, one instruction.
        for j in 0..cps.len().div_ceil(3) {
            let w = c(3 * j) + (c(3 * j + 1) + c(3 * j + 2).shl_trits(9)).shl_trits(9);
            sys::set_word(out, j, w);
        }
        sys::addr(out) - Word::ONE
    }

    /// statfs(buffer): how full the disk is, as the SF_ words at the
    /// buffer.
    #[inline(never)]
    /// block(block, buffer): the block as the disk holds it, for fsck,
    /// which may not call the disk server itself (only the file server has
    /// its descriptor). Root only: it reads past every file's permissions.
    /// Not from the windows, whose blocks may be ahead of the disk, but
    /// into a page of its own, taken from the heap the first time, then
    /// copied out whole.
    fn block(&mut self) -> Result<Word> {
        if !self.who.root() {
            return Err(E_PERM);
        }
        if self.raw == Word::ZERO {
            let end = sys::call(SYS_BRK, &[BRK_QUERY]);
            if sys::call(SYS_BRK, &[end + PAGE]) < Word::ZERO {
                return Err(E_NOMEM);
            }
            self.raw = end - BLOCK_T0; // its first tryte at the old break
        }
        let r = win::disk(IO_READ, self.a[0], self.raw);
        if r != Word::ZERO {
            return Err(r);
        }
        let to = self.a[1];
        if sys::call(SYS_COPYOUT, &[self.caller, self.raw + BLOCK_T0, to + BLOCK_T0, PAGE]) != Word::ZERO {
            return Err(E_FAULT);
        }
        Ok(Word::ZERO)
    }

    fn statfs(&mut self) -> Result<Word> {
        let to = self.a[0];
        Self::aligned(to)?;
        let out = sys::words();
        // What an ordinary call can use, as Unix's f_bavail: the reserve
        // is for the calls that free space (unlink, truncate, rename),
        // so a program that reads "free" to decide whether to write
        // stops about where the server would refuse it: a write also
        // copies its path.
        let free = (self.fs.free_blocks() - self.fs.reserve()).max(Word::ZERO);
        let ifree = free * INODES_PER_BLOCK;
        let put = |offset: usize, w: Word| sys::set_word(out, offset / 3, w);
        put(at::SF_BLOCKS, self.fs.blocks);
        put(at::SF_BFREE, free);
        // The superblock's count is the disk's word, which no mount
        // checks; ifree is at most FS_MAX_BLOCKS times INODES_PER_BLOCK.
        // A count damage made too large says Word::MAX, not a wrapped one.
        put(at::SF_INODES, self.fs.inodes.min(Word::MAX - ifree) + ifree);
        put(at::SF_IFREE, ifree);
        self.copy_out(sys::addr(out) + SF_BLOCKS - Word::ONE, moved(to, SF_BLOCKS - Word::ONE), STATFS)?;
        Ok(Word::ZERO)
    }

    /// rename(from, to): give what from names the name to, replacing a
    /// file of that name unless a process has it open (E_BUSY). The root
    /// can neither move (E_BUSY) nor be replaced (E_EXIST).
    #[inline(never)]
    fn rename(&mut self) -> Result<Word> {
        let mut from = Path::new();
        let from = &mut from;
        let a = self.last(0, from)?;
        if a.start == a.end {
            return Err(E_BUSY);
        }
        let mut to = Path::new();
        let to = &mut to;
        let b = self.last(1, to)?;
        if b.start == b.end {
            return Err(E_EXIST);
        }
        self.not_in_dev(&a)?;
        self.not_in_dev(&b)?;
        let (fname, tname) = (&from.c[a.start..a.end], &to.c[b.start..b.end]);
        let sdir = self.writable(a.dir)?;
        let tdir = self.writable(b.dir)?;
        if self.dev_set {
            // /dev neither moves nor is replaced.
            for (dir, name) in [(&sdir, fname), (&tdir, tname)] {
                if self.fs.lookup(dir, name)? == Some(self.dev_ino) {
                    return Err(E_BUSY);
                }
            }
        }
        if !is_dots(fname) {
            let moving = self.fs.lookup(&sdir, fname)?.ok_or(E_NOENT)?;
            self.removable(&sdir, moving)?;
            if a.dir != b.dir {
                // A directory moving elsewhere has its .. rewritten.
                let m = self.fs.iget(moving)?;
                if m.is_dir() {
                    self.who.check(&m, MAY_WRITE)?;
                }
            }
        }
        if !is_dots(tname) {
            if let Some(old) = self.fs.lookup(&tdir, tname)? {
                self.removable(&tdir, old)?;
            }
        }
        if !is_dots(tname) {
            if let Some(old) = self.fs.lookup(&tdir, tname)? {
                let src = self.fs.iget(a.dir)?;
                if self.fs.lookup(&src, fname)? != Some(old) {
                    self.busy(old)?;
                }
            }
        }
        self.fs.rename(a.dir, fname, b.dir, tname)?;
        Ok(Word::ZERO)
    }

    /// utimes(path, times): its access and modification times.
    #[inline(never)]
    fn utimes(&mut self) -> Result<Word> {
        let from = self.a[1];
        Self::aligned(from)?;
        let ino = self.resolve(0)?;
        let buf = sys::words();
        // Two times, two words each: 12 trytes.
        let (theirs, ours) = (moved(from, -Word::ONE), sys::addr(buf) - Word::ONE);
        if sys::call(SYS_COPYIN, &[self.caller, theirs, ours, Word::new(12)]) != Word::ZERO {
            return Err(E_FAULT);
        }
        let mut node = self.fs.iget(ino)?;
        // Its owner (or root) may set any times; anyone who may write
        // it, only now for both, as touch does.
        let to_now = sys::word(buf, 1) == UTIME_NOW && sys::word(buf, 3) == UTIME_NOW;
        if !self.who.owns(&node) {
            if !to_now {
                return Err(E_PERM);
            }
            self.who.check(&node, MAY_WRITE)?;
        }
        let now = self.fs.now;
        let set = |t: &mut Time, i: usize| -> Result<()> {
            let (secs, nanos) = (sys::word(buf, i), sys::word(buf, i + 1));
            if nanos == UTIME_NOW {
                *t = now;
            } else if nanos >= Word::ZERO && nanos <= Word::new(999_999_999) {
                *t = Time { secs, nanos };
            } else if nanos != UTIME_OMIT {
                return Err(E_INVAL);
            }
            Ok(())
        };
        set(&mut node.atime, 0)?;
        set(&mut node.mtime, 2)?;
        node.ctime = now;
        self.fs.iput(&node)?;
        Ok(Word::ZERO)
    }

    /// chmod(path, mode): its permissions.
    #[inline(never)]
    fn chmod(&mut self) -> Result<Word> {
        let mode = self.a[1];
        if mode < Word::ZERO || mode > MODE_MAX {
            return Err(E_INVAL);
        }
        let who = self.who;
        self.change(|node| {
            if !who.owns(node) {
                return Err(E_PERM);
            }
            node.mode = mode;
            // As Linux does, an owner outside the file's group cannot set
            // its setgid bit: it would run the file with a group it is not
            // in. The same predicate as creation (Who::keeps_setgid).
            if !who.keeps_setgid(node.gid, node.is_dir()) {
                node.mode = without(node.mode, bits(MODE_SETGID));
            }
            Ok(())
        })
    }

    /// chown(path, uid, gid): its owner and group.
    #[inline(never)]
    fn chown(&mut self) -> Result<Word> {
        let (uid, gid) = (self.a[1], self.a[2]);
        if (uid < Word::ZERO && uid != KEEP_ID) || (gid < Word::ZERO && gid != KEEP_ID) {
            return Err(E_INVAL);
        }
        let who = self.who;
        self.change(|node| {
            if !who.root() {
                // Its owner may give it one of its own groups, and that
                // is all: no one but root gives a file away.
                let to_self = uid == KEEP_ID || uid == node.uid;
                if node.uid != who.uid || !to_self || (gid != KEEP_ID && !who.in_group(gid)) {
                    return Err(E_PERM);
                }
                // As Unix does, a file that changes hands is no longer setuid.
                node.mode = without(node.mode, special());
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

    /// Change what the path names, which changes its change time.
    fn change(&mut self, f: impl FnOnce(&mut Inode) -> Result<()>) -> Result<Word> {
        let ino = self.resolve(0)?;
        let mut node = self.fs.iget(ino)?;
        f(&mut node)?;
        node.ctime = self.fs.now;
        self.fs.iput(&node)?;
        Ok(Word::ZERO)
    }

    // --- the descriptor calls -------------------------------------------------

    /// read(handle, buffer, n): copy up to n trytes from the position,
    /// no further than its block's end: how many, 0 at the end.
    #[inline(never)]
    fn read(&mut self, h: usize) -> Result<Word> {
        let f = self.basics(h);
        if f.flags % THREE == O_WRONLY {
            return Err(E_BADF);
        }
        let n = self.a[2];
        if n < Word::ZERO {
            return Err(E_INVAL);
        }
        // Lent, not copied: a read wants the type and the size, and this is
        // the call a cached file is read by, over and over.
        let (dir, size) = self.fs.with_inode(f.ino, |node| (node.is_dir(), node.size))?;
        if dir {
            return Err(E_ISDIR);
        }
        // At or past the end, even of a size damage made negative, or for
        // nothing: no trytes. Before the end, size - pos is 1 to Word::MAX
        // (pos is not negative), so it cannot wrap, and count is at least 1.
        if f.pos >= size || n == Word::ZERO {
            return Ok(Word::ZERO);
        }
        let count = n.min(size - f.pos).min(PAGE - in_block(f.pos));
        // Through read_at, inline or in a block: E_IO for trytes that are
        // not the ones written (the leaf's sum or the block's), checked
        // once a load, not once a read.
        match self.fs.read_at(f.ino, f.pos)? {
            Span::Zeros => self.zeros_out(self.a[1], count)?,
            Span::At(s, t) => self.copy_out(win::first_tryte(s) + word(t), self.a[1], count)?,
        }
        self.accessed(f.ino);
        self.taken = Some((h, f.pos + count, None));
        Ok(count)
    }

    /// Copy `n` zeros to `to` in the caller's memory: a hole.
    fn zeros_out(&self, to: Word, n: Word) -> Result<()> {
        static ZEROS: [u8; 729] = [0; 729];
        let mut done = Word::ZERO;
        while done < n {
            let k = (n - done).min(word(ZEROS.len()));
            self.copy_out(sys::addr(ZEROS.as_ptr()), moved(to, done), k)?;
            done += k;
        }
        Ok(())
    }

    /// write(handle, buffer, n): copy up to n trytes from the buffer to
    /// the file at the position (its end, with O_APPEND), no further than
    /// the end of the block the position is in: how many.
    #[inline(never)]
    fn write(&mut self, h: usize) -> Result<Word> {
        let f = self.basics(h);
        if f.flags % THREE == O_RDONLY {
            return Err(E_BADF);
        }
        let n = self.a[2];
        if n < Word::ZERO {
            return Err(E_INVAL);
        }
        if n == Word::ZERO {
            return Ok(Word::ZERO);
        }
        // Only the size is wanted here: the inode that is changed is the
        // one read again after the data is in, as write_at may have moved
        // it.
        let size = self.fs.with_inode(f.ino, |node| node.size)?;
        let pos = if (f.flags / O_APPEND) % THREE == Word::ONE { size } else { f.pos };
        let count = n.min(PAGE - in_block(pos));
        // A buffer that is not all the caller's fails the call, which is
        // then aborted, so nothing of it stays. Through write_at, which
        // keeps a small file inline and moves one that outgrows that.
        let (caller, from) = (self.caller, self.a[1]);
        let (at, n) = (pos, count);
        self.fs.write_at(f.ino, at, n, |st, s, t| {
            if sys::call(SYS_COPYIN, &[caller, from, win::first_tryte(s) + word(t), count]) != Word::ZERO {
                return Err(E_FAULT);
            }
            st.mark_dirty(s);
            Ok(())
        })?;
        let mut node = self.fs.iget(f.ino)?;
        node.size = node.size.max(at + n);
        node.mtime = self.fs.now;
        node.ctime = self.fs.now;
        // As Linux does, a write by anyone but root ends a setuid or setgid
        // program: whoever may write it could otherwise run their own
        // code as its owner. This call's caller, not the descriptor's opener.
        if !self.who.root() {
            node.mode = without(node.mode, special());
        }
        self.fs.iput(&node)?;
        self.moved = Some((h, pos + count));
        Ok(count)
    }

    /// lseek(handle, offset, whence): the position, set from the start,
    /// where it is or the end. It may pass the end of a file, but not its
    /// start; a directory may only go back to its start.
    #[inline(never)]
    fn lseek(&mut self, h: usize) -> Result<Word> {
        let f = self.basics(h);
        let from = match self.a[2] {
            SEEK_SET => Word::ZERO,
            SEEK_CUR => f.pos,
            SEEK_END => {
                self.enter(IO_LSEEK)?;
                self.fs.with_inode(f.ino, |node| node.size)?
            }
            _ => return Err(E_INVAL),
        };
        // A position is a word, which the answer carries whole and tryfs
        // takes, and not negative. The bounds on the offset are words, so
        // the sum cannot wrap: -from is one for any from (the range is
        // symmetric), and Word::MAX - from is for a from not negative. A
        // negative from, a size damage made, has no upper bound that is a
        // word, and needs none: the sum of it and any word is one.
        let off = self.a[1];
        if off < -from || (from > Word::ZERO && off > Word::MAX - from) {
            return Err(E_INVAL);
        }
        let pos = from + off;
        // Back at the start, a listing starts again.
        self.taken = Some((h, pos, if pos == Word::ZERO { Some(Cursor::Dot) } else { None }));
        Ok(pos)
    }

    /// readdir(handle, buffer): the next entry of a directory, `.` and
    /// `..` first: its name to the buffer, NAME_MAX + 1 trytes, and its
    /// inode as the result; 0 at the end.
    #[inline(never)]
    fn readdir(&mut self, h: usize) -> Result<Word> {
        let f = self.files[h];
        let dir = self.fs.iget(f.ino)?;
        if !dir.is_dir() {
            return Err(E_NOTDIR);
        }
        // The position after an entry here would be past a word: refused,
        // with nothing given or moved, rather than wrapped.
        if f.pos == Word::MAX {
            return Err(E_INVAL);
        }
        if self.dev_set && dir.ino == self.dev_ino && matches!(f.cursor, Cursor::First | Cursor::After) {
            return self.readdir_dev(h, f.pos);
        }
        let mut name = [Tryte::ZERO; NAME_LEN + 1];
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
                let after = if f.cursor == Cursor::After { Some(&f.after) } else { None };
                if !self.fs.next_entry(dir.ino, after, &mut it)? {
                    return Ok(Word::ZERO);
                }
                let mut cps = [Tryte::ZERO; NAME_LEN];
                let n = it.key.name_with(&mut cps, sys::trytes);
                name[..n].copy_from_slice(&cps[..n]);
                (it.value[DE_INO], n, Cursor::After)
            }
        };
        name[n] = Tryte::ZERO;
        let buf = self.out_trytes(&name);
        // The cursor moves only once the name is out and answered: a
        // listing that reports E_FAULT, or whose caller has gone, gives
        // the same entry again.
        self.copy_out(buf, self.a[1], NAME_MAX + Word::ONE)?;
        if next == Cursor::After {
            self.listed = it.key;
        }
        self.taken = Some((h, f.pos + Word::ONE, Some(next)));
        Ok(ino)
    }
}
