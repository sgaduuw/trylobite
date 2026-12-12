//! A program the subset checker passes that still uses binary floats:
//! no `f32`/`f64` token and no float literal, yet `as_secs_f64` is f64.
//! `detrytus ll --no-binary-float` refuses it (tests/test_float.py), so it
//! sits here, apart from the programs the suite builds.
#![no_std]

use core::time::Duration;
use trystd::prelude::*;

trystd::main!(run);

fn run() -> io::Result<()> {
    // From the arguments, so the compiler cannot fold the float away.
    let n = env::args().count().try_into().unwrap_or_default();
    let d = Duration::from_millis(n) * 1500;
    let whole = d.as_secs_f64() as usize;
    sayln!("seconds ", whole);
    Ok(())
}
