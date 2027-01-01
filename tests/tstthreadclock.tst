// The clocks, read by a thread that is not the process's first. Each call
// answers in two registers, and both must be the calling thread's (#186):
// tests/test_clock.py says what it must print.
use trystd::thread;
use trystd::time;

static mut STACK: [Word; 600] = [0; 600];
static MICROS: AtomicWord = AtomicWord::new(-1);
static NANOS: AtomicWord = AtomicWord::new(-1);

pub fn thread(_arg: Word) -> Word {
    let (_, us) = time::now_parts();
    MICROS.store(us, Order::Release);
    NANOS.store((time::uptime_nanos() % (1000000000 as DWord)) as Word, Order::Release);
    0
}

pub fn run(_argc: Word, _argv: Word) -> Word {
    // SAFETY: the one thread has the stack, a static.
    let tid = unsafe { thread::tst_thread(0, builtin::addr(STACK[599]) as Word + 3) };
    thread::join(tid).unwrap();
    println("micros {} nanos {}", MICROS.load(Order::Acquire) > 0, NANOS.load(Order::Acquire) > 0);
    0
}
