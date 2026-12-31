// primes [N [T]]: count the primes below N (20,000 if not given) in T
// threads (2 if not given, at most 9), each taking every T-th odd number,
// and say how many each found and how many harts ran them. On a machine of
// two harts or more (`detrytus run --harts 2`) they run at once, the program
// waiting in `join` meanwhile.

use trystd::env;
use trystd::env::Args;
use trystd::error;
use trystd::io;
use trystd::io::Out;
use trystd::thread;

const MAX_THREADS: Word = 9;
// Words of each thread's stack: `count` calls next to nothing, and the disk
// holds them all, zeros as they are.
const STACK: Word = 162;

// A prime's divisors are tried up to its root, whose square is to stay well
// inside a word.
const MAX_BELOW: Word = 1000000000000;

static mut STACKS: [Word; 1458] = [0; 1458]; // MAX_THREADS * STACK
static mut BELOW: Word = 0; // both set before any thread starts
static mut THREADS: Word = 0;

// Whether a thread found itself on each hart, by hart + 4: the kernel's are
// the middle nine.
static HARTS: [AtomicWord; 9] = [
    AtomicWord::new(0),
    AtomicWord::new(0),
    AtomicWord::new(0),
    AtomicWord::new(0),
    AtomicWord::new(0),
    AtomicWord::new(0),
    AtomicWord::new(0),
    AtomicWord::new(0),
    AtomicWord::new(0),
];

pub fn thread(k: Word) -> Word {
    // SAFETY: neither changes once there are threads.
    let (below, step) = unsafe { (BELOW, THREADS) };
    count(3 + 2 * k, below, 2 * step)
}

// Count the primes among `first` and every `step`-th number after it, odd
// ones all, that are below `below`.
fn count(first: Word, below: Word, step: Word) -> Word {
    note_hart();
    let mut found = 0;
    let mut n = first;
    while n < below {
        if is_prime(n) {
            found += 1;
            if found % 50 == 0 {
                note_hart(); // it may have moved since
            }
        }
        n += step;
    }
    found
}

fn note_hart() { HARTS[thread::hart() + 4].store(1, Order::Relaxed); }

// Whether odd `n`, 3 or more, is prime: trial division by odd numbers.
fn is_prime(n: Word) -> bool {
    let mut d = 3;
    while d * d <= n {
        if n % d == 0 {
            return false;
        }
        d += 2;
    }
    true
}

fn start(k: Word) -> Result[Word, Word] {
    // SAFETY: thread k alone uses its part of STACKS, a static.
    let tid = unsafe {
        thread::tst_thread(k, builtin::addr(STACKS[(k + 1) * STACK - 1]) as Word + 3)
    };
    if tid < 0 { Err(tid) } else { Ok(tid) }
}

// Argument `i` as a number from 1 to `most`, `default` if it is not given.
fn number(args: Args, i: Word, default: Word, most: Word) -> Option[Word] {
    if i >= args.count() {
        return Some(default);
    }
    parse_word(args.at(i)).filter(fn(n) n >= 1 && n <= most)
}

fn print(below: Word, threads: Word) -> Result[(), Word] {
    // SAFETY: there is one thread yet.
    unsafe {
        BELOW = below;
        THREADS = threads;
    }
    let mut tids = [0; MAX_THREADS];
    for k in 0..threads {
        tids[k] = start(k)?;
    }
    let mut o = Out::to(io::STDOUT);
    let mut total = if below > 2 { 1 } else { 0 }; // 2, the one even prime
    for tid in tids[..threads] {
        let found = thread::join(tid)?;
        total += found;
        write(inout o, "thread {}: {} primes\n", tid, found);
    }
    let mut harts = 0;
    for i in 0..HARTS.len() {
        harts += HARTS[i].load(Order::Relaxed);
    }
    write(inout o, "primes below {}: {}\nharts used: {}\n", below, total, harts);
    o.flush()
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let below = number(args, 1, 20000, MAX_BELOW);
    let threads = number(args, 2, 2, MAX_THREADS);
    let (below, threads) = match (below, threads) {
        (Some(below), Some(threads)) if args.count() <= 3 => (below, threads),
        _ => {
            io::eprint("usage: primes [N [T]]");
            return 2;
        }
    };
    match print(below, threads) {
        Ok(_) => 0,
        Err(e) => {
            error::failed("primes", e);
            1
        }
    }
}
