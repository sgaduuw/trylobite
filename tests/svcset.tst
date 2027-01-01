// svcset: a service that sets the rules of its own log (IO_LOGSET on
// standard error) to 65,536 KiB, 243 files and the console, says what
// that gave, then 100 lines; for tests/test_svcd_log.py.

use layout::IO_LOGSET;
use layout::SYS_IOCALL;
use trystd::io::STDERR;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

pub fn run(_argc: Word, _argv: Word) -> Word {
    let rules = [65536, 243, 0, 1]; // LR_SIZE, LR_KEEP, LR_AGE, LR_CONSOLE
    // SAFETY: logd reads the four words of rules, alive for the call.
    let gave = unsafe {
        tst_sys(SYS_IOCALL, STDERR, IO_LOGSET, builtin::addr(rules[0]) as Word, 0, 0)
    };
    eprintln("set {}", gave);
    for n in 1..101 {
        eprintln("a line of the service's, {}", n);
    }
    0
}
