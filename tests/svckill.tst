// svckill: a service that tries, over and over, to send SIGKILL to its
// parent, svcd, for tests/test_svcd_review.py. A service user must not
// be able to signal svcd (docs/kernel.md, Users); it says `svckill killed
// N` if it ever could. It tries once a turn while svcd starts the next
// services as the same user, the moments that once let the signal
// through (svcd's real id was theirs for the whole of a start, many
// turns), and stops, saying `svckill refused`, once another service is
// there and svcd's real user id is not this one's. Spinning without a
// yield, or on after that, only kept a one-hart machine from finishing.

use layout::NPROC;
use layout::SIGKILL;
use layout::SYS_YIELD;
use trystd::os;
use trystd::process;
use trystd::signal;
use trystd::users;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

// Tries between looks at the process table, which costs a call a slot.
const TRIES: Word = 64;

pub fn run(_argc: Word, _argv: Word) -> Word {
    let me = process::id();
    let parent = os::process(me).unwrap().parent().unwrap();
    println("svckill running");
    let mut tries = 0;
    loop {
        if signal::kill(parent, SIGKILL).is_ok() {
            println("svckill killed {}", parent);
            return 0;
        }
        tries += 1;
        if tries % TRIES == 0 && past(me, parent) {
            println("svckill refused");
            return 0;
        }
        // SAFETY: the call names no memory.
        unsafe { tst_sys(SYS_YIELD, 0, 0, 0, 0, 0) };
    }
}

// Whether svcd (`parent`) has started another service and has a real
// user id other than this process's: the moment has passed.
fn past(me: Word, parent: Word) -> bool {
    for pid in 0..NPROC {
        if pid != me && os::process(pid).and_then(fn(p) p.parent()) == Some(parent) {
            return users::cred(parent).map(fn(c) c.ruid() != users::own().ruid()).unwrap_or(false);
        }
    }
    false
}
