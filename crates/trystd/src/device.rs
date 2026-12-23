//! A device of /dev (#297), served by a program of its own: sbin/nulld,
//! sbin/zerod and sbin/randomd each call `serve` and nothing else;
//! sbin/logd, whose handles differ, calls `register` and answers itself.
//!
//! The program is started by init with a grant for its one name at
//! `DEV_FD` (/etc/init's `device NAME PATH`), which `register` registers
//! with the file server (IO_MKDEV). An open of the name is checked there,
//! against the mode registered, and passed here (SYS_PASS): `serve` gives
//! the opener a descriptor for the device, handle 0, whose reads `fill`
//! answers and whose writes are taken whole and kept nowhere. A passed
//! call is trusted only from the file server, since it carries no proof
//! of the check but the passer's number.

use trynum::Word;

use crate::io;
use crate::sys::{self, Received, word};

/// Trytes a read gives at most, in one piece: a caller wanting more
/// reads again, as for a pipe.
const PIECE: usize = 243;

/// The device's one handle.
const HANDLE: Word = Word::ZERO;

/// Register the device whose grant is at `DEV_FD` with permissions
/// `mode` (0 to 0o777): the file server's process, whose passed opens
/// alone are to be taken. Fails with no grant, or if another server has
/// the device.
pub fn register(mode: Word) -> io::Result<Word> {
    sys::check(sys::call(word::SYS_IOCALL, &[word::DEV_FD, word::IO_MKDEV, mode]))?;
    let fs = sys::FS.pid()?;
    // The grant is no use to anyone else, and none of this program's
    // children (it has none) should hold it.
    let _ = sys::call(word::SYS_CLOSE, &[word::DEV_FD]);
    Ok(fs)
}

/// Register the device (`register`), then answer its opens, reads and
/// writes for ever: a read with what `fill` puts in the start of the
/// buffer it is given, and how much (0, the end, for /dev/null). Fails
/// only if the device cannot be registered.
pub fn serve(mode: Word, mut fill: impl FnMut(&mut [u8]) -> usize) -> io::Result<()> {
    let fs = register(mode)?;
    let mut piece = [0u8; PIECE];
    loop {
        let Received::Call { from, words: [op, handle, x, y], .. } = sys::receive() else {
            continue; // notices: a descriptor closed, which costs nothing here
        };
        let answer = if op == word::PASSED {
            if handle == fs { sys::call(word::SYS_GIVE, &[from, HANDLE]) } else { word::E_PERM }
        } else if handle != HANDLE {
            word::E_BADF
        } else if op == word::IO_WRITE {
            if y < Word::ZERO { word::E_INVAL } else { y }
        } else if op == word::IO_READ {
            let want = y.to_usize().unwrap_or(0).min(PIECE);
            let n = fill(&mut piece[..want]).min(want);
            match sys::copy_out(from, &piece[..n], x) {
                Ok(()) => sys::len(n),
                Err(_) => word::E_FAULT,
            }
        } else {
            word::E_INVAL
        };
        let _ = sys::reply(from, answer);
    }
}
