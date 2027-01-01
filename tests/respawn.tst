// respawn: ignores SIGTERM, and starts /bin/sleep every tenth of a second,
// saying what came of it: for tests/test_down.py.

use layout::SIGTERM;
use layout::SIG_IGN;
use layout::SYS_SIGACTION;
use trystd::error;
use trystd::process;
use trystd::time;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

pub fn run(_argc: Word, _argv: Word) -> Word {
    // SAFETY: the call names no memory.
    assert(unsafe { tst_sys(SYS_SIGACTION, SIGTERM, SIG_IGN, 0, 0, 0) } >= 0);
    loop {
        match process::run("/bin/sleep\00\0") {
            Ok(_) => println("respawn: started"),
            Err(e) => println("respawn: {}", error::words(e)),
        }
        time::sleep_until(time::ticks() + 100000);
    }
}
