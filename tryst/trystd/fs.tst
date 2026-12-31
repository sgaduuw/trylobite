// Files, through the file server. A path is text; the server takes a
// string ended by a 0, which `Path` makes of it.

use io;
use layout::E_INVAL;
use layout::E_NAMETOOLONG;
use layout::FS_CHDIR;
use layout::FS_CHMOD;
use layout::FS_CHOWN;
use layout::FS_GETCWD;
use layout::FS_MKDIR;
use layout::FS_OPEN;
use layout::FS_RENAME;
use layout::FS_RMDIR;
use layout::FS_SPAWN;
use layout::FS_SPAWNAS;
use layout::FS_STAT;
use layout::FS_STATFS;
use layout::FS_UMASK;
use layout::FS_UNLINK;
use layout::FS_UTIMES;
use layout::IO_READDIR;
use layout::MODE_MKDIR;
use layout::MODE_OPEN;
use layout::NAME_MAX;
use layout::O_APPEND;
use layout::O_CREAT;
use layout::O_RDONLY;
use layout::O_TRUNC;
use layout::O_WRONLY;
use layout::PATH_MAX;
use layout::SA_RUNAS;
use layout::SPAWNAS;
use layout::SF_BFREE;
use layout::SF_BLOCKS;
use layout::SF_IFREE;
use layout::SF_INODES;
use layout::STAT;
use layout::STATFS;
use layout::ST_ATIME;
use layout::ST_BLOCKS;
use layout::ST_BTIME;
use layout::ST_CTIME;
use layout::ST_GID;
use layout::ST_INO;
use layout::ST_LINKS;
use layout::ST_MODE;
use layout::ST_MTIME;
use layout::ST_SIZE;
use layout::ST_TYPE;
use layout::ST_UID;
use layout::SYS_CALL;
use layout::SYS_CLOSE;
use layout::SYS_IOCALL;
use layout::T_DEV;
use layout::T_DIR;
use layout::T_FILE;
use layout::UTIME_NOW;
use layout::UTIME_OMIT;
use sys::tst_sys;

// lib/fs.s: the file server's process number, or an error, which
// SYS_CALL then refuses.
pub extern fn fs_server() -> Word;

// An open file, or a directory, closed when it goes out of scope.
pub struct File { fd: Word }

impl File {
    // Its descriptor, for io's calls while the file is there.
    pub fn fd(self) -> Word { self.fd }

    // Its descriptor, open from now on until something closes it by number.
    pub fn into_fd(sink mut self) -> Word {
        let fd = self.fd;
        self.fd = -1; // no descriptor: closing it does nothing
        fd
    }
}

impl Drop for File {
    fn drop(inout self) {
        // SAFETY: no argument is an address. The descriptor is this File's
        // alone, and closing it cannot fail.
        unsafe { tst_sys(SYS_CLOSE, self.fd, 0, 0, 0, 0) };
    }
}

// Open the file or directory at `path` for reading.
pub fn open(path: [Tryte]) -> Result[File, Word] {
    file(path, O_RDONLY, MODE_OPEN)
}

// All that the file at `path` holds.
pub fn read(path: [Tryte]) -> Result[Vec[Tryte], Word] {
    let file = open(path)?;
    let mut text: Vec[Tryte] = Vec::new();
    io::read_to_end(file.fd(), inout text)?;
    Ok(text)
}

// Open the file at `path` for writing, made if it is not there, emptied
// if it is.
pub fn create(path: [Tryte]) -> Result[File, Word] {
    create_as(path, MODE_OPEN)
}

// The same, a file it makes with the permission bits `mode`, less the
// umask's.
pub fn create_as(path: [Tryte], mode: Word) -> Result[File, Word] {
    file(path, O_WRONLY + O_CREAT + O_TRUNC, mode)
}

// Open the file at `path` for writing from its start, as it is.
pub fn open_to_write(path: [Tryte]) -> Result[File, Word] {
    file(path, O_WRONLY, MODE_OPEN)
}

// Open the file at `path` for writing at its end, made if it is not there.
pub fn append(path: [Tryte]) -> Result[File, Word] {
    append_as(path, MODE_OPEN)
}

// The same, a file it makes with the permission bits `mode`, less the
// umask's.
pub fn append_as(path: [Tryte], mode: Word) -> Result[File, Word] {
    file(path, O_WRONLY + O_CREAT + O_APPEND, mode)
}

// Make the file at `path`, empty, if it is not there.
pub fn make(path: [Tryte]) -> Result[(), Word] {
    file(path, O_RDONLY + O_CREAT, MODE_OPEN)?;
    Ok(())
}

fn file(path: [Tryte], flags: Word, mode: Word) -> Result[File, Word] {
    Ok(File { fd: call(FS_OPEN, path, flags, mode)? })
}

// Set the access and modification times of the file at `path` to now.
pub fn touch_now(path: [Tryte]) -> Result[(), Word] {
    // UTIME_NOW for the nanoseconds says now, whatever the seconds.
    set_times(path, [0, UTIME_NOW, 0, UTIME_NOW])
}

// Set the modification time of the file at `path` to `secs`, in seconds
// since 1970 began, and leave the access time.
pub fn set_modified(path: [Tryte], secs: Word) -> Result[(), Word] {
    set_times(path, [0, UTIME_OMIT, secs, 0])
}

// Seconds and nanoseconds of the access and the modification time.
fn set_times(path: [Tryte], times: [Word; 4]) -> Result[(), Word] {
    // SAFETY: only the address is taken; the server reads the four words
    // during the call, while times is alive.
    let at = unsafe { builtin::addr(times[0]) as Word };
    call(FS_UTIMES, path, at, 0)?;
    Ok(())
}

// Give the file at `path` the permission bits `mode`.
pub fn chmod(path: [Tryte], mode: Word) -> Result[(), Word] {
    call(FS_CHMOD, path, mode, 0)?;
    Ok(())
}

// Give the file at `path` the owner `uid` and the group `gid`, KEEP_ID to
// leave one.
pub fn chown(path: [Tryte], uid: Word, gid: Word) -> Result[(), Word] {
    call(FS_CHOWN, path, uid, gid)?;
    Ok(())
}

// Give what `old` names the name `new`, replacing a file there.
pub fn rename(old: [Tryte], new: [Tryte]) -> Result[(), Word] {
    let mut s: [Tryte; PATH_MAX + 1] = [0; PATH_MAX + 1];
    c_path(inout s[..], new)?;
    // SAFETY: only the address is taken; the server reads the string during
    // the call, while s is alive.
    let at = unsafe { builtin::addr(s[0]) as Word };
    call(FS_RENAME, old, at, 0)?;
    Ok(())
}

// Remove the file at `path`.
pub fn remove(path: [Tryte]) -> Result[(), Word] {
    call(FS_UNLINK, path, 0, 0)?;
    Ok(())
}

// Make a directory at `path`.
pub fn make_dir(path: [Tryte]) -> Result[(), Word] {
    make_dir_as(path, MODE_MKDIR)
}

// The same with the permission bits `mode`, less the umask's.
pub fn make_dir_as(path: [Tryte], mode: Word) -> Result[(), Word] {
    call(FS_MKDIR, path, mode, 0)?;
    Ok(())
}

// Remove the directory at `path`, which is to be empty.
pub fn remove_dir(path: [Tryte]) -> Result[(), Word] {
    call(FS_RMDIR, path, 0, 0)?;
    Ok(())
}

// Make `path` the current directory, for this program and the children it
// starts from now on.
pub fn change_dir(path: [Tryte]) -> Result[(), Word] {
    call(FS_CHDIR, path, 0, 0)?;
    Ok(())
}

// Put the current directory's path, from the root, in `buf`, which has
// PATH_MAX + 1 trytes or more to have room for any: its length.
pub fn current_dir(inout buf: [Tryte]) -> Result[Word, Word] {
    let most = buf.len();
    // SAFETY: the server writes at most that many trytes from buf's first
    // during the call, and buf is this call's alone.
    let got = unsafe {
        tst_sys(SYS_CALL, fs_server(), FS_GETCWD, builtin::addr_mut(buf[0]) as Word, most, 0)
    };
    if got < 0 { Err(got) } else { Ok(got) }
}

// Make `mask` the permission bits that no file or directory this program
// or its children make gets, or with KEEP_ID leave them: what they were.
pub fn umask(mask: Word) -> Result[Word, Word] {
    // SAFETY: the call names no memory.
    let got = unsafe { tst_sys(SYS_CALL, fs_server(), FS_UMASK, mask, 0, 0) };
    if got < 0 { Err(got) } else { Ok(got) }
}

// Start the program file at `path` as a child, with the arguments `args`,
// each ended by a 0: its process number.
pub fn spawn(path: [Tryte], args: [Tryte]) -> Result[Word, Word] {
    // SAFETY: only the address is taken; the server reads that many trytes
    // from it during the call, while the borrow keeps them in place.
    let at = unsafe { builtin::addr(args[0]) as Word };
    call(FS_SPAWN, path, at, args.len())
}

// The same with the child running as user `uid` and group `gid`, its real ids
// too, which only root may ask for. The groups it is in besides are this
// program's (users::set_groups). A setuid file still runs as its owner.
pub fn spawn_as(path: [Tryte], args: [Tryte], uid: Word, gid: Word) -> Result[Word, Word] {
    // The arguments' address and length, SA_ARGS and SA_N, then RA_UID, RA_GID,
    // RA_RUID and RA_RGID.
    let mut how: [Word; SPAWNAS / 3] = [0; SPAWNAS / 3];
    how[1] = args.len();
    for i in 0..2 {
        how[SA_RUNAS / 3 + 2 * i] = uid;
        how[SA_RUNAS / 3 + 2 * i + 1] = gid;
    }
    // SAFETY: only the addresses are taken; the server reads that many trytes
    // of args and the words of how during the call, while both are alive.
    let at = unsafe {
        how[0] = builtin::addr(args[0]) as Word;
        builtin::addr(how[0]) as Word
    };
    call(FS_SPAWNAS, path, at, 0)
}

// `dir`/the last name of `path`, made in `buf`: its length, or None if
// `buf` has no room for it.
pub fn into(inout buf: [Tryte], dir: [Tryte], path: [Tryte]) -> Option[Word] {
    let mut end = path.len();
    while end > 0 && path[end - 1] == '/' {
        end -= 1;
    }
    let mut start = end;
    while start > 0 && path[start - 1] != '/' {
        start -= 1;
    }
    let slash = if dir.len() > 0 && dir[dir.len() - 1] == '/' { 0 } else { 1 };
    let n = dir.len() + slash + end - start;
    if n > buf.len() {
        return None;
    }
    if slash == 1 {
        buf[dir.len()] = '/';
    }
    for i in 0..dir.len() {
        buf[i] = dir[i];
    }
    for i in start..end {
        buf[dir.len() + slash + i - start] = path[i];
    }
    Some(n)
}

// How full the disk is: its blocks and inodes, and those of them free.
pub struct Space { pub blocks: Word, pub blocks_free: Word, pub inodes: Word, pub inodes_free: Word }

pub fn space() -> Result[Space, Word] {
    let mut w: [Word; STATFS / 3] = [0; STATFS / 3];
    // SAFETY: the server writes STATFS trytes from the first of the word at
    // this address during the call: all of w, which is this call's alone.
    let got = unsafe {
        tst_sys(SYS_CALL, fs_server(), FS_STATFS, builtin::addr_mut(w[0]) as Word, 0, 0)
    };
    if got < 0 {
        return Err(got);
    }
    Ok(Space {
        blocks: w[SF_BLOCKS / 3],
        blocks_free: w[SF_BFREE / 3],
        inodes: w[SF_INODES / 3],
        inodes_free: w[SF_IFREE / 3],
    })
}

// A moment, in seconds since 1970 began and nanoseconds past that second.
#[derive(Copy, Clone, Eq)]
pub struct Time { pub secs: Word, pub nanos: Word }

// What the file server says of a file: `kind` is a T_ number, `mode` its
// permission bits, `blocks` the disk blocks its data takes, and the times
// when it was last read, written, changed in any way, and made.
#[derive(Copy, Clone)]
pub struct Stat {
    pub ino: Word,
    pub kind: Word,
    pub links: Word,
    pub size: Word,
    pub mode: Word,
    pub uid: Word,
    pub gid: Word,
    pub atime: Time,
    pub mtime: Time,
    pub ctime: Time,
    pub btime: Time,
    pub blocks: Word,
}

impl Stat {
    pub fn is_dir(self) -> bool { self.kind == T_DIR }
    pub fn is_file(self) -> bool { self.kind == T_FILE }
    pub fn is_device(self) -> bool { self.kind == T_DEV }
}

pub fn stat(path: [Tryte]) -> Result[Stat, Word] {
    let mut w: [Word; STAT / 3] = [0; STAT / 3];
    // SAFETY: the server writes STAT trytes from the first of the word at
    // this address during the call: all of w, which is this call's alone.
    let at = unsafe { builtin::addr_mut(w[0]) as Word };
    call(FS_STAT, path, at, 0)?;
    Ok(Stat {
        ino: w[ST_INO / 3],
        kind: w[ST_TYPE / 3],
        links: w[ST_LINKS / 3],
        size: w[ST_SIZE / 3],
        mode: w[ST_MODE / 3],
        uid: w[ST_UID / 3],
        gid: w[ST_GID / 3],
        atime: time(w, ST_ATIME),
        mtime: time(w, ST_MTIME),
        ctime: time(w, ST_CTIME),
        btime: time(w, ST_BTIME),
        blocks: w[ST_BLOCKS / 3],
    })
}

fn time(w: [Word; STAT / 3], at: Word) -> Time {
    Time { secs: w[at / 3], nanos: w[at / 3 + 1] }
}

// Whether there is a directory at `path`.
pub fn is_dir(path: [Tryte]) -> bool {
    match stat(path) {
        Ok(s) => s.is_dir(),
        Err(_) => false,
    }
}

// A directory's names, in the file server's order.
pub struct Dir { file: File }

impl Dir {
    pub fn open(path: [Tryte]) -> Result[Dir, Word] {
        Ok(Dir { file: open(path)? })
    }

    // Make `name` the next entry's, passing over . and .. as Rust's
    // read_dir does: false, with `name` as it was, after the last.
    pub fn next(inout self, inout name: String) -> Result[bool, Word] {
        loop {
            let mut buf: [Tryte; NAME_MAX + 1] = [0; NAME_MAX + 1];
            // SAFETY: the server writes at most NAME_MAX trytes and a 0 from
            // buf's first during the call, and buf is this call's alone.
            let got = unsafe {
                tst_sys(SYS_IOCALL, self.file.fd, IO_READDIR, builtin::addr_mut(buf[0]) as Word, 0, 0)
            };
            if got < 0 {
                return Err(got);
            }
            if got == 0 {
                return Ok(false);
            }
            let found = buf[..buf[..].position(fn(t) t as Word == 0).unwrap_or(NAME_MAX)];
            if !found.same(".") && !found.same("..") {
                name.clear();
                name.append(found);
                return Ok(true);
            }
        }
    }
}

// `path` as the string the server takes, in `s`, which is all 0 and one
// longer than a path may be. One longer than a path may be is
// refused here, as there is no room for more, and so is one with a 0 in
// it, which would name another file.
fn c_path(inout s: [Tryte], path: [Tryte]) -> Result[(), Word] {
    if path.len() >= s.len() {
        return Err(E_NAMETOOLONG);
    }
    for i in 0..path.len() {
        let t = path[i];
        if t as Word == 0 {
            return Err(E_INVAL);
        }
        s[i] = t;
    }
    Ok(())
}

// The file server's call `op` on `path`.
fn call(op: Word, path: [Tryte], a: Word, b: Word) -> Result[Word, Word] {
    let mut s: [Tryte; PATH_MAX + 1] = [0; PATH_MAX + 1];
    c_path(inout s[..], path)?;
    // SAFETY: s is a string ended by a 0, alive for the call, and a and b
    // are numbers or an address the caller keeps alive for it.
    let got = unsafe { tst_sys(SYS_CALL, fs_server(), op, builtin::addr(s[0]) as Word, a, b) };
    if got < 0 { Err(got) } else { Ok(got) }
}
