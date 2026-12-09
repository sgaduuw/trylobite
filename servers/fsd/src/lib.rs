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

#![no_std]

mod sys;
mod win;

use tryfs::key::NAME_LEN;
use tryfs::layout::*;
use tryfs::consts::{DE_INO, EX_LEN, K_EXTENT, NO_BLOCK, NO_INO, ROOT_INO, T_DIR, T_FILE};
use tryfs::consts::{E_ACCES, E_BADF, E_BUSY, E_EXIST, E_FAULT, E_INVAL, E_IO, E_ISDIR, E_MFILE, E_NAMETOOLONG, E_NOENT, E_NOEXEC, E_NOFS, E_NOMEM, E_NOPROC, E_NOROOM, E_NOTDIR, E_PERM};
use tryfs::inline::Span;
use tryfs::ops::is_dots;
use tryfs::tree::Item;
use tryfs::{Fs, Inode, Key, Result, Store, Time};

use trynum::{Tryte, Word};
use win::Windows;

// Code points: '.' and '/'.
const DOT: Tryte = Tryte::new(46);
const SLASH: Tryte = Tryte::new(47);

const NF: usize = NFILE as usize;
const NP: usize = NPROC as usize;
const PATH: usize = PATH_MAX as usize + 1;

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
    pos: i64,
    flags: i32,
    cursor: Cursor,
    after: Key,
}

/// What a call on an open file needs of it, without its directory
/// cursor's key, which is big to copy.
#[derive(Clone, Copy)]
struct Basics {
    ino: Word,
    pos: i64,
    flags: i32,
}

const CLOSED: File = File { ino: NO_INO, pos: 0, flags: 0, cursor: Cursor::Dot, after: Key::empty() };

/// The words of the run-as buffer (`sys::runas()`, an FS_SPAWNAS record)
/// that hold its RA_ record, every one an id: indices, as usize, which
/// the 32-bit target counts with in half the instructions of an i64.
const IDS: core::ops::Range<usize> = (SA_RUNAS / 3) as usize..((SA_RUNAS + RUNAS) / 3) as usize;

/// Who a call is for: its process's effective ids and supplementary
/// groups (getcred), which the permissions are checked against.
#[derive(Clone, Copy)]
struct Who {
    uid: i64,
    gid: i64,
    ngroups: usize,
    groups: [i64; NGROUPS as usize],
}

impl Who {
    fn root(&self) -> bool {
        self.uid == ROOT_UID
    }

    fn in_group(&self, g: i64) -> bool {
        self.gid == g || self.groups[..self.ngroups].contains(&g)
    }

    /// Whether it may do `want` (MAY_ bits) to `node`, as Unix decides:
    /// the owner's bits if it owns it, else the group's if it is in the
    /// group, else the others'. Root may do anything but run a file no
    /// class may run.
    fn may(&self, node: &Inode, want: i64) -> bool {
        let mode = node.mode.to_i64() as i32; // i32: the machine's own shifts
        if self.root() {
            return want & MAY_EXEC == 0 || node.is_dir() || mode & 0o111 != 0;
        }
        let bits = if node.uid.to_i64() == self.uid {
            mode >> 6
        } else if self.in_group(node.gid.to_i64()) {
            mode >> 3
        } else {
            mode
        };
        bits as i64 & want == want
    }

    /// E_ACCES unless it may do `want` to `node`.
    fn check(&self, node: &Inode, want: i64) -> Result<()> {
        if self.may(node, want) { Ok(()) } else { Err(E_ACCES) }
    }

    /// Whether a new name of group `gid` may keep a setgid bit it asked
    /// for: root may, a directory does (the design clears the bit on a
    /// file only), and so does a caller in `gid`. Without that, someone
    /// could make a file in another group's setgid directory, with the
    /// bit and any program in it, and run it in a group it is not in.
    fn keeps_setgid(&self, gid: i64, is_dir: bool) -> bool {
        self.root() || is_dir || self.in_group(gid)
    }

    /// Whether it may change `node`'s permissions and times: its owner or root.
    fn owns(&self, node: &Inode) -> bool {
        self.root() || node.uid.to_i64() == self.uid
    }
}

struct Server {
    fs: Fs<Windows>,
    files: [File; NF],
    cwd: [Word; NP], // each process's current directory; NO_INO for the root
    /// Each process's file creation mask. Initialised to UMASK_DEFAULT in
    /// server() rather than zero meaning the default: zero is a real
    /// mask, and would leave every process's files open to all.
    umask: [i64; NP],
    caller: i64,
    whose: i64,
    who: Who,
    /// The call's words after its operation.
    a: [i64; 3],
    /// Where a write leaves its file's position: (handle, position),
    /// applied by serve once the write's commit lands, since a write the
    /// disk refused did not happen and must not move it.
    moved: Option<(usize, i64)>,
    /// Where a read, a seek or a listing leaves its file: (handle,
    /// position, the listing's cursor if it moves), applied by serve only
    /// once the reply has reached the caller. Such a call changes nothing
    /// on the disk, so what it did happen is its answer: a caller ended
    /// before it, and the descriptor's other holders must find the file
    /// where it was. Not `moved`: a write has happened once its commit
    /// lands, answered or not.
    taken: Option<(usize, i64, Option<Cursor>)>,
    /// The key a listing's cursor moves after, with `taken`.
    listed: Key,
}

/// The server's state, a few pages (the bit sets of which blocks are in
/// use, a record for each of NFILE files and a directory for each of
/// NPROC processes), in its heap rather than its image, where those
/// zeros would take pages, and so twice as many of RAM. brk's pages are
/// zeroed, so only what is not zero in a new server is set.
fn server() -> &'static mut Server {
    let start = sys::call(SYS_BRK, BRK_QUERY, 0, 0, 0, 0); // the heap's start
    let at = (start + 7) & !7; // as Rust aligns an i64
    let end = at + core::mem::size_of::<Server>() as i64;
    if sys::call(SYS_BRK, end, 0, 0, 0, 0) < 0 {
        sys::exit(E_NOMEM.to_i64());
    }
    let p = at as usize as *mut Server;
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

/// The file block a position is in, and where in it: positions are
/// below 2^31, so u32 division, which the machine does itself, serves
/// (an i64's takes a long loop).
fn in_block(pos: i64) -> (i64, i64) {
    let p = pos as u32;
    ((p / PAGE as u32) as i64, (p % PAGE as u32) as i64)
}

/// Whether call `op` only reads: it changes nothing but now and then an
/// access time, which is its own best-effort commit (Server::accessed).
/// Such a call takes no time stamp and does not settle.
fn reads_only(op: i64) -> bool {
    matches!(op, IO_READ | IO_LSEEK | IO_READDIR | FS_STAT | FS_GETCWD | FS_STATFS)
}

/// The time of day, as tryfs keeps it.
fn now() -> Time {
    let (secs, nanos) = sys::clock();
    Time { secs: Word::new(secs), nanos: Word::new(nanos) }
}

/// `mode` less the mode bits `bits`: i64 bit operations, which Word has none of.
fn without(mode: Word, bits: i64) -> Word {
    Word::new(mode.to_i64() & !bits)
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    trysys::abort()
}

/// Start here (servers/fsd/fsd.s): find the disk server, waiting for it to
/// start, then register, then answer calls for ever. A second file
/// server finds the name taken, and leaves with why.
#[unsafe(no_mangle)]
pub extern "C" fn fsd_main() -> ! {
    let srv = server();
    sys::call(SYS_NAME, sys::addr(b"fsd\0".as_ptr()), 0, 0, 0, 0);
    let disk = sys::call(SYS_LOOKUP, sys::addr(b"disk\0".as_ptr()), LOOKUP_WAIT, 0, 0, 0);
    if disk >= 0 && sys::more(0) == DISK_PROTOCOL {
        srv.fs.store.disk = disk;
    }
    let r = sys::call(SYS_REGISTER, sys::addr(b"fs\0".as_ptr()), FS_PROTOCOL, 0, 0, 0);
    if r < 0 {
        sys::exit(r);
    }
    loop {
        srv.serve();
    }
}

impl Server {
    /// Take one call or notice and answer it.
    fn serve(&mut self) {
        let who = sys::call(SYS_RECEIVE, 0, 0, 0, 0, 0);
        let op = sys::more(0);
        self.a = [sys::more(1), sys::more(2), sys::more(3)];
        if who == FROM_KERNEL {
            self.notice(op, self.a[0]);
            return;
        }
        self.caller = who;
        self.whose = sys::more(4);
        if op >= 0 || op == IO_WRITE {
            // A file call: whom it is for. A write is the one descriptor
            // call that also needs it, for it clears setuid and setgid
            // for anyone but root, and that is the process writing now,
            // not whoever opened the descriptor or called last. Other
            // descriptor calls were checked when the file was opened.
            if let Err(e) = self.whom() {
                sys::call(SYS_REPLY, self.caller, e.to_i64(), 0, 0, 0);
                return;
            }
        }
        // The time, for what the call changes.
        if !reads_only(op) {
            self.stamp();
        }
        self.moved = None;
        self.taken = None;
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
                sys::bad_sum(self.fs.bad_block.to_i64());
            }
            self.fs.bad_block = NO_BLOCK;
        }
        let answer = match result {
            Ok(v) => v,
            Err(e) => e.to_i64(),
        };
        if sys::call(SYS_REPLY, self.caller, answer, 0, 0, 0) == 0 && result.is_ok() {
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
        if sys::call(SYS_GETCRED, self.whose, sys::addr(buf) + CR_RUID, 0, 0, 0) != 0 {
            return Err(E_NOPROC);
        }
        let w = |at: i64| sys::word(buf, (at as u32 / 3) as usize);
        let ngroups = (w(CR_NGROUPS) as usize).min(NGROUPS as usize);
        let mut groups = [0; NGROUPS as usize];
        for (k, g) in groups.iter_mut().enumerate().take(ngroups) {
            *g = w(CR_GROUPS + 3 * k as i64);
        }
        self.who = Who { uid: w(CR_EUID), gid: w(CR_EGID), ngroups, groups };
        self.fs.owner = (Word::new(self.who.uid), Word::new(self.who.gid));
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
    fn notice(&mut self, what: i64, x: i64) {
        if what == NOTE_CLOSED && (0..NF as i64).contains(&x) {
            self.files[x as usize].ino = NO_INO;
        } else if what == NOTE_ENDED && (0..NP as i64).contains(&x) {
            self.cwd[x as usize] = NO_INO;
            self.umask[x as usize] = UMASK_DEFAULT;
        }
    }

    fn call(&mut self, op: i64) -> Result<i64> {
        if op < 0 {
            return self.io(op);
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
            _ => Err(E_INVAL),
        }
    }

    /// A descriptor call, from a descriptor this server gave: the handle
    /// in the first word.
    fn io(&mut self, op: i64) -> Result<i64> {
        let h = self.a[0];
        if !(0..NF as i64).contains(&h) || self.files[h as usize].ino == NO_INO {
            return Err(E_BADF);
        }
        let h = h as usize;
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
    fn enter(&mut self, op: i64) -> Result<()> {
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
        match self.cwd.get(self.whose as usize) {
            Some(&d) if d != NO_INO => d,
            _ => ROOT_INO,
        }
    }

    /// The caller's process's umask.
    fn mask(&self) -> i64 {
        match self.umask.get(self.whose as usize) {
            Some(&m) => m,
            None => UMASK_DEFAULT,
        }
    }

    /// The mode a new file or directory gets: what the caller asked for
    /// less the umask. Checked only where a name is about to be made, so
    /// that an old caller's junk register, or the argument of an open of
    /// a file already there, never fails a call. The mask holds only the
    /// 0o777 bits, so a special bit asked for survives it. `i32`, as the
    /// other mode arithmetic here: `i64` bit operations are helper calls.
    fn new_mode(&self, asked: i64) -> Result<i64> {
        if !(0..=MODE_MAX).contains(&asked) {
            return Err(E_INVAL);
        }
        Ok((asked as i32 & !(self.mask() as i32)) as i64)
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
    fn make(&mut self, dir: &Inode, name: &[Tryte], typ: Word, asked: i64) -> Result<Inode> {
        let mut mode = self.new_mode(asked)?;
        let inherit = dir.mode.to_i64() & MODE_SETGID != 0;
        // The caller's group is fs.owner's, which whom() set.
        let gid = if inherit { dir.gid } else { self.fs.owner.1 };
        if typ == T_DIR && inherit {
            mode |= MODE_SETGID;
        }
        if mode & MODE_SETGID != 0 && !self.who.keeps_setgid(gid.to_i64(), typ == T_DIR) {
            mode &= !MODE_SETGID;
        }
        let owner = self.fs.owner;
        self.fs.owner.1 = gid;
        let made = self.fs.create(dir.ino, name, typ, Word::new(mode));
        self.fs.owner = owner;
        made
    }

    /// Copy the path at `at` in the caller's memory: E_FAULT if it is not
    /// all there, E_NAMETOOLONG if it has no 0 within PATH_MAX + 1 trytes.
    fn path_in(&mut self, at: i64, out: &mut Path) -> Result<()> {
        let buf = sys::pathbuf();
        let mut n = PATH;
        if sys::call(SYS_COPYIN, self.caller, at, sys::addr(buf), PATH as i64, 0) != 0 {
            // It may end near the end of the caller's memory: a tryte at
            // a time, up to its 0.
            n = 0;
            loop {
                let r = sys::call(SYS_COPYIN, self.caller, at + n as i64, sys::addr(buf) + n as i64, 1, 0);
                if r != 0 {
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
        self.path_in(self.a[k], path)?;
        let (cwd, who) = (self.cwd(), self.who);
        let last = self.fs.walk_path_with(cwd, path.cps(), |d| who.may(d, MAY_EXEC))?;
        if last.start == last.end {
            return Ok(last.dir); // the root, or a path of slashes
        }
        let dir = self.fs.iget(last.dir)?;
        self.fs.lookup(&dir, &path.c[last.start..last.end])?.ok_or(E_NOENT)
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
        if dir.mode.to_i64() & MODE_STICKY == 0 || self.who.owns(dir) {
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
        if self.files.iter().any(|f| f.ino == ino) || self.cwd.contains(&ino) {
            return Err(E_BUSY);
        }
        Ok(())
    }

    /// Copy `n` trytes from `from` here to `to` in the caller's memory:
    /// E_FAULT if they do not all fit there.
    fn copy_out(&self, from: i64, to: i64, n: i64) -> Result<()> {
        if sys::call(SYS_COPYOUT, self.caller, from, to, n, 0) != 0 {
            return Err(E_FAULT);
        }
        Ok(())
    }

    /// E_FAULT unless `at` is a word's address.
    fn aligned(at: i64) -> Result<()> {
        if at < 0 || (at as u32) % 3 != 0 {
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
    fn open(&mut self) -> Result<i64> {
        let h = self.files.iter().position(|f| f.ino == NO_INO).ok_or(E_MFILE)?;
        if !(0..81).contains(&self.a[1]) {
            return Err(E_INVAL);
        }
        let flags = self.a[1] as i32; // i32, whose division is the machine's
        if (flags / 3) % 3 > 1 || (flags / 9) % 3 > 1 {
            return Err(E_INVAL);
        }
        // The caller's descriptor, kept for it before anything changes, so
        // that no free one is E_MFILE with nothing done. Any error from here
        // on is answered, and the answer frees it.
        let fd = sys::call(SYS_RESERVE, self.caller, 0, 0, 0, 0);
        if fd < 0 {
            return Err(tryfs::Error::from_i64(fd).unwrap_or(E_IO));
        }
        let access = flags % 3;
        let creat = (flags / O_CREAT as i32) % 3 == 1;
        let trunc = (flags / O_TRUNC as i32) % 3 == 1;
        let mut path = Path::new();
        let path = &mut path;
        let mut made = false;
        let ino = if creat {
            let last = self.last(0, path)?;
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
            self.resolve(0)?
        };
        let node = self.fs.iget(ino)?;
        if node.is_dir() && access != O_RDONLY as i32 {
            return Err(E_ISDIR);
        }
        if !made {
            // One the call made is the caller's to read and write, as on
            // Unix, whatever the mode.
            let want = match access {
                0 => MAY_READ, // O_RDONLY
                1 => MAY_WRITE, // O_WRONLY
                _ => MAY_READ | MAY_WRITE,
            };
            self.who.check(&node, want)?;
        }
        if !node.is_dir() && access != O_RDONLY as i32 && trunc && !made && node.size > Word::ZERO {
            self.fs.truncate(ino)?;
            if !self.who.root() && node.mode.to_i64() & (MODE_SETUID | MODE_SETGID) != 0 {
                // The same rule as write: emptying a file is changing it.
                let mut emptied = self.fs.iget(ino)?;
                emptied.mode = without(emptied.mode, MODE_SETUID | MODE_SETGID);
                self.fs.iput(&emptied)?;
            }
        }
        // On the disk before the caller has a descriptor for it.
        self.fs.commit()?;
        // Last: nothing after the fill can fail before the reply (serve's
        // commit finds nothing to write), so a caller holding the
        // descriptor has the whole open. E_NOPROC if the caller's process
        // ended meanwhile: the open is on the disk, and nobody holds it.
        let filled = sys::call(SYS_FILL, self.caller, fd, h as i64, 0, 0);
        if filled < 0 {
            return Err(tryfs::Error::from_i64(filled).unwrap_or(E_IO));
        }
        self.files[h] = File { ino, pos: 0, flags, cursor: Cursor::Dot, after: Key::empty() };
        Ok(fd)
    }

    /// stat(path, buffer): what path names, as the ST_ words at the buffer.
    #[inline(never)]
    fn stat(&mut self) -> Result<i64> {
        let to = self.a[1];
        Self::aligned(to)?;
        let ino = self.resolve(0)?;
        let node = self.fs.iget(ino)?;
        let blocks = self.blocks_of(ino)?;
        let out = sys::words();
        for i in 0..(STAT / 3) as usize {
            sys::set_word(out, i, 0);
        }
        // u32 division: the machine's own, where an i64's is a long loop.
        let put = |at: i64, w: i64| sys::set_word(out, (at as u32 / 3) as usize, w);
        put(ST_INO, ino.to_i64());
        put(ST_TYPE, node.typ.to_i64());
        put(ST_LINKS, node.links.to_i64());
        put(ST_SIZE, node.size.to_i64());
        put(ST_MODE, node.mode.to_i64());
        put(ST_UID, node.uid.to_i64());
        put(ST_GID, node.gid.to_i64());
        for (at, t) in [(ST_ATIME, node.atime), (ST_MTIME, node.mtime), (ST_CTIME, node.ctime), (ST_BTIME, node.btime)] {
            put(at, t.secs.to_i64());
            put(at + 3, t.nanos.to_i64());
        }
        put(ST_BLOCKS, blocks);
        self.copy_out(sys::addr(out) + ST_INO - 1, to + ST_INO - 1, STAT)?;
        Ok(0)
    }

    /// The data blocks inode `ino` has.
    fn blocks_of(&mut self, ino: Word) -> Result<i64> {
        let mut it = Item::new();
        let mut n = 0;
        let mut k = Key::extent(ino, -Word::ONE);
        while self.fs.seek(&k, true, &mut it)? && it.key.ino() == ino && it.key.kind() == K_EXTENT {
            n += it.value[EX_LEN].to_i64();
            k = it.key;
        }
        Ok(n)
    }

    /// spawnf(path, args, n): spawn as the caller, the record its
    /// arguments with every id KEEP_ID.
    #[inline(never)]
    fn spawnf(&mut self) -> Result<i64> {
        let runas = sys::runas();
        sys::set_word(runas, (SA_ARGS / 3) as usize, self.a[1]);
        sys::set_word(runas, (SA_N / 3) as usize, self.a[2]);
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
    fn spawnfas(&mut self) -> Result<i64> {
        let at = self.a[1];
        Self::aligned(at)?;
        // Into the run-as buffer whole, so that its RA_ record is the one
        // the kernel reads, with no copying of fields.
        let buf = sys::runas();
        if sys::call(SYS_COPYIN, self.caller, at + SA_ARGS - 1, sys::addr(buf) - 1, SPAWNAS, 0) != 0 {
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
    fn spawn(&mut self) -> Result<i64> {
        let ino = self.resolve(0)?;
        let node = self.fs.iget(ino)?;
        if node.is_dir() {
            return Err(E_ACCES); // as Unix says for a directory
        }
        self.who.check(&node, MAY_EXEC)?;
        if node.size.to_i64() < EXEC_HEAD {
            return Err(E_NOEXEC);
        }
        // A setuid program runs as its owner and a setgid one in its
        // file's group, whatever user and group it was asked to run as,
        // as a Unix exec after setresuid would: the real ids are what was
        // asked (the caller's for spawnf), the supplementary groups the
        // caller's.
        let runas = sys::runas();
        let mode = node.mode.to_i64();
        if mode & MODE_SETUID != 0 {
            sys::set_word(runas, ((SA_RUNAS + RA_UID) / 3) as usize, node.uid.to_i64());
        }
        if mode & MODE_SETGID != 0 {
            sys::set_word(runas, ((SA_RUNAS + RA_GID) / 3) as usize, node.gid.to_i64());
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
            self.fs.store.read_into(first.to_i64(), 0)?;
            self.fs.check_data(0, first, sum)?;
        }
        let magic = self.fs.store.word(0, 0).to_i64();
        let size = self.fs.store.word(0, 1).to_i64(); // EXEC_SIZE
        if magic != EXEC_MAGIC || size < 0 || size + EXEC_HEAD > node.size.to_i64() {
            return Err(E_NOEXEC);
        }
        let end = size + EXEC_HEAD; // the file's trytes that matter
        // The access time goes first, committed or dropped: the windows
        // are about to hold the program, so none may be dirty.
        self.accessed(ino);
        let mut child = tryfs::layout::E_NOPROC;
        let mut fb = 0; // the next block to hand over
        loop {
            let n = ((end - fb * PAGE + PAGE - 1) / PAGE).min(NWIN);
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
                if child >= 0 {
                    sys::call(SYS_LOADW, child, LOADW_ABANDON, 0, 0, 0);
                }
                return Err(e);
            }
            let left = if fb == 0 {
                // spawnas reads the ids from memory, so they sit in a
                // buffer of their own: words() is the out-buffer of every
                // node sum and stat, and a read in between would have
                // overwritten them.
                child = sys::call(
                    SYS_SPAWNAS,
                    0,
                    self.caller,
                    sys::word(runas, (SA_ARGS / 3) as usize),
                    sys::word(runas, (SA_N / 3) as usize),
                    sys::addr(runas) + SA_RUNAS,
                );
                if child < 0 {
                    return Err(tryfs::Error::from_i64(child).unwrap_or(E_IO));
                }
                let here = self.cwd.get(self.whose as usize).copied().unwrap_or(NO_INO);
                if let Some(c) = self.cwd.get_mut(child as usize) {
                    *c = here;
                }
                let mask = self.mask();
                if let Some(m) = self.umask.get_mut(child as usize) {
                    *m = mask;
                }
                sys::more(0) // a1: the trytes of its image still to come
            } else {
                sys::call(SYS_LOADW, child, 0, 0, 0, 0)
            };
            if left <= 0 {
                // Started, or killed before it had all of it (its parent
                // hears how it ended, as of any child).
                return Ok(child);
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
    fn lot(&mut self, ino: Word, fb: i64, n: i64) -> Result<()> {
        let n = n as usize;
        let mut blocks = [NO_BLOCK; NWIN as usize];
        let mut sums = [Word::ZERO; NWIN as usize];
        self.fs.bmap_sums(ino, Word::new(fb), &mut blocks[..n], &mut sums[..n])?;
        if blocks[..n].contains(&NO_BLOCK) {
            return Err(E_NOEXEC); // a hole: not one the tools make
        }
        for k in 0..n {
            self.fs.store.read_into(blocks[k].to_i64(), k)?;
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
    fn unlink(&mut self) -> Result<i64> {
        let mut path = Path::new();
        let path = &mut path;
        let last = self.last(0, path)?;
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
        Ok(0)
    }

    /// mkdir(path, mode): a new, empty directory with `mode` less the umask.
    #[inline(never)]
    fn mkdir(&mut self) -> Result<i64> {
        let mut path = Path::new();
        let path = &mut path;
        let last = self.last(0, path)?;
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
        Ok(0)
    }

    /// rmdir(path): remove a directory holding nothing but . and .. . One
    /// a process has open, or as its current directory, is E_BUSY, as is
    /// the root.
    #[inline(never)]
    fn rmdir(&mut self) -> Result<i64> {
        let mut path = Path::new();
        let path = &mut path;
        let last = self.last(0, path)?;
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
        Ok(0)
    }

    /// chdir(path): make the directory path names the caller's current one.
    #[inline(never)]
    fn chdir(&mut self) -> Result<i64> {
        let ino = self.resolve(0)?;
        let node = self.fs.iget(ino)?;
        if !node.is_dir() {
            return Err(E_NOTDIR);
        }
        self.who.check(&node, MAY_EXEC)?;
        if let Some(c) = self.cwd.get_mut(self.whose as usize) {
            *c = ino;
        }
        Ok(0)
    }

    /// umask(mask): the caller's process's mask becomes `mask`, or stays
    /// when it is KEEP_ID; the previous one.
    #[inline(never)]
    fn umask(&mut self) -> Result<i64> {
        let mask = self.a[0];
        if mask != KEEP_ID && !(0..=UMASK_MAX).contains(&mask) {
            return Err(E_INVAL);
        }
        let old = self.mask();
        if mask != KEEP_ID {
            if let Some(m) = self.umask.get_mut(self.whose as usize) {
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
    fn getcwd(&mut self) -> Result<i64> {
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
        let len = (PATH - 1 - start) as i64;
        if len + 1 > self.a[1] {
            return Err(E_NOROOM);
        }
        path.c[PATH - 1] = Tryte::ZERO;
        let buf = self.out_trytes(&path.c[start..]);
        self.copy_out(buf, self.a[0], len + 1)?;
        Ok(len)
    }

    /// Lay code points out as trytes in the words buffer: its first tryte.
    fn out_trytes(&self, cps: &[Tryte]) -> i64 {
        let out = sys::words();
        let c = |i: usize| cps.get(i).map_or(0, |&t| Word::from(t).to_i64());
        for j in 0..cps.len().div_ceil(3) {
            let w = c(3 * j) + 19683 * (c(3 * j + 1) + 19683 * c(3 * j + 2));
            sys::set_word(out, j, w);
        }
        sys::addr(out) - 1
    }

    /// statfs(buffer): how full the disk is, as the SF_ words at the
    /// buffer.
    #[inline(never)]
    fn statfs(&mut self) -> Result<i64> {
        let to = self.a[0];
        Self::aligned(to)?;
        let out = sys::words();
        // What an ordinary call can use, as Unix's f_bavail: the reserve
        // is for the calls that free space (unlink, truncate, rename),
        // so a program that reads "free" to decide whether to write
        // stops about where the server would refuse it: a write also
        // copies its path.
        let free = (self.fs.free_blocks() - self.fs.reserve()).max(Word::ZERO).to_i64();
        let ifree = free * INODES_PER_BLOCK;
        // u32 division: the machine's own, where an i64's is a long loop.
        let put = |at: i64, w: i64| sys::set_word(out, (at as u32 / 3) as usize, w);
        put(SF_BLOCKS, self.fs.blocks.to_i64());
        put(SF_BFREE, free);
        put(SF_INODES, self.fs.inodes.to_i64() + ifree);
        put(SF_IFREE, ifree);
        self.copy_out(sys::addr(out) + SF_BLOCKS - 1, to + SF_BLOCKS - 1, STATFS)?;
        Ok(0)
    }

    /// rename(from, to): give what from names the name to, replacing a
    /// file of that name unless a process has it open (E_BUSY). The root
    /// can neither move (E_BUSY) nor be replaced (E_EXIST).
    #[inline(never)]
    fn rename(&mut self) -> Result<i64> {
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
        let (fname, tname) = (&from.c[a.start..a.end], &to.c[b.start..b.end]);
        let sdir = self.writable(a.dir)?;
        let tdir = self.writable(b.dir)?;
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
        Ok(0)
    }

    /// utimes(path, times): its access and modification times.
    #[inline(never)]
    fn utimes(&mut self) -> Result<i64> {
        let at = self.a[1];
        Self::aligned(at)?;
        let ino = self.resolve(0)?;
        let buf = sys::words();
        if sys::call(SYS_COPYIN, self.caller, at - 1, sys::addr(buf) - 1, 12, 0) != 0 {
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
            match nanos {
                UTIME_OMIT => {}
                UTIME_NOW => *t = now,
                0..=999_999_999 => *t = Time { secs: Word::new(secs), nanos: Word::new(nanos) },
                _ => return Err(E_INVAL),
            }
            Ok(())
        };
        set(&mut node.atime, 0)?;
        set(&mut node.mtime, 2)?;
        node.ctime = now;
        self.fs.iput(&node)?;
        Ok(0)
    }

    /// chmod(path, mode): its permissions.
    #[inline(never)]
    fn chmod(&mut self) -> Result<i64> {
        let mode = self.a[1];
        if !(0..=MODE_MAX).contains(&mode) {
            return Err(E_INVAL);
        }
        let who = self.who;
        self.change(|node| {
            if !who.owns(node) {
                return Err(E_PERM);
            }
            node.mode = Word::new(mode);
            // As Linux does, an owner outside the file's group cannot set
            // its setgid bit: it would run the file with a group it is not
            // in. The same predicate as creation (Who::keeps_setgid).
            if !who.keeps_setgid(node.gid.to_i64(), node.is_dir()) {
                node.mode = without(node.mode, MODE_SETGID);
            }
            Ok(())
        })
    }

    /// chown(path, uid, gid): its owner and group.
    #[inline(never)]
    fn chown(&mut self) -> Result<i64> {
        let (uid, gid) = (self.a[1], self.a[2]);
        if (uid < 0 && uid != KEEP_ID) || (gid < 0 && gid != KEEP_ID) {
            return Err(E_INVAL);
        }
        let who = self.who;
        self.change(|node| {
            if !who.root() {
                // Its owner may give it one of its own groups, and that
                // is all: no one but root gives a file away.
                let to_self = uid == KEEP_ID || uid == node.uid.to_i64();
                if node.uid.to_i64() != who.uid || !to_self || (gid != KEEP_ID && !who.in_group(gid)) {
                    return Err(E_PERM);
                }
                // As Unix does, a file that changes hands is no longer setuid.
                node.mode = without(node.mode, MODE_SETUID | MODE_SETGID);
            }
            if uid != KEEP_ID {
                node.uid = Word::new(uid);
            }
            if gid != KEEP_ID {
                node.gid = Word::new(gid);
            }
            Ok(())
        })
    }

    /// Change what the path names, which changes its change time.
    fn change(&mut self, f: impl FnOnce(&mut Inode) -> Result<()>) -> Result<i64> {
        let ino = self.resolve(0)?;
        let mut node = self.fs.iget(ino)?;
        f(&mut node)?;
        node.ctime = self.fs.now;
        self.fs.iput(&node)?;
        Ok(0)
    }

    // --- the descriptor calls -------------------------------------------------

    /// read(handle, buffer, n): copy up to n trytes from the position,
    /// no further than its block's end: how many, 0 at the end.
    #[inline(never)]
    fn read(&mut self, h: usize) -> Result<i64> {
        let f = self.basics(h);
        if f.flags % 3 == O_WRONLY as i32 {
            return Err(E_BADF);
        }
        let n = self.a[2];
        if n < 0 {
            return Err(E_INVAL);
        }
        // Lent, not copied: a read wants the type and the size, and this is
        // the call a cached file is read by, over and over.
        let (dir, size) = self.fs.with_inode(f.ino, |node| (node.is_dir(), node.size.to_i64()))?;
        if dir {
            return Err(E_ISDIR);
        }
        let (_, off) = in_block(f.pos);
        let count = n.min(size - f.pos).min(PAGE - off);
        if count <= 0 {
            return Ok(0);
        }
        // Through read_at, inline or in a block: E_IO for trytes that are
        // not the ones written (the leaf's sum or the block's), checked
        // once a load, not once a read.
        match self.fs.read_at(f.ino, Word::new(f.pos))? {
            Span::Zeros => self.zeros_out(self.a[1], count)?,
            Span::At(s, t) => self.copy_out(win::first_tryte(s) + t as i64, self.a[1], count)?,
        }
        self.accessed(f.ino);
        self.taken = Some((h, f.pos + count, None));
        Ok(count)
    }

    /// Copy `n` zeros to `to` in the caller's memory: a hole.
    fn zeros_out(&self, to: i64, n: i64) -> Result<()> {
        static ZEROS: [u8; 729] = [0; 729];
        let mut done = 0;
        while done < n {
            let k = (n - done).min(ZEROS.len() as i64);
            self.copy_out(sys::addr(ZEROS.as_ptr()), to + done, k)?;
            done += k;
        }
        Ok(())
    }

    /// write(handle, buffer, n): copy up to n trytes from the buffer to
    /// the file at the position (its end, with O_APPEND), no further than
    /// the end of the block the position is in: how many.
    #[inline(never)]
    fn write(&mut self, h: usize) -> Result<i64> {
        let f = self.basics(h);
        if f.flags % 3 == O_RDONLY as i32 {
            return Err(E_BADF);
        }
        let n = self.a[2];
        if n < 0 {
            return Err(E_INVAL);
        }
        if n == 0 {
            return Ok(0);
        }
        // Only the size is wanted here: the inode that is changed is the
        // one read again after the data is in, as write_at may have moved
        // it.
        let size = self.fs.with_inode(f.ino, |node| node.size.to_i64())?;
        let pos = if (f.flags / O_APPEND as i32) % 3 == 1 { size } else { f.pos };
        let (_, off) = in_block(pos);
        let count = n.min(PAGE - off);
        // A buffer that is not all the caller's fails the call, which is
        // then aborted, so nothing of it stays. Through write_at, which
        // keeps a small file inline and moves one that outgrows that.
        let (caller, from) = (self.caller, self.a[1]);
        let (at, n) = (Word::new(pos), Word::new(count));
        self.fs.write_at(f.ino, at, n, |st, s, t| {
            if sys::call(SYS_COPYIN, caller, from, win::first_tryte(s) + t as i64, count, 0) != 0 {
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
            node.mode = without(node.mode, MODE_SETUID | MODE_SETGID);
        }
        self.fs.iput(&node)?;
        self.moved = Some((h, pos + count));
        Ok(count)
    }

    /// lseek(handle, offset, whence): the position, set from the start,
    /// where it is or the end. It may pass the end of a file, but not its
    /// start; a directory may only go back to its start.
    #[inline(never)]
    fn lseek(&mut self, h: usize) -> Result<i64> {
        let f = self.basics(h);
        let from = match self.a[2] {
            SEEK_SET => 0,
            SEEK_CUR => f.pos,
            SEEK_END => {
                self.enter(IO_LSEEK)?;
                self.fs.with_inode(f.ino, |node| node.size.to_i64())?
            }
            _ => return Err(E_INVAL),
        };
        // A position is a word, which the answer carries whole and tryfs
        // takes; past one, two words' sum is not.
        let pos = from + self.a[1];
        if pos < 0 || pos > Word::MAX.to_i64() {
            return Err(E_INVAL);
        }
        // Back at the start, a listing starts again.
        self.taken = Some((h, pos, if pos == 0 { Some(Cursor::Dot) } else { None }));
        Ok(pos)
    }

    /// readdir(handle, buffer): the next entry of a directory, `.` and
    /// `..` first: its name to the buffer, NAME_MAX + 1 trytes, and its
    /// inode as the result; 0 at the end.
    #[inline(never)]
    fn readdir(&mut self, h: usize) -> Result<i64> {
        let f = self.files[h];
        let dir = self.fs.iget(f.ino)?;
        if !dir.is_dir() {
            return Err(E_NOTDIR);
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
                    return Ok(0);
                }
                let mut cps = [Tryte::ZERO; NAME_LEN];
                let n = it.key.name_with(&mut cps, |w| sys::trytes(w.to_i64()));
                name[..n].copy_from_slice(&cps[..n]);
                (it.value[DE_INO], n, Cursor::After)
            }
        };
        name[n] = Tryte::ZERO;
        let buf = self.out_trytes(&name);
        // The cursor moves only once the name is out and answered: a
        // listing that reports E_FAULT, or whose caller has gone, gives
        // the same entry again.
        self.copy_out(buf, self.a[1], NAME_MAX + 1)?;
        if next == Cursor::After {
            self.listed = it.key;
        }
        self.taken = Some((h, f.pos + 1, Some(next)));
        Ok(ino.to_i64())
    }
}
