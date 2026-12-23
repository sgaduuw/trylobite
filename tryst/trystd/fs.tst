// Files, through the file server. A path is text; the server takes a
// string ended by a 0, which `Path` makes of it.

use layout::E_INVAL;
use layout::E_NAMETOOLONG;
use layout::FS_CHMOD;
use layout::FS_OPEN;
use layout::FS_STAT;
use layout::FS_UTIMES;
use layout::IO_READDIR;
use layout::MODE_OPEN;
use layout::NAME_MAX;
use layout::O_CREAT;
use layout::O_RDONLY;
use layout::O_TRUNC;
use layout::O_WRONLY;
use layout::PATH_MAX;
use layout::STAT;
use layout::ST_GID;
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
use layout::UTIME_NOW;
use sys::tst_sys;

// lib/fs.s: the file server's process number, or an error, which
// SYS_CALL then refuses.
extern fn fs_server() -> Word;

// An open file, or a directory, closed when it goes out of scope.
pub struct File { fd: Word }

impl File {
    // Its descriptor, for io's calls while the file is there.
    pub fn fd(self) -> Word { self.fd }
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
    file(path, O_RDONLY)
}

// Open the file at `path` for writing, made if it is not there, emptied
// if it is.
pub fn create(path: [Tryte]) -> Result[File, Word] {
    file(path, O_WRONLY + O_CREAT + O_TRUNC)
}

// Make the file at `path`, empty, if it is not there.
pub fn make(path: [Tryte]) -> Result[(), Word] {
    file(path, O_RDONLY + O_CREAT)?;
    Ok(())
}

fn file(path: [Tryte], flags: Word) -> Result[File, Word] {
    Ok(File { fd: call(FS_OPEN, path, flags, MODE_OPEN)? })
}

// Set the access and modification times of the file at `path` to now.
pub fn touch_now(path: [Tryte]) -> Result[(), Word] {
    // Seconds and nanoseconds of each time; UTIME_NOW in the second says
    // now, whatever the first.
    let times: [Word; 4] = [0, UTIME_NOW, 0, UTIME_NOW];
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

// What the file server says of a file: `kind` is a T_ number, `mode` its
// permission bits, `mtime` when it was last written, in seconds.
#[derive(Copy, Clone)]
pub struct Stat {
    pub kind: Word,
    pub links: Word,
    pub size: Word,
    pub mode: Word,
    pub uid: Word,
    pub gid: Word,
    pub mtime: Word,
}

impl Stat {
    pub fn is_dir(self) -> bool { self.kind == T_DIR }
    pub fn is_device(self) -> bool { self.kind == T_DEV }
}

pub fn stat(path: [Tryte]) -> Result[Stat, Word] {
    let mut w: [Word; STAT / 3] = [0; STAT / 3];
    // SAFETY: the server writes STAT trytes from the first of the word at
    // this address during the call: all of w, which is this call's alone.
    let at = unsafe { builtin::addr_mut(w[0]) as Word };
    call(FS_STAT, path, at, 0)?;
    Ok(Stat {
        kind: w[ST_TYPE / 3],
        links: w[ST_LINKS / 3],
        size: w[ST_SIZE / 3],
        mode: w[ST_MODE / 3],
        uid: w[ST_UID / 3],
        gid: w[ST_GID / 3],
        mtime: w[ST_MTIME / 3],
    })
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

// The file server's call `op` on `path`. A path longer than one may be is
// refused here, as the string made of it has no room for more, and so is
// one with a 0 in it, which would name another file.
fn call(op: Word, path: [Tryte], a: Word, b: Word) -> Result[Word, Word] {
    if path.len() > PATH_MAX {
        return Err(E_NAMETOOLONG);
    }
    let mut s: [Tryte; PATH_MAX + 1] = [0; PATH_MAX + 1];
    for i in 0..path.len() {
        let t = path[i];
        if t as Word == 0 {
            return Err(E_INVAL);
        }
        s[i] = t;
    }
    // SAFETY: s is a string ended by a 0, alive for the call, and a and b
    // are numbers or an address the caller keeps alive for it.
    let got = unsafe { tst_sys(SYS_CALL, fs_server(), op, builtin::addr(s[0]) as Word, a, b) };
    if got < 0 { Err(got) } else { Ok(got) }
}
