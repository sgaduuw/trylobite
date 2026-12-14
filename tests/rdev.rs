//! rdev: the devices of /dev from Rust, for tests/test_devices.py:
//! /dev/zero's trytes, whether /dev/random's are bytes and not all the
//! same, what a write to /dev/null takes and what a read of it gives.
#![no_std]

use trystd::fs::File;
use trystd::prelude::*;

trystd::main!(run);

fn run() -> i32 {
    let mut zero = [7u8; 100];
    let n = File::open("/dev/zero").and_then(|mut f| f.read(&mut zero)).unwrap_or(0);
    let zeros = zero[..n].iter().filter(|&&b| b == 0).count();
    let _ = Line::new().str("zero ").num(n as i64).str(" ").num(zeros as i64).print();

    let mut random = [0u8; 64];
    let ok = File::open("/dev/random").and_then(|mut f| f.read_exact(&mut random)).is_ok();
    let differ = random.iter().any(|&b| b != random[0]);
    let _ = Line::new().str("random ").num(ok as i64).str(" ").num(differ as i64).print();

    let wrote = File::create("/dev/null").and_then(|mut f| f.write(&[1u8; 500])).unwrap_or(0);
    let mut back = [0u8; 10];
    let read = File::open("/dev/null").and_then(|mut f| f.read(&mut back)).unwrap_or(99);
    let _ = Line::new().str("null ").num(wrote as i64).str(" ").num(read as i64).print();
    0
}
