//! rthreads [N [T]]: count the primes below N (20,000 if not given) in T
//! threads (2 if not given, at most 9), each taking every T-th odd
//! number, and say how many harts ran them. The threads add to one
//! total behind a `Mutex`, and each notes which harts it found itself
//! on; on a machine of two harts or more they run at once (`detrytus
//! run --harts 2`), the program waiting in `join` meanwhile.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::sync::{Arc, Mutex, PoisonError};

trystd::main!(run);

/// What the threads share: the primes found so far, and the harts that
/// ran any of them, by hart + 4 (the kernel's middle nine).
struct Tally {
    primes: Word,
    harts: [bool; 9],
}

fn run() -> Word {
    let args: Vec<&str> = env::args().collect();
    let below = arg(&args, 1, Word::new(20_000), Word::new(4_294_967_295));
    let threads = arg(&args, 2, Word::new(2), Word::new(9));
    let (Some(below), Some(threads)) = (below, threads) else {
        esayln!("usage: rthreads [N [T]]");
        return Word::new(2);
    };
    let tally = Arc::new(Mutex::new(Tally {
        primes: Word::from(u8::from(below > Word::new(2))), // 2, the one even prime
        harts: [false; 9],
    }));
    let mut handles = Vec::new();
    let mut k = Word::ZERO;
    while k < threads {
        let tally = tally.clone();
        handles.push(thread::spawn(move || count(&tally, below, k, threads)));
        k += Word::ONE;
    }
    for h in handles {
        let tid = h.id_w();
        let found = match h.join() {
            Ok(found) => found,
            Err(_) => {
                let _ = io::stderr().write_all(b"rthreads: a thread was not joined\n");
                return Word::ONE;
            }
        };
        sayln!("thread ", tid, ": ", found, " primes");
    }
    let t = tally.lock().unwrap_or_else(PoisonError::into_inner);
    sayln!("primes below ", below, ": ", t.primes);
    sayln!("harts used: ", t.harts.iter().filter(|&&h| h).count());
    Word::ZERO
}

/// Argument `k` as a number from 1 to `max`, `default` if not given.
fn arg(args: &[&str], k: usize, default: Word, max: Word) -> Option<Word> {
    match args.get(k) {
        None => Some(default),
        Some(a) => a.parse().ok().and_then(Word::from_usize).filter(|&n| n >= Word::ONE && n <= max),
    }
}

/// Count the primes among the odd numbers 3 + 2 * (k + step * i) below
/// `below`, adding them to the tally as it goes: how many it found.
fn count(tally: &Mutex<Tally>, below: Word, k: Word, step: Word) -> Word {
    let two = Word::new(2);
    let mut found = Word::ZERO;
    let mut batch = Word::ZERO;
    let mut n = Word::new(3) + two * k;
    while n < below {
        if is_prime(n) {
            found += Word::ONE;
            batch += Word::ONE;
        }
        n += two * step;
        if batch == Word::new(50) || n >= below {
            // Now and then, so the lock is taken while others work.
            let mut t = tally.lock().unwrap_or_else(PoisonError::into_inner);
            t.primes += batch;
            if let Some(h) = (thread::hart_w() + Word::new(4)).to_usize().and_then(|h| t.harts.get_mut(h)) {
                *h = true;
            }
            batch = Word::ZERO;
        }
    }
    found
}

/// Whether odd `n`, 3 or more, is prime: trial division by odd numbers.
fn is_prime(n: Word) -> bool {
    let mut d = Word::new(3);
    while d * d <= n {
        if n % d == Word::ZERO {
            return false;
        }
        d += Word::new(2);
    }
    true
}
