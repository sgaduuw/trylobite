//! The console server (servers/consd/consd.s, docs/kernel.md, The console): a
//! descriptor for it, and its foreground, the process (or the group it
//! leads) that Ctrl-C ends and Ctrl-Z stops. A
//! program normally has the console already as its standard input,
//! output and error, inherited; these are for the one that hands it out
//! (the shell) and for one that wants Ctrl-C as a key (vi).

use trynum::Word;

use crate::fs::OwnedFd;
use crate::io;
use crate::process::process_number;
use crate::sys::{self, CONSOLE};

/// A new descriptor for the console (CN_OPEN).
pub fn open() -> io::Result<OwnedFd> {
    CONSOLE.call_i32(sys::CN_OPEN, &[]).map(OwnedFd::from_raw_i32)
}

/// Make process `pid` the foreground, which Ctrl-C ends and Ctrl-Z
/// stops (with its group, if it leads one), or nobody with None, when
/// Ctrl-C reaches whoever reads the console as a key.
pub fn set_foreground(pid: Option<Word>) -> io::Result<()> {
    let pid = pid.map_or(Ok(sys::NO_FOREGROUND), process_number)?;
    CONSOLE.call_i32(sys::CN_FOREGROUND, &[pid]).map(|_| ())
}

/// Make process `pid` (and its group) the foreground, with Ctrl-C and
/// Ctrl-Z read as keys (CN_KEYS): the shell at its prompt, which owns
/// the console but wants Ctrl-C to drop a line. Other groups that read
/// the console meanwhile are stopped, as with any foreground.
pub fn set_foreground_keys(pid: Word) -> io::Result<()> {
    CONSOLE.call_i32(sys::CN_KEYS, &[process_number(pid)?]).map(|_| ())
}
