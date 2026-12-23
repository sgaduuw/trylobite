// sleep TICKS | sleep TIME: wait, then exit with 0. A bare number is
// ticks of the machine's clock, one per step (detrytus
// docs/platform.md, Time); a number with a unit, `s`, `ms` or `us`
// (`sleep 2s`, `sleep 1.5s`, `sleep 250ms`), is real time, as Unix's
// sleep waits seconds, measured by the monotonic clock. Exit with 2 for
// no number or a bad one.

use trystd::env;
use trystd::io;
use trystd::time;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count() == 2 && wait(args.at(1)) {
        return 0;
    }
    io::eprint("usage: sleep TICKS | sleep NUMBER{s|ms|us}");
    2
}

// Wait as long as `arg` says: false, at once, if it says nothing.
fn wait(arg: [Tryte]) -> bool {
    let whole = digits(arg);
    let n = match env::number(arg[..whole], 10, 9) {
        Some(n) => n as DWord,
        None => return false,
    };
    if whole == arg.len() {
        time::sleep_until(time::ticks() + n);
        return true;
    }
    // The digits after a point, from `start` to `end`, and then the unit.
    let start = if arg[whole] == '.' { whole + 1 } else { whole };
    let end = if start > whole { start + digits(arg[start..]) } else { whole };
    if start > whole && end == start {
        return false;
    }
    let unit = arg[end..];
    let mut part = if unit.same("s") {
        1000000000
    } else if unit.same("ms") {
        1000000
    } else if unit.same("us") {
        1000
    } else {
        return false;
    };
    let mut nanos = n * part as DWord;
    for t in arg[start..end] {
        part /= 10;
        nanos += ((t - '0') as Word * part) as DWord;
    }
    let until = time::uptime_nanos() + nanos;
    loop {
        let left = until - time::uptime_nanos();
        if left <= 0 {
            return true;
        }
        // A tick is about a microsecond: an hour of them at most before
        // the clock is read again, so that what they are off by stays small.
        time::sleep_until(time::ticks() + (left / 1000).max(1).min(3600000000));
    }
}

// How many digits `s` starts with.
fn digits(s: [Tryte]) -> Word {
    s.position(fn(t) t < '0' || t > '9').unwrap_or(s.len())
}
