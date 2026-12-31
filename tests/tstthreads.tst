// tstthreads WHAT ARG...: tryst/trystd's thread and sync from inside, for
// tests/test_trystd_threads.py. Every thread starts at `thread` below,
// told apart by its argument: 0 to THREADS - 1 count, SLEEPER takes the
// lock once, WAITER and up wait for GATE to open.

use layout::ST_FUTEX;
use trystd::env;
use trystd::env::Args;
use trystd::os;
use trystd::sync::Condvar;
use trystd::sync::Mutex;
use trystd::sync::RawLock;
use trystd::thread;

const THREADS: Word = 4;
const STACK: Word = 600; // words of each thread's stack
const SLEEPER: Word = 100;
const WAITER: Word = 200;

static LOCK: RawLock = RawLock::new();
static mut STACKS: [Word; 2400] = [0; 2400]; // THREADS * STACK
static mut COUNT: Word = 0; // LOCK guards it
static mut ROUNDS: Word = 0; // set before any thread starts
// Whether a thread found the lock taken: what makes the count a test.
static CONTENDED: AtomicWord = AtomicWord::new(0);

// How many wait, or below 0 once it is open, and what they wait on.
struct Gate { waiting: Mutex[Word], opened: Condvar }
static mut GATE: Option[Gate] = None; // set before any thread starts

// Thread `n`'s stack: the word above the last of its part of STACKS.
fn stack(n: Word) -> Word {
    // SAFETY: only the address is taken.
    unsafe { builtin::addr(STACKS[(n + 1) * STACK - 1]) as Word + 3 }
}

fn start(arg: Word, n: Word) -> Word {
    // SAFETY: thread n alone uses its part of STACKS, which is a static,
    // until it is joined below.
    unsafe { thread::tst_thread(arg, stack(n)) }
}

pub fn thread(arg: Word) -> Word {
    if arg == SLEEPER {
        LOCK.lock();
        LOCK.unlock();
        return 7;
    }
    if arg >= WAITER {
        // SAFETY: GATE was set before this thread started.
        unsafe { pass(GATE) };
        return arg;
    }
    // SAFETY: ROUNDS was set before this thread started.
    let rounds = unsafe { ROUNDS };
    for _ in 0..rounds {
        if !LOCK.try_lock() {
            CONTENDED.fetch_add(1, Order::Relaxed);
            LOCK.lock();
        }
        // Read, wait a little, write: without the lock another thread's
        // add comes in between and one of the two is lost.
        // SAFETY: LOCK is held.
        let was = unsafe { COUNT };
        let mut k = 0;
        while k < 300 {
            k += 1;
        }
        // SAFETY: LOCK is held.
        unsafe { COUNT = was + 1 };
        LOCK.unlock();
    }
    arg + 1
}

// count T N: T threads add 1 N times each; the total, the sum of their
// codes, and whether any found the lock taken.
fn count(args: Args) {
    let t = parse_word(args.at(2)).unwrap();
    // SAFETY: no thread runs yet.
    unsafe { ROUNDS = parse_word(args.at(3)).unwrap() };
    let mut tids = [0; 4];
    for n in 0..t {
        tids[n] = start(n, n);
    }
    let mut codes = 0;
    for n in 0..t {
        codes += thread::join(tids[n]).unwrap();
    }
    // SAFETY: every thread has been joined.
    let contended = CONTENDED.load(Order::Relaxed) > 0;
    println("count {} codes {} contended {}", unsafe { COUNT }, codes, contended);
}

// sleeps: a thread that wants the lock while this one has it waits in
// the kernel (ST_FUTEX), not on a hart; once let go it takes it and ends.
fn sleeps() {
    LOCK.lock();
    let tid = start(SLEEPER, 0);
    let mut asleep = false;
    let mut looks = 0;
    while !asleep && looks < 2000 {
        asleep = os::process(tid).is_some_and(fn(p) p.state() == ST_FUTEX);
        looks += 1;
    }
    LOCK.unlock();
    let code = thread::join(tid).unwrap();
    println("asleep {} code {}", asleep, code);
}

fn pass(gate: Option[Gate]) {
    if let Some(g) = gate {
        g.waiting.with(fn(inout n) { n += 1; });
        let _: bool = g.waiting.wait(g.opened, fn(inout n) if n < 0 { Some(true) } else { None });
    }
}

// Open `gate` once THREADS wait for it.
fn open(gate: Option[Gate]) {
    if let Some(g) = gate {
        while !g.waiting.with(fn(inout n) {
            if n < THREADS {
                return false;
            }
            n = -1;
            true
        }) {}
        g.opened.notify_all();
    }
}

// all: THREADS threads wait on one Condvar, and one notify_all wakes them.
fn all() {
    // SAFETY: no thread runs yet.
    unsafe { GATE = Some(Gate { waiting: Mutex::new(0), opened: Condvar::new() }) };
    let mut tids = [0; 4];
    for n in 0..THREADS {
        tids[n] = start(WAITER + n, n);
    }
    // SAFETY: as in thread.
    unsafe { open(GATE) };
    let mut codes = 0;
    for n in 0..THREADS {
        codes += thread::join(tids[n]).unwrap();
    }
    println("codes {}", codes);
}

// tries: try_lock takes a free lock, not a taken one; and join refuses
// the caller itself.
fn tries() {
    let first = LOCK.try_lock();
    let second = LOCK.try_lock();
    LOCK.unlock();
    let third = LOCK.try_lock();
    LOCK.unlock();
    let me = thread::join(thread::me());
    println("{} {} {} {}", first, second, third, me.is_err());
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let what = args.at(1);
    if what.same("count") { count(args); }
    if what.same("sleeps") { sleeps(); }
    if what.same("tries") { tries(); }
    if what.same("all") { all(); }
    0
}
