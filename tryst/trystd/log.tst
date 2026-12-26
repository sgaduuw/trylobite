// A log of a program's own, kept by sbin/logd (docs/kernel.md, Logs): what
// is written to it is stamped, a line at a time, in /var/log/NAME/current.
// A service of svcd's needs none of this: its output is its log. And what
// sbin/logd and sbin/svcd both have to know of a name and a rule.

use fs;
use fs::File;
use layout::IO_LOGNAME;
use layout::IO_LOGSET;
use layout::LOG_NAME_MAX;
use layout::LOG_RULES;
use layout::SYS_IOCALL;
use sys::tst_sys;

// More than any rule may be, which is logd's to say: where a number stops
// growing, so that no run of digits leaves a word.
const PAST: Word = 1000000;

// Whether `name` can be a log: 1 to LOG_NAME_MAX of a to z, 0 to 9, `_` and
// `-`. It becomes a directory of /var/log, so nothing that means something in
// a path is let in.
pub fn valid_name(name: [Tryte]) -> bool {
    name.len() > 0
        && name.len() <= LOG_NAME_MAX
        && name.all(fn(t) t >= 'a' && t <= 'z' || t >= '0' && t <= '9' || t == '_' || t == '-')
}

// A rule's value, `s` as a whole number of digits only, held at PAST.
pub fn number(s: [Tryte]) -> Option[Word] {
    if s.len() == 0 || !s.all(fn(t) t >= '0' && t <= '9') {
        return None;
    }
    let mut n = 0;
    for t in s {
        n = (n * 10 + (t - '0') as Word).min(PAST);
    }
    Some(n)
}

// Open the log `name`, one `valid_name` takes. Only root may, and E_NOENT says
// that there is no logd.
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
