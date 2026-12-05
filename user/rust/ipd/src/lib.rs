//! The IP server: the layer of the network stack above
//! the network server, speaking ARP, ICMP, UDP and TCP over IPv4 for the
//! calls of IP_PROTOCOL (include/layout.s). While it is ported from
//! user/ipd.s, which serves meanwhile, it does only what every server
//! does: it finds the network server, learns the interface's address,
//! becomes its listener (NT_LISTEN), registers as "ip", and answers
//! calls one at a time, IP_ADDRESS with no address yet and any other
//! with E_INVAL.
//!
//! Its state is one `Server`, in its heap rather than its image, as the
//! file server's is (user/rust/fsd).

#![no_std]

#[expect(dead_code, reason = "the calls the protocols will make as they move here")]
mod sys;

pub mod layout {
    //! include/layout.s's numbers, every one an i64.
    include!(concat!(env!("OUT_DIR"), "/layout.rs"));
}

use layout::*;

struct Server {
    net: i64, // the network server
}

/// The server's state, in its heap: brk's pages are zeroed, so only what
/// is not zero in a new server is set.
fn server() -> &'static mut Server {
    let start = sys::brk(BRK_QUERY); // the heap's start
    let at = (start + 7) & !7; // as Rust aligns an i64
    let end = at + core::mem::size_of::<Server>() as i64;
    if sys::brk(end) < 0 {
        sys::exit(E_NOMEM);
    }
    unsafe { &mut *(at as usize as *mut Server) }
}

/// `r`, unless it is an error: then the server cannot serve, and ends
/// with it. Startup treats E_INTR like any other failure: ipd catches no
/// signal and netd never answers NOTE_INTR, so none arrives. Retry E_INTR
/// here if either changes.
fn must(r: i64) -> i64 {
    if r < 0 {
        sys::exit(r);
    }
    r
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    sys::exit(E_IO)
}

/// Start here (user/ipd-rs.s): find the network server, waiting for it
/// to start, learn its address and listen to it, then register, then
/// answer calls for ever. A second IP server finds the name taken, and
/// leaves with why.
#[unsafe(no_mangle)]
pub extern "C" fn ipd_main() -> ! {
    let srv = server();
    // For ps: a program of the image has no argv[0] to name it.
    sys::call(SYS_NAME, sys::addr(b"ipd\0".as_ptr()), 0, 0, 0, 0);
    let net = must(sys::call(SYS_LOOKUP, sys::addr(b"net\0".as_ptr()), LOOKUP_WAIT, 0, 0, 0));
    if sys::more(0) != NET_PROTOCOL {
        sys::exit(E_INVAL); // a network server it would misread
    }
    srv.net = net;
    must(sys::call(SYS_CALL, net, NT_ADDRESS, 0, 0, 0));
    must(sys::call(SYS_CALL, net, NT_LISTEN, 0, 0, 0));
    must(sys::call(SYS_REGISTER, sys::addr(b"ip\0".as_ptr()), IP_PROTOCOL, 0, 0, 0));
    loop {
        srv.serve();
    }
}

impl Server {
    /// Take one call or notice and answer it.
    fn serve(&mut self) {
        let m = sys::receive();
        if m.from == FROM_KERNEL {
            self.notice(m.op, m.a[0]);
            return;
        }
        let answer = match m.op {
            IP_ADDRESS => [0, 0, 0, 0], // no address yet
            _ => [E_INVAL, 0, 0, 0],
        };
        sys::reply(m.from, answer);
    }

    /// A notice from the kernel, about process `pid`. Without the network
    /// server it can do nothing more.
    fn notice(&mut self, what: i64, pid: i64) {
        if what == NOTE_ENDED && pid == self.net {
            sys::exit(E_IO);
        }
    }
}
