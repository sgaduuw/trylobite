//! rcclone: a thread connects to a host that never answers, its
//! descriptor 3 reserved by the IP server for the whole wait. Once main
//! sees 3 reserved (dup2 onto it is E_BUSY), try_clone must pass over it
//! and take 4; once the connect has failed, 3 is free again
//! (docs/kernel.md, Descriptors).
#![no_std]

use core::mem::ManuallyDrop;
use trystd::fs::{close, dup2, OwnedFd};
use trystd::net::{Ipv4Addr, TcpStream};
use trystd::prelude::*;
use trystd::sys;

trystd::main!(run);

fn run() -> io::Result<()> {
    let connector = thread::spawn(|| {
        let nobody = Ipv4Addr::new(10, 0, 0, 9);
        match TcpStream::connect((nobody, 7)) {
            Ok(_) => 0,
            Err(e) => e.raw_os_error().unwrap_or(0),
        }
    });
    loop {
        match dup2(sys::STDOUT, 3) {
            Ok(()) => close(3), // not yet reserved
            Err(e) if e.raw_os_error() == Some(sys::E_BUSY) => break,
            Err(e) => return Err(e),
        }
        thread::yield_now();
    }
    let out = ManuallyDrop::new(OwnedFd::from_raw(sys::STDOUT));
    let during = out.try_clone()?;
    let failed = connector.join()? == sys::E_TIMEDOUT;
    let after = out.try_clone()?;
    println!("during {} failed {failed} after {}", during.raw(), after.raw());
    Ok(())
}
