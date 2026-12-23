//! A service's log (sbin/logd, docs/kernel.md, Logs): its rules from the
//! service file's `log.` keys, opened at each start and lent to the
//! service as its standard output and error.

use trynum::{DWord, Word};
use trystd::fs::{OwnedFd, dup2};
use trystd::prelude::*;
use trystd::sys::{self, Words, index, word};

/// Ticks svcd waits at boot, at most, for logd to serve /dev/log. With
/// /etc/init as it ships the first look finds it; with logd listed after
/// svcd it took up to 0.48 s (2026-12-23, 1 and 3 harts).
const WAIT: DWord = DWord::new(2_000_000);
/// Ticks between two looks.
const LOOK: DWord = DWord::new(50_000);

/// `size`, `keep`, `age` and `console`, as IO_LOGSET takes them.
pub struct Rules([Word; 4]);

/// The rules of service `name`'s log as its file's keys have them, or
/// None if it is to have none. `say` hears what is wrong with a key, and
/// that no log can have the name: a service's is freer, and one is logd's.
pub fn rules<F: Fn(&str, &str)>(name: &str, keys: &trysvc::Log, say: F) -> Option<Rules> {
    if keys.disabled {
        return None;
    }
    if !trylog::valid_name(name.as_bytes()) || name == trylog::OWN {
        say("", "no log can have this name, its output is on the console");
        return None;
    }
    // Whether a number is in its range is logd's to say.
    let number = |key: &str, value: Option<&str>| {
        value.map_or(word::LOG_DEFAULT, |v| {
            trylog::number(v).unwrap_or_else(|| {
                say(key, ": not a number, the default is used");
                word::LOG_DEFAULT
            })
        })
    };
    Some(Rules([
        number("log.size", keys.size),
        number("log.keep", keys.keep),
        number("log.age", keys.age),
        Word::from(keys.console),
    ]))
}

fn device() -> io::Result<OwnedFd> {
    fs::OpenOptions::new().write(true).open("/dev/log").map(fs::File::into_fd)
}

/// Wait for /dev/log to be there, until WAIT is over: init starts logd
/// first, but does not wait for it. Once, at boot, so that no call of
/// svctl's is held up later.
pub fn wait() {
    let until = sys::ticks() + WAIT;
    while device().is_err_and(|e| e.raw_os_error() == Some(sys::E_NOENT)) && sys::ticks() < until {
        sys::sleep_until(sys::ticks() + LOOK);
    }
}

/// The log `name` with these rules, which come before anything is
/// written: until then logd's defaults hold, and may delete more.
pub fn open(name: &str, rules: &Rules) -> io::Result<OwnedFd> {
    let log = device()?;
    log.set_inherit(false)?; // the service has it as 1 and 2 only
    let mut words: Words<{ index::LOG_RULES + 4 }> = Words::new();
    for (at, w) in [index::LR_SIZE, index::LR_KEEP, index::LR_AGE, index::LR_CONSOLE].into_iter().zip(rules.0) {
        words.set_word(at, w);
    }
    for (op, x, y) in [
        (word::IO_LOGNAME, sys::len(name.as_ptr() as usize), sys::len(name.len())),
        (word::IO_LOGSET, words.ptr(), Word::ZERO),
    ] {
        sys::check(sys::call(word::SYS_IOCALL, &[log.raw(), op, x, y]))?;
    }
    Ok(log)
}

/// Do `spawn` with `log`, if there is one, as svcd's standard output and
/// error, which a child is given, then take svcd's own back. Its copy of
/// the log is closed by then, so that logd hears of the service's last.
pub fn lend<T, F: FnOnce() -> io::Result<T>>(log: Option<OwnedFd>, spawn: F) -> io::Result<T> {
    let Some(log) = log else { return spawn() };
    let std = [sys::STDOUT, sys::STDERR].map(|fd| Word::new(fd.into()));
    let mut own = Vec::new();
    for fd in std {
        own.push(core::mem::ManuallyDrop::new(OwnedFd::from_raw(fd)).try_clone()?);
    }
    let lent = std.iter().try_for_each(|&fd| dup2(log.raw(), fd));
    let done = lent.and_then(|()| spawn());
    for (kept, fd) in own.iter().zip(std) {
        if dup2(kept.raw(), fd).is_err() {
            // What svcd says would go to the service's log for good: be
            // killed instead, as when it cannot take back its groups.
            let _ = signal::raise(word::SIGKILL);
        }
    }
    done
}
