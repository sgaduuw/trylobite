// A log of a program's own, kept by sbin/logd (docs/kernel.md, Logs): what
// is written to it is stamped, a line at a time, in /var/log/NAME/current.
// A service of svcd's needs none of this: its output is its log.

use fs;
use fs::File;
use layout::IO_LOGNAME;
use layout::IO_LOGSET;
use layout::LOG_RULES;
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

// A log's rules, in IO_LOGSET's order: the KiB a file may take, the full files
// kept, the days they are, and 1 for a copy on the console. LOG_DEFAULT is
// logd's own.
pub struct Rules { pub words: [Word; LOG_RULES / 3] }

// Give the log its rules: before the first line, which is kept by those there
// are, and once an open (E_INVAL).
pub fn set(log: File, rules: Rules) -> Result[(), Word] {
    // SAFETY: logd reads the words of rules, which the borrow keeps in place.
    let got = unsafe {
        tst_sys(SYS_IOCALL, log.fd(), IO_LOGSET, builtin::addr(rules.words[0]) as Word, 0, 0)
    };
    if got < 0 { Err(got) } else { Ok(()) }
}
