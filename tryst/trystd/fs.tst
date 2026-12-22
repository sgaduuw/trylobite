// Files, through the file server. A path is an argument's address
// (env::args): a string ended by a 0, as the server takes it.

use layout::FS_CHMOD;
use layout::FS_OPEN;
use layout::FS_UTIMES;
use layout::MODE_OPEN;
use layout::O_CREAT;
use layout::O_RDONLY;
use layout::SYS_CALL;
use layout::SYS_CLOSE;
use layout::UTIME_NOW;
use sys::tst_sys;

// lib/fs.s: the file server's process number, or an error, which
// SYS_CALL then refuses.
extern fn fs_server() -> Word;

// Open the file at `path` for reading: its descriptor.
pub fn open(path: Word) -> Result[Word, Word] {
    call(FS_OPEN, path, O_RDONLY, 0)
}

// Open it for reading, making it, empty, if it is not there.
pub fn create(path: Word) -> Result[Word, Word] {
    call(FS_OPEN, path, O_RDONLY + O_CREAT, MODE_OPEN)
}

pub fn close(fd: Word) {
    // SAFETY: no argument is an address. A descriptor that is not open is
    // refused, which changes nothing.
    unsafe { tst_sys(SYS_CLOSE, fd, 0, 0, 0, 0) };
}

// Set the access and modification times of the file at `path` to now.
pub fn touch_now(path: Word) -> Result[Word, Word] {
    // Seconds and nanoseconds of each time; UTIME_NOW in the second says
    // now, whatever the first.
    let times: [Word; 4] = [0, UTIME_NOW, 0, UTIME_NOW];
    // SAFETY: only the address is taken; the server reads the four words
    // during the call, while times is alive.
    let at = unsafe { builtin::addr(times[0]) as Word };
    call(FS_UTIMES, path, at, 0)
}

// Give the file at `path` the permission bits `mode`.
pub fn chmod(path: Word, mode: Word) -> Result[Word, Word] {
    call(FS_CHMOD, path, mode, 0)
}

// The file server's call `op` on `path`. The server refuses a path past
// PATH_MAX (E_NAMETOOLONG), so nothing here measures it.
fn call(op: Word, path: Word, a: Word, b: Word) -> Result[Word, Word] {
    // SAFETY: path is a string ended by a 0, and a and b are numbers or
    // an address the caller keeps alive for the call.
    let got = unsafe { tst_sys(SYS_CALL, fs_server(), op, path, a, b) };
    if got < 0 { Err(got) } else { Ok(got) }
}
