//! rheap N: a test of trystd's heap (crates/trystd/src/heap.rs). It
//! allocates N small blocks, frees them in a scrambled order (as a
//! sorted Vec<String> is dropped), with some allocations among the
//! frees, and then asks for one block as big as all of them: that it
//! starts where the first did says the freed blocks were merged back
//! into one. tests/test_heap.py also times it, for N and 2N.
#![no_std]

use trynum::Word;
use trystd::prelude::*;

trystd::main!(run);

const SIZE: usize = 24;

fn run() -> Word {
    let n: usize = env::args().nth(1).and_then(|a| a.parse().ok()).unwrap_or(0);
    let mut blocks: Vec<Option<Vec<u8>>> = Vec::with_capacity(n);
    for k in 0..n {
        blocks.push(Some(vec![k as u8; SIZE]));
    }
    let lowest = blocks.iter().flatten().map(|b| b.as_ptr() as usize).min();
    let mut kept = Vec::new();
    for k in 0..n {
        // 7919 is prime, so this visits every index once for N below it.
        let i = k * 7919 % n;
        drop(blocks[i].take());
        if k % 97 == 0 {
            kept.push(vec![1u8; SIZE]);
        }
    }
    drop(kept);
    drop(blocks);
    let Some(lowest) = lowest else {
        sayln!("empty");
        return Word::ZERO;
    };
    let all = vec![0u8; n * SIZE];
    sayln!("merged ", if all.as_ptr() as usize <= lowest { "true" } else { "false" });
    Word::ZERO
}
