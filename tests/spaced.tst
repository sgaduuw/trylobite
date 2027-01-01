// spaced PID N SPIN MS: after MS ms, send PID SIGTERM up to N times, with
// SPIN turns of a loop between: signals close together, for tests/test_logd.py.

use layout::SIGTERM;
use trystd::env;
use trystd::signal;
use trystd::time;

static TURNS: AtomicWord = AtomicWord::new(0);

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let number = fn(i: Word) parse_word(args.at(i)).unwrap();
    let (pid, most, spin) = (number(1), number(2), number(3));
    time::sleep_nanos(number(4) as DWord * 1000000);
    let mut n = 0;
    while n < most && signal::kill(pid, SIGTERM).is_ok() {
        n += 1;
        for _ in 0..spin {
            TURNS.fetch_add(1, Order::Relaxed);
        }
    }
    println("sent {}", n);
    0
}
