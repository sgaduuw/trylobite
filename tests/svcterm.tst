// svcterm [-i]: a service for tests/test_svctl.py that can be told
// things. With `-i` it ignores SIGTERM, so only SIGKILL ends it: the
// service svcd must kill after its grace. It says `svcterm hup` on
// every SIGHUP (what `svctl reload` sends), and otherwise sleeps.

use layout::SIGHUP;
use layout::SIGTERM;
use layout::SIG_IGN;
use layout::SYS_SIGACTION;
use trystd::env;
use trystd::ipc;
use trystd::signal;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

static HUP: AtomicWord = AtomicWord::new(0);

pub fn run(argc: Word, argv: Word) -> Word {
    signal::notice(SIGHUP, HUP).unwrap();
    if argc > 1 && env::args(argc, argv).at(1).same("-i") {
        // SAFETY: the call names no memory.
        assert(unsafe { tst_sys(SYS_SIGACTION, SIGTERM, SIG_IGN, 0, 0, 0) } >= 0);
    }
    loop {
        ipc::receive(); // the signal's notice: nobody calls this process
        if HUP.swap(0, Order::AcqRel) == 1 {
            println("svcterm hup");
        }
    }
}
