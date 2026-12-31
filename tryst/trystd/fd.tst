// Descriptors by number, for a program that moves its own about before it
// starts others, as a shell does. fs::File is for one that a program only
// reads or writes.

use io::STDERR;
use layout::E_MFILE;
use layout::FD_NOINHERIT;
use layout::NDESC;
use layout::PIPE_PROTOCOL;
use layout::PP_PIPE;
use layout::SYS_CALL;
use layout::SYS_CLOSE;
use layout::SYS_DUP2;
use layout::SYS_FDFLAGS;
use sys::server;
use sys::tst_sys;
use sys::tst_sys2;

// Make descriptor `to` a copy of `fd`, closing what it held.
pub fn copy(fd: Word, to: Word) -> Result[(), Word] {
    call(SYS_DUP2, fd, to)
}

// Close descriptor `fd`; one that is not open is let be.
pub fn close(fd: Word) {
    let _ = call(SYS_CLOSE, fd, 0);
}

// Whether descriptor `fd` is open: a copy onto itself changes nothing.
pub fn is_open(fd: Word) -> bool {
    copy(fd, fd).is_ok()
}

// Keep descriptor `fd` from the children this program starts.
pub fn keep(fd: Word) -> Result[(), Word] {
    call(SYS_FDFLAGS, fd, FD_NOINHERIT)
}

// Let them have it again.
pub fn lend(fd: Word) -> Result[(), Word] {
    call(SYS_FDFLAGS, fd, 0)
}

// Copy descriptor `fd` to the highest that holds nothing, kept from children:
// which one. For what a standard one holds, while it lends its number.
pub fn park(fd: Word) -> Result[Word, Word] {
    let mut to = NDESC - 1;
    while to > STDERR && is_open(to) {
        to -= 1;
    }
    if to == STDERR {
        return Err(E_MFILE);
    }
    copy(fd, to)?;
    keep(to)?;
    Ok(to)
}

fn call(n: Word, a: Word, b: Word) -> Result[(), Word] {
    // SAFETY: none of the three calls names memory.
    let got = unsafe { tst_sys(n, a, b, 0, 0, 0) };
    if got < 0 { Err(got) } else { Ok(()) }
}

// A new pipe: the descriptors of its read and its write end.
pub fn pipe() -> Result[(Word, Word), Word] {
    let pid = server("pipe\0", PIPE_PROTOCOL)?;
    let mut more: [Word; 3] = [0; 3];
    // SAFETY: the call names no memory, and the rest of its answer goes to
    // all words of more, which is this call's alone.
    let got = unsafe { tst_sys2(SYS_CALL, pid, PP_PIPE, 0, builtin::addr_mut(more[0]) as Word) };
    if got < 0 { Err(got) } else { Ok((got, more[0])) }
}
