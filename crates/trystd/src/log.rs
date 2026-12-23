//! A log of a program's own, kept by sbin/logd (docs/kernel.md, Logs):
//! what is written to it is stamped, a line at a time, in
//! `/var/log/<name>/current`. Only root may open one (E_ACCES), and
//! E_NOENT says that there is no logd. A service of svcd's needs none of
//! this: its standard output and error are its log.

use trynum::Word;

use crate::fs::{File, OpenOptions};
use crate::io;
use crate::sys::{self, Words, index, word};

/// Open the log `name`, of a to z, 0 to 9, `_` and `-`, at most 32
/// (E_INVAL for another).
pub fn open(name: &str) -> io::Result<File> {
    let log = OpenOptions::new().write(true).open("/dev/log")?;
    log.as_fd().iocall(word::IO_LOGNAME, sys::len(name.as_ptr() as usize), sys::len(name.len()))?;
    Ok(log)
}

/// Give the log its rules, `size`, `keep`, `age` and `console`, each
/// `LOG_DEFAULT` for logd's own: before the first line, which is kept by
/// the rules there are, and once an open (E_INVAL).
pub fn set(log: &File, rules: [Word; 4]) -> io::Result<()> {
    let mut words: Words<{ index::LOG_RULES + 4 }> = Words::new();
    for (at, w) in [index::LR_SIZE, index::LR_KEEP, index::LR_AGE, index::LR_CONSOLE].into_iter().zip(rules) {
        words.set_word(at, w);
    }
    log.as_fd().iocall(word::IO_LOGSET, words.ptr(), Word::ZERO).map(|_| ())
}
