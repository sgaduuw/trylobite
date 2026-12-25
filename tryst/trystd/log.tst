// A log of a program's own, kept by sbin/logd (docs/kernel.md, Logs): what
// is written to it is stamped, a line at a time, in /var/log/NAME/current.
// A service of svcd's needs none of this: its output is its log.

use fs;
use fs::File;
use layout::IO_LOGNAME;
use layout::SYS_IOCALL;
use sys::tst_sys;

// Open the log `name`, of a to z, 0 to 9, `_` and `-`, 1 to LOG_NAME_MAX
// of them. Only root may, and E_NOENT says that there is no logd.
pub fn open(name: [Tryte]) -> Result[File, Word] {
    let log = fs::open_to_write("/dev/log")?;
    // SAFETY: logd reads the trytes of name, which the borrow keeps in place.
    let got = unsafe {
        tst_sys(SYS_IOCALL, log.fd(), IO_LOGNAME, builtin::addr(name[0]) as Word, name.len(), 0)
    };
    if got < 0 { Err(got) } else { Ok(log) }
}
