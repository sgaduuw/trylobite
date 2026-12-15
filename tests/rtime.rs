//! rtime: trystd's clock past +H27, tried from inside a program
//! (tests/test_wide_time.py). The kernel takes and gives times as two
//! words, and lib/rust-start.s turns them into the i64 trystd's callers
//! see and back, so ticks, sleep_until, sleep_ticks and alarm count on
//! once the clock's low word has passed the largest word.
#![no_std]

use core::sync::atomic::{AtomicBool, Ordering};
use trynum::DWord;
use trystd::prelude::*;
use trystd::os;
use trystd::signal::{self, Handler};
use trystd::sys;

trystd::main!(run);

/// The largest word, (3^27 - 1) / 2 ticks, some 44 days of idle time.
const H27: i64 = 3_812_798_742_493;
/// H27 as a double word, as HartInfo keeps its times.
const H27_W: DWord = DWord::new(3_812_798_742_493);

static RANG: AtomicBool = AtomicBool::new(false);

fn rang(_: i32) {
    RANG.store(true, Ordering::SeqCst);
}

fn run() -> io::Result<()> {
    // In two sleeps, as test_wide_time.py's cross: the first pick after
    // a long idle catches up the load averages.
    sys::sleep_until(H27 - 1_000_000);
    sys::sleep_until(H27 - 100_000);
    let start = sys::ticks();
    println!("short {}", start < H27);

    // An alarm set short of +H27 to ring past it: its time's low word
    // wraps, and the start code carries into the high (rt$later). It
    // must not ring during a nap that ends short of +H27 still.
    signal::signal(signal::SIGALRM, Handler::Catch(rang))?;
    signal::alarm(150_000);
    thread::sleep_ticks(20_000);
    let early = RANG.load(Ordering::SeqCst);

    let until = start + 200_000; // across +H27; the alarm rings meanwhile
    sys::sleep_until(until);
    let woke = sys::ticks();
    println!("slept {} {} past {}", woke >= until, woke < until + 1_000_000, woke > H27);
    println!("alarm across {} {}", !early, RANG.load(Ordering::SeqCst));
    let before = sys::ticks();
    thread::sleep_ticks(50_000);
    println!("nap {}", sys::ticks() - before >= 50_000);

    RANG.store(false, Ordering::SeqCst);
    let set = sys::ticks();
    signal::alarm(3_000);
    while !RANG.load(Ordering::SeqCst) {
        thread::sleep_ticks(1_000);
    }
    println!("alarm {}", sys::ticks() - set >= 3_000);

    RANG.store(false, Ordering::SeqCst);
    signal::alarm(3_000);
    signal::cancel_alarm();
    thread::sleep_ticks(10_000);
    println!("cancelled {}", !RANG.load(Ordering::SeqCst));

    // What the kernel reports (info, hartinfo) is two words too.
    let info = os::info().time();
    let hart = os::hart(0).map_or(DWord::ZERO, |h| h.time);
    let now = sys::ticks();
    let now_w = sys::ticks_w();
    println!("info {} hart {}", info > H27 && info <= now, hart > H27_W && hart <= now_w);
    Ok(())
}
