//! rclone: a thread opens a file again and again, each open reserving the
//! lowest free descriptor for as long as the file server works; the main
//! thread clones stdout meanwhile. try_clone must pass over a reserved
//! descriptor, never fail with E_BUSY (docs/kernel.md, Descriptors).
#![no_std]

use core::mem::ManuallyDrop;
use core::sync::atomic::{AtomicBool, Ordering};
use trystd::fs::{File, OwnedFd};
use trystd::prelude::*;
use trystd::sync::Arc;

trystd::main!(run);

const OPENS: u32 = 150;

fn run() -> io::Result<()> {
    let done = Arc::new(AtomicBool::new(false));
    let theirs = done.clone();
    let opener = thread::spawn(move || {
        let mut opened = 0;
        for _ in 0..OPENS {
            opened += File::open("/notes").is_ok() as u32;
        }
        theirs.store(true, Ordering::SeqCst);
        opened
    });
    let out = ManuallyDrop::new(OwnedFd::from_raw(1));
    let (mut ok, mut busy, mut other) = (0, 0, 0);
    while !done.load(Ordering::SeqCst) {
        match out.try_clone() {
            Ok(_) => ok += 1,
            Err(e) if e.raw_os_error() == Some(trystd::sys::E_BUSY) => busy += 1,
            Err(_) => other += 1,
        }
        // A thread that only makes calls is not preempted on one hart:
        // give the opener its turn, which ends in its open's call.
        thread::yield_now();
    }
    let opened = opener.join()?;
    println!("clones {} busy {busy} other {other} opened {opened}", ok > 0);
    Ok(())
}
