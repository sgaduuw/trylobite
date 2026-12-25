// A service's log (sbin/logd, docs/kernel.md, Logs): its rules from the
// service file's `log.` keys, opened at each start and lent to the service as
// its standard output and error.

use layout::E_NOENT;
use layout::LOG_DEFAULT;
use layout::LOG_NAME_MAX;
use layout::SIGKILL;
use trystd::fd;
use trystd::fs;
use trystd::fs::File;
use trystd::io::STDERR;
use trystd::io::STDOUT;
use trystd::log;
use trystd::log::Rules;
use trystd::process;
use trystd::service;
use trystd::signal;
use trystd::time;

// Ticks svcd waits at boot, at most, for logd to serve /dev/log. With
// /etc/init as it ships the first look finds it; with logd listed after svcd
// it took up to 0.48 s (2026-12-23, 1 and 3 harts). And ticks between looks.
const WAIT: DWord = 2000000;
const LOOK: DWord = 50000;

// More than any rule may be, which is logd's to say: where a number stops
// growing, so that no run of digits leaves a word.
const PAST: Word = 1000000;

// The rules of service `name`'s log, as its file's keys have them, or None if
// it is to have none. `say` hears what is wrong with a key, and that no log
// can have the name: a service's is freer, and one is logd's.
pub fn rules[F: Fn([Tryte])](name: [Tryte], text: [Tryte], say: F) -> Option[Rules] {
    if service::is_set(text, "log.disabled") {
        return None;
    }
    if !valid_name(name) || name.same("logd") {
        say("no log can have this name, its output is on the console");
        return None;
    }
    let size = rule(text, "log.size", say);
    let keep = rule(text, "log.keep", say);
    let age = rule(text, "log.age", say);
    let console = if service::is_set(text, "log.console") { 1 } else { 0 };
    Some(Rules { words: [size, keep, age, console] })
}

fn rule[F: Fn([Tryte])](text: [Tryte], key: [Tryte], say: F) -> Word {
    match service::value(text, key) {
        Some(v) => match number(v.of(text)) {
            Some(n) => n,
            None => {
                say(format("{}: not a number, the default is used", key)[..]);
                LOG_DEFAULT
            }
        },
        None => LOG_DEFAULT,
    }
}

fn number(s: [Tryte]) -> Option[Word] {
    if s.len() == 0 || !s.all(fn(t) t >= '0' && t <= '9') {
        return None;
    }
    let mut n = 0;
    for t in s {
        n = (n * 10 + (t - '0') as Word).min(PAST);
    }
    Some(n)
}

// What logd takes for a name (IO_LOGNAME).
fn valid_name(name: [Tryte]) -> bool {
    name.len() <= LOG_NAME_MAX
        && name.all(fn(t) t >= 'a' && t <= 'z' || t >= '0' && t <= '9' || t == '_' || t == '-')
}

// Wait for /dev/log to be there, until WAIT is over: init starts logd first,
// but does not wait for it. Once, at boot, so that no call of svctl's is held
// up later.
pub fn wait() {
    let until = time::ticks() + WAIT;
    loop {
        let there = match fs::open_to_write("/dev/log") {
            Ok(_) => true,
            Err(e) => e != E_NOENT,
        };
        if there || time::ticks() >= until {
            return;
        }
        time::sleep_until(time::ticks() + LOOK);
    }
}

// The log `name` with these rules, which come before anything is written:
// until then logd's defaults hold, and may delete more.
pub fn open(name: [Tryte], rules: Rules) -> Result[File, Word] {
    let log = log::open(name)?;
    log::set(log, rules)?;
    fd::keep(log.fd())?; // the service has it as 1 and 2 only
    Ok(log)
}

// Do `spawn` with `log`, if there is one, as svcd's standard output and
// error, which a child is given, then take svcd's own back. Its copy of the
// log is closed by then, so that logd hears of the service's last.
pub fn lend[F: FnMut() -> Result[Word, Word]](
    sink log: Option[File],
    inout spawn: F,
) -> Result[Word, Word] {
    let log = match log {
        Some(log) => log,
        None => return spawn(),
    };
    let out = fd::park(STDOUT)?;
    let err = match fd::park(STDERR) {
        Ok(err) => err,
        Err(e) => {
            fd::close(out);
            return Err(e);
        }
    };
    let lent = fd::copy(log.fd(), STDOUT).and_then(fn(_) fd::copy(log.fd(), STDERR));
    let done = match lent {
        Ok(_) => spawn(),
        Err(e) => Err(e),
    };
    if fd::copy(out, STDOUT).is_err() || fd::copy(err, STDERR).is_err() {
        // What svcd says would go to the service's log for good: be killed
        // instead, as when it cannot take back its groups.
        let _ = signal::kill(process::id(), SIGKILL);
    }
    fd::close(out);
    fd::close(err);
    done
}
