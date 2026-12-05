//! The IP server: the layer of the network stack above the network
//! server, speaking ARP, ICMP, UDP and TCP over IPv4 for the calls of
//! IP_PROTOCOL (include/layout.s). It is ported from user/ipd.s, which
//! serves meanwhile, behaviour for behaviour; so far it has ARP, IPv4 and
//! ICMP echo (arp.rs, ip.rs), over the frames of frame.rs, and answers
//! IP_PING, IP_ADDRESS, IP_CONFIG and IP_NAMESERVER, and any other call
//! with E_INVAL. Its address is 10.0.0.2/24 with gateway 10.0.0.1 until
//! IP_CONFIG says otherwise. It keeps the name server's address for
//! resolvers (IP_NAMESERVER, 10.0.0.3 until set) but asks it nothing.
//!
//! Like every server it waits only in its own receive. The network server
//! notifies it (NOTE_SIGNAL) when a frame waits, and NT_RECEIVE then takes
//! the frame at once; a ping's time limit is its alarm (SYS_ALARM), which
//! comes as NOTE_ALARM, set for the earliest of everything that waits for
//! a time (`Server::rearm`). What waits for ARP is looked at again before
//! each receive.
//!
//! Its state is one `Server`, in its heap rather than its image, as the
//! file server's is (user/rust/fsd).

#![no_std]

#[expect(dead_code, reason = "the calls the protocols will make as they move here")]
mod sys;

mod arp;
mod frame;
mod ip;

pub mod layout {
    //! include/layout.s's numbers, every one an i64.
    include!(concat!(env!("OUT_DIR"), "/layout.rs"));
}

use frame::{Frame, HDR, Mac, T_ARP, T_IP, TYPE};
use layout::*;

/// The address, prefix length, gateway and name server until told
/// otherwise: 10.0.0.2/24, 10.0.0.1 and 10.0.0.3.
const ADDR: u32 = 10 << 24 | 2;
const PREFIX: u32 = 24;
const GATEWAY: u32 = 10 << 24 | 1;
const NAMESERVER: u32 = 10 << 24 | 3;

pub struct Server {
    pub net: i64,               // the network server
    pub mac: Mac,               // the interface's Ethernet address
    pub addr: u32,              // ours,
    pub prefix: u32,            // how much of it names the network,
    pub gateway: u32,           // and the way off it (0 for none)
    pub dns: u32,               // the name server, for resolvers
    pub ident: u32,             // the next packet's identification
    pub arp: arp::Cache,        // what ARP has said
    pub ping: Option<ip::Ping>, // the ping under way
}

/// A time on the clock, which counts in 54 trits: `high` x 3^27 + `low`,
/// each a word. The fields are in that order so that the derived
/// comparison, the high words first and the low only when they are equal,
/// orders times as ip_rearm compares them.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct Time {
    pub high: i64,
    pub low: i64,
}

impl Time {
    pub fn now() -> Time {
        let (low, high) = sys::now();
        Time { high, low }
    }

    /// `ticks` from now (0 <= ticks, a word).
    pub fn later(ticks: i64) -> Time {
        let (low, high) = sys::later(ticks);
        Time { high, low }
    }
}

/// The server's state, in its heap, made new.
fn server() -> &'static mut Server {
    let start = sys::brk(BRK_QUERY); // the heap's start
    let at = (start + 7) & !7; // as Rust aligns an i64
    let end = at + core::mem::size_of::<Server>() as i64;
    if sys::brk(end) < 0 {
        sys::exit(E_NOMEM);
    }
    let srv = at as usize as *mut Server;
    let new = Server {
        net: E_NOPROC,
        mac: Mac::NONE,
        addr: ADDR,
        prefix: PREFIX,
        gateway: GATEWAY,
        dns: NAMESERVER,
        ident: 0,
        arp: arp::Cache::new(),
        ping: None,
    };
    unsafe {
        srv.write(new);
        &mut *srv
    }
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
/// to start, learn its address and listen to it, make the windows the
/// frames pass through (frame.rs), then register, then answer calls for
/// ever. A second IP server finds the name taken, and leaves with why.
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
    srv.mac = Mac { hi: sys::more(0) as u32, lo: sys::more(1) as u32 };
    must(sys::call(SYS_CALL, net, NT_LISTEN, 0, 0, 0));
    must(sys::window(0)); // the frame sent,
    must(sys::window(1)); // and the one received
    must(sys::call(SYS_REGISTER, sys::addr(b"ip\0".as_ptr()), IP_PROTOCOL, 0, 0, 0));
    loop {
        srv.serve();
    }
}

impl Server {
    /// Take one call or notice and answer it, or hold it.
    fn serve(&mut self) {
        ip::ready(self); // a ping that ARP has answered for
        let m = sys::receive();
        if m.from == FROM_KERNEL {
            self.notice(m.op, m.a[0]);
            return;
        }
        let r = match m.op {
            IP_PING => match ip::ping(self, m.from, m.a) {
                Some(r) => r,
                None => return, // under way
            },
            IP_ADDRESS => {
                let answer = [0, self.addr as i64, self.prefix as i64, self.gateway as i64];
                sys::reply(m.from, answer);
                return;
            }
            IP_CONFIG => self.config(m.a),
            IP_NAMESERVER => self.nameserver(m.a[0]),
            _ => E_INVAL,
        };
        sys::reply(m.from, [r, 0, 0, 0]);
    }

    /// IP_CONFIG: config(address `a[0]`, prefix length `a[1]`, gateway
    /// `a[2]` or 0).
    fn config(&mut self, a: [i64; 3]) -> i64 {
        let [addr, prefix, gateway] = a;
        if addr <= 0 || addr >= ip::LIMIT || !(0..=32).contains(&prefix) {
            return E_INVAL;
        }
        if !(0..ip::LIMIT).contains(&gateway) {
            return E_INVAL;
        }
        self.addr = addr as u32;
        self.prefix = prefix as u32;
        self.gateway = gateway as u32;
        0
    }

    /// IP_NAMESERVER: nameserver(address `a`): the one it was, and with an
    /// address it is that now (NS_KEEP, below 0, keeps it).
    fn nameserver(&mut self, a: i64) -> i64 {
        if a >= ip::LIMIT {
            return E_INVAL;
        }
        let was = self.dns as i64;
        if a >= 0 {
            self.dns = a as u32;
        }
        was
    }

    /// A notice from the kernel, about process `pid`. Without the network
    /// server it can do nothing more; what another process held goes with
    /// it.
    fn notice(&mut self, what: i64, pid: i64) {
        match what {
            NOTE_SIGNAL if pid == self.net => self.frame(),
            NOTE_ALARM => self.alarm(),
            NOTE_ENDED if pid == self.net => sys::exit(E_IO),
            NOTE_ENDED => match self.ping {
                Some(p) if p.pid == pid => ip::forget(self), // nobody to answer
                _ => self.rearm(),
            },
            _ => {}
        }
    }

    /// The time has come for something: fail the ping if its time is up.
    fn alarm(&mut self) {
        let now = Time::now();
        match self.ping {
            Some(p) if p.dead <= now => ip::done(self, E_TIMEDOUT),
            _ => self.rearm(),
        }
    }

    /// The network server has a frame for us: take it, and see what it is.
    fn frame(&mut self) {
        let n = frame::receive(self.net);
        if n < HDR as i64 || n > FRAME_MAX {
            return; // a failure is negative
        }
        let len = n as usize;
        match Frame::RECV.get_n(TYPE, 2) {
            T_ARP => arp::input(self, len),
            T_IP => ip::input(self, len),
            _ => {}
        }
    }

    /// Set the alarm for the earliest time anything waits for, the ping's
    /// time limit; cancel it if nothing waits for a time.
    pub fn rearm(&mut self) {
        let first = self.ping.map(|p| p.dead);
        match first {
            Some(t) => sys::alarm(t.low, t.high),
            None => sys::alarm(NO_ALARM, 0),
        };
    }
}
