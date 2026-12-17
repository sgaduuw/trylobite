//! rcclone: a thread connects to a host that never answers, its
//! descriptor 3 reserved by the IP server for the whole wait. Once the
//! thread waits in the IP server (ST_REPLY), and a later call of main's
//! to the same server has been answered, the connect's reserve is done:
//! the server takes calls one at a time, in order. try_clone must then
//! pass over 3 and take 4; once the connect has failed, 3 is free again
//! (docs/kernel.md, Descriptors).
#![no_std]

use core::mem::ManuallyDrop;
use trynum::Word;
use trystd::fs::OwnedFd;
use trystd::net::{self, Ipv4Addr, TcpStream};
use trystd::os::{self, State};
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
    let tid = connector.id_w();
    while !matches!(os::process_w(tid).map(|p| p.state), Some(State::Reply)) {
        thread::yield_now();
    }
    net::nameserver()?; // answered after the connect's turn, reserve and all
    let out = ManuallyDrop::new(OwnedFd::from_raw_w(sys::word::STDOUT));
    let during = out.try_clone()?;
    let failed = connector.join()? == sys::E_TIMEDOUT;
    let after = out.try_clone()?;
    let failed = if failed { "true" } else { "false" };
    sayln!("during ", during.raw_w(), " failed ", failed, " after ", after.raw_w());
    Ok(())
}
