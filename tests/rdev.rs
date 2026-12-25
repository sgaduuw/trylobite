//! rdev: the devices of /dev from Rust, for tests/test_devices.py:
//! /dev/zero's trytes, whether /dev/random's come and differ, what a write to /dev/null takes and what a read of it gives.
#![no_std]

use trystd::fs::File;
use trystd::prelude::*;
use trystd::sys::len;

trystd::main!(run);

fn run() {
    let mut zero = [7u8; 100];
    let n = File::open("/dev/zero").and_then(|mut f| f.read(&mut zero)).unwrap_or(0);
    let zeros = zero[..n].iter().filter(|&&b| b == 0).count();
    let _ = Line::new().str("zero ").emit(len(n)).str(" ").emit(len(zeros)).print();

    let mut random = [0u8; 64];
    let ok = File::open("/dev/random").and_then(|mut f| f.read_exact(&mut random)).is_ok();
    // Four at a time, what one call of the kernel gives.
    let differ = random.chunks(4).all(|c| c.iter().any(|&b| b != c[0]));
    let _ = Line::new().str("random ").str(if ok { "1" } else { "0" }).str(" ").str(if differ { "1" } else { "0" }).print();

    let wrote = File::create("/dev/null").and_then(|mut f| f.write(&[1u8; 500])).unwrap_or(0);
    let mut back = [0u8; 10];
    let read = File::open("/dev/null").and_then(|mut f| f.read(&mut back)).unwrap_or(99);
    let _ = Line::new().str("null ").emit(len(wrote)).str(" ").emit(len(read)).print();
}
