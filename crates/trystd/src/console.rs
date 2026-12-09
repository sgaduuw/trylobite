//! The console server (servers/consd/consd.s, docs/kernel.md, The console): a
//! descriptor for it, and its foreground, the process (or the group it
//! leads) that Ctrl-C ends and Ctrl-Z stops. A
//! program normally has the console already as its standard input,
//! output and error, inherited; these are for the one that hands it out
//! (the shell) and for one that wants Ctrl-C as a key (vi).

use trynum::Word;

use crate::fs::OwnedFd;
use crate::io;
use crate::sys::{self, CONSOLE, word};

/// A new descriptor for the console (CN_OPEN).
pub fn open() -> io::Result<OwnedFd> {
    CONSOLE.call(sys::CN_OPEN, &[]).map(OwnedFd::from_raw)
}

/// Make process `pid` the foreground, which Ctrl-C ends and Ctrl-Z
/// stops (with its group, if it leads one), or nobody with None, when
/// Ctrl-C reaches whoever reads the console as a key.
pub fn set_foreground(pid: Option<u32>) -> io::Result<()> {
    let pid = pid.map_or(sys::NO_FOREGROUND, |p| p as i32);
    CONSOLE.call(sys::CN_FOREGROUND, &[pid]).map(|_| ())
}

/// Make process `pid` (and its group) the foreground, with Ctrl-C and
/// Ctrl-Z read as keys (CN_KEYS): the shell at its prompt, which owns
/// the console but wants Ctrl-C to drop a line. Other groups that read
/// the console meanwhile are stopped, as with any foreground.
pub fn set_foreground_keys(pid: u32) -> io::Result<()> {
    CONSOLE.call(sys::CN_KEYS, &[pid as i32]).map(|_| ())
}

// `set_foreground` and `set_foreground_keys` in words (#221): a process
// below 0 or past an i32 is E_NOPROC, as for process::group_w, rather
// than the one it would be cut to (2^32 - 1 to -1, NO_FOREGROUND).

pub fn set_foreground_w(pid: Option<Word>) -> io::Result<()> {
    let no = io::Error::from_raw_w(word::E_NOPROC);
    let pid = match pid {
        None => None,
        Some(p) => Some(p.to_i32().and_then(|p| p.try_into().ok()).ok_or(no)?),
    };
    set_foreground(pid)
}

pub fn set_foreground_keys_w(pid: Word) -> io::Result<()> {
    let pid = pid.to_i32().and_then(|p| p.try_into().ok());
    set_foreground_keys(pid.ok_or(io::Error::from_raw_w(word::E_NOPROC))?)
}
