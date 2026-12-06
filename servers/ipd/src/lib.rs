//! The IP server: the layer of the network stack above the network
//! server, speaking ARP, ICMP, UDP and TCP over IPv4 for the calls of
//! IP_PROTOCOL (include/layout.s). It was ported from a server in
//! assembly, behaviour for behaviour (#189; "the assembly server" in
//! these comments is that one, in the history): ARP, IPv4, ICMP echo, UDP
//! and TCP (arp.rs, ip.rs, udp.rs, tcp.rs and held.rs), over the frames
//! of frame.rs. It answers IP_PING, IP_ADDRESS, IP_CONFIG, IP_NAMESERVER,
//! IP_BIND, IP_SEND, IP_RECEIVE, IP_CONNECT, IP_LISTEN and IP_ACCEPT, and
//! IO_READ, IO_WRITE, IO_SHUTDOWN and IO_TIMEOUT on a connection's
//! descriptor, and any other call with E_INVAL. Its address is
//! 10.0.0.2/24 with gateway 10.0.0.1 until IP_CONFIG says otherwise. It keeps the name server's
//! address for resolvers (IP_NAMESERVER, 10.0.0.3 until set) but asks it
//! nothing.
//!
//! Like every server it waits only in its own receive. The network server
//! notifies it (NOTE_SIGNAL) when a frame waits, and NT_RECEIVE then takes
//! the frame at once; a ping's time limit is its alarm (SYS_ALARM), which
//! comes as NOTE_ALARM, set for the earliest of everything that waits for
//! a time (`Server::rearm`), as are a UDP receive's, a send's waiting
//! for ARP, each connection's and each time-limited call held on one.
//! What waits for ARP is looked at again before each receive, and what
//! connections can move.
//!
//! Its state is one `Server`, in its heap rather than its image, as the
//! file server's is (servers/fsd), and after it the tables of NPROC
//! entries, UDP's and TCP's, the connections and the first one's
//! buffers. The heap grows after startup only for another connection's
//! buffers (tcp.rs).

#![no_std]

mod arp;
mod frame;
mod held;
mod ip;
mod sys;
mod tcp;
mod udp;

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
    pub udp: udp::Udp,          // the ports, and what waits on them
    pub tcp: tcp::Tcp,          // the connections, listeners and held calls
    pub ephem: u32,             // the port bind(0) or a connect tries next
    pub heap: Heap,             // where it ends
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

/// The earlier of two times, either of which may be none. Inlined, as a
/// call would copy each time through memory.
#[inline(always)]
pub fn earliest(a: Option<Time>, b: Option<Time>) -> Option<Time> {
    match (a, b) {
        (Some(a), Some(b)) => Some(a.min(b)),
        _ => a.or(b),
    }
}

/// Processes, each with an entry in the per-process tables.
pub const NP: usize = NPROC as usize;

/// A process number from the kernel, as a table index.
pub fn index(pid: i64) -> Option<usize> {
    usize::try_from(pid).ok().filter(|&p| p < NP)
}

/// The heap: the first tryte past what it has taken. The kernel's break
/// is in whole pages, so each thing taken goes on from the last, not from
/// the break.
pub struct Heap(i64);

impl Heap {
    fn new() -> Heap {
        Heap(sys::brk(BRK_QUERY))
    }

    /// Room for `n` of `T` at the heap's end, which grows to hold them;
    /// at startup, which ends the server if it cannot.
    fn grow<T>(&mut self, n: usize) -> *mut T {
        let align = core::mem::align_of::<T>() as i64;
        let at = (self.0 + align - 1) & -align;
        self.0 = at + (n * core::mem::size_of::<T>()) as i64;
        if sys::brk(self.0) < 0 {
            sys::exit(E_NOMEM);
        }
        at as usize as *mut T
    }

    /// Room for `n` trytes from the start of a word, as the assembly
    /// server's windows were (the kernel's memcpy once took words only
    /// when both ends started one; its tmove does not care); None,
    /// taking nothing, if the heap cannot grow to hold them.
    pub fn words(&mut self, n: usize) -> Option<*mut u8> {
        let at = self.0 + (-(self.0 + 1)).rem_euclid(3); // a word starts at 3k - 1
        let end = at + n as i64;
        if sys::brk(end) < 0 {
            return None;
        }
        self.0 = end;
        Some(at as usize as *mut u8)
    }

    /// A table of `N` entries, each `x`, written in its place.
    fn table<T: Copy, const N: usize>(&mut self, x: T) -> &'static mut [T; N] {
        let at = self.grow::<T>(N);
        for i in 0..N {
            unsafe { at.add(i).write(x) };
        }
        unsafe { &mut *at.cast::<[T; N]>() }
    }
}

/// The server's state, in its heap, made new: the `Server`, then UDP's
/// table, TCP's, the connections and their buffers, each entry written
/// in its place.
fn server() -> &'static mut Server {
    let mut heap = Heap::new();
    let srv = heap.grow::<Server>(1);
    let procs = heap.table(udp::Proc::NONE);
    let tcbs = heap.table(tcp::Tcb::FREE);
    let (ports, limits, calls) = (heap.table(0), heap.table(0), heap.table(None));
    // The first connection's buffers now, so that one connection always
    // opens, though others may take the memory later (tcp::alloc).
    let Some(first) = tcp::take_buffers(&mut heap) else { sys::exit(E_NOMEM) };
    let tcp = tcp::Tcp::new(ports, limits, calls, tcbs, first);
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
        udp: udp::Udp::new(procs),
        tcp,
        ephem: udp::EPHEMERAL,
        heap,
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

/// Start here (servers/ipd/ipd.s): find the network server, waiting for it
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
    must(sys::window(1)); // the one received,
    must(sys::window(2)); // and the datagrams kept
    must(sys::call(SYS_REGISTER, sys::addr(b"ip\0".as_ptr()), IP_PROTOCOL, 0, 0, 0));
    loop {
        srv.serve();
    }
}

impl Server {
    /// Take one call or notice and answer it, or hold it.
    fn serve(&mut self) {
        tcp::serve(self); // what connections can move
        udp::ready(self); // a send that ARP has answered for
        ip::ready(self); // and a ping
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
            IP_BIND => udp::bind(self, m.from, m.a[0]),
            IP_SEND => match udp::send(self, m.from, m.a) {
                Some(r) => r,
                None => return, // waiting for ARP
            },
            IP_RECEIVE => match udp::receive(self, m.from, m.a) {
                Some(r) => r,
                None => return, // waiting for a datagram
            },
            IP_CONNECT => match tcp::connect(self, m.from, m.a) {
                Some(r) => r,
                None => return, // until it is open, or fails
            },
            IP_LISTEN => tcp::listen(self, m.from, m.a[0], m.a[1]),
            IP_ACCEPT => match tcp::accept(self, m.from) {
                Some(r) => r,
                None => return, // held
            },
            IO_READ | IO_WRITE | IO_SHUTDOWN | IO_TIMEOUT => {
                match tcp::io(self, m.from, m.op, m.a) {
                    Some(r) => r,
                    None => return, // held
                }
            }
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

    /// A notice from the kernel, about process `pid` (for NOTE_CLOSED, the
    /// handle no descriptor names now). Without the network server it can
    /// do nothing more; what another process held goes with it.
    fn notice(&mut self, what: i64, pid: i64) {
        match what {
            NOTE_SIGNAL if pid == self.net => self.frame(),
            NOTE_ALARM => self.alarm(),
            NOTE_CLOSED => tcp::closed(self, pid),
            NOTE_ENDED if pid == self.net => sys::exit(E_IO),
            NOTE_ENDED => {
                udp::ended(self, pid);
                tcp::ended(self, pid);
                match self.ping {
                    Some(p) if p.pid == pid => ip::forget(self), // nobody to answer
                    _ => self.rearm(),
                }
            }
            _ => {}
        }
    }

    /// The time has come for something: fail each receive, send, ping or
    /// time-limited connection call whose time is up, and send again what
    /// a connection has waited too long to see acknowledged.
    fn alarm(&mut self) {
        udp::expire(self, Time::now());
        tcp::timers(self);
        let now = Time::now(); // read again, after the connections' work
        udp::expire_send(self, now);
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

    /// Set the alarm for the earliest time anything waits for: the ping's
    /// time limit, a send's ARP wait, each receive's time limit, each
    /// connection's, each held call's on one; cancel it if nothing waits
    /// for a time.
    pub fn rearm(&mut self) {
        let first = earliest(self.ping.map(|p| p.dead), self.udp.earliest());
        let first = earliest(first, self.tcp.earliest());
        match first {
            Some(t) => sys::alarm(t.low, t.high),
            None => sys::alarm(NO_ALARM, 0),
        };
    }
}
