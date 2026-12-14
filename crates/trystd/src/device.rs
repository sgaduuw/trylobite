//! A device of /dev (#297), served by a program of its own: sbin/nulld,
//! sbin/zerod and sbin/randomd each call `serve` and nothing else.
//!
//! The program is started by init with a grant for its one name at
//! `DEV_FD` (/etc/init's `device NAME PATH`), which `serve` registers
//! with the file server (IO_MKDEV). An open of the name is checked there,
//! against the mode registered, and passed here (SYS_PASS): `serve` gives
//! the opener a descriptor for the device, handle 0, whose reads `fill`
//! answers and whose writes are taken whole and kept nowhere. A passed
//! call is trusted only from the file server, since it carries no proof
//! of the check but the passer's number.

use trynum::Word;

use crate::io;
use crate::sys::{self, ReceivedW, word};

/// Trytes a read gives at most, in one piece: a caller wanting more
/// reads again, as for a pipe.
const PIECE: usize = 243;

/// The device's one handle.
const HANDLE: Word = Word::ZERO;

/// Register the device whose grant is at `DEV_FD` with permissions
/// `mode` (0 to 0o777), then answer its opens, reads and writes for
/// ever: a read with what `fill` puts in the start of the buffer it is
/// given, and how much (0, the end, for /dev/null). Fails only if the
/// device cannot be registered: no grant, or another server has it.
pub fn serve(mode: i64, mut fill: impl FnMut(&mut [u8]) -> usize) -> io::Result<()> {
    sys::check_w(sys::call_w(word::SYS_IOCALL, &[word::DEV_FD, word::IO_MKDEV, Word::new(mode)]))?;
    let fs = sys::FS.pid_w()?;
    // The grant is no use to anyone else, and none of this program's
    // children (it has none) should hold it.
    let _ = sys::call_w(word::SYS_CLOSE, &[word::DEV_FD]);
    let mut piece = [0u8; PIECE];
    loop {
        let ReceivedW::Call { from, words: [op, handle, x, y] } = sys::receive_w() else {
            continue; // notices: a descriptor closed, which costs nothing here
        };
        let answer = if op == word::PASSED {
            if handle == fs { sys::call_w(word::SYS_GIVE, &[from, HANDLE]) } else { word::E_PERM }
        } else if handle != HANDLE {
            word::E_BADF
        } else if op == word::IO_WRITE {
            if y < Word::ZERO { word::E_INVAL } else { y }
        } else if op == word::IO_READ {
            let want = y.to_usize().unwrap_or(0).min(PIECE);
            let n = fill(&mut piece[..want]).min(want);
            match sys::copy_out_w(from, &piece[..n], x) {
                Ok(()) => sys::len_w(n),
                Err(_) => word::E_FAULT,
            }
        } else {
            word::E_INVAL
        };
        let _ = sys::reply_w(from, answer);
    }
}
