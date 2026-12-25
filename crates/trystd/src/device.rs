//! A device of /dev (#297), served by a program of its own. sbin/logd
//! calls `register` and answers itself; the others, sbin/nulld,
//! sbin/zerod and sbin/randomd, are Tryst, over tryst/trystd's `device`.
//!
//! The program is started by init with a grant for its one name at
//! `DEV_FD` (/etc/init's `device NAME PATH`), which `register` registers
//! with the file server (IO_MKDEV). An open of the name is checked there,
//! against the mode registered, and passed here (SYS_PASS). A passed
//! call is trusted only from the file server, since it carries no proof
//! of the check but the passer's number.

use trynum::Word;

use crate::io;
use crate::sys::{self, word};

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
