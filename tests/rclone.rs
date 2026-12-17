//! rclone: a thread opens a file again and again, each open reserving the
//! lowest free descriptor for as long as the file server works; the main
//! thread clones stdout meanwhile. try_clone must pass over a reserved
//! descriptor, never fail with E_BUSY (docs/kernel.md, Descriptors).
#![no_std]

use core::mem::ManuallyDrop;
use trynum::Word;
use core::sync::atomic::{AtomicBool, Ordering};
use trystd::fs::{File, OwnedFd};
use trystd::prelude::*;
use trystd::sync::Arc;

trystd::main!(run);

const OPENS: usize = 150;

fn run() -> io::Result<()> {
    let done = Arc::new(AtomicBool::new(false));
    let theirs = done.clone();
    let opener = thread::spawn(move || {
        let mut opened = Word::ZERO;
        for _ in 0..OPENS {
            if File::open("/notes").is_ok() {
                opened += Word::ONE;
            }
        }
        theirs.store(true, Ordering::SeqCst);
        opened
    });
    let out = ManuallyDrop::new(OwnedFd::from_raw_w(Word::ONE));
    let (mut ok, mut busy, mut other) = (false, Word::ZERO, Word::ZERO);
    while !done.load(Ordering::SeqCst) {
        match out.try_clone() {
            Ok(_) => ok = true,
            Err(e) if e.raw_os_error() == Some(trystd::sys::E_BUSY) => busy += Word::ONE,
            Err(_) => other += Word::ONE,
        }
        // On one hart, give the opener its turn now rather than at the
        // slice's end: it ends in its open's call.
        thread::yield_now();
    }
    let opened = opener.join()?;
    let clones = if ok { "true" } else { "false" };
    sayln!("clones ", clones, " busy ", busy, " other ", other, " opened ", opened);
    Ok(())
}
