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
//! notifies it (NOTE_SIGNAL) when a frame waits, and IO_READ then takes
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
    //! include/layout.s's numbers: each as the raw constant build.rs
    //! writes, and in its `word` and `index` views, which ipd uses.
    include!(concat!(env!("OUT_DIR"), "/layout.rs"));
}

use frame::{Frame, HDR, Mac, T_ARP, T_IP, TYPE};
use layout::index::{FRAME_MAX, NPROC};
use layout::word::*;
use trynum::{B32, Word};

/// The address, prefix length, gateway and name server until told
/// otherwise: 10.0.0.2/24, 10.0.0.1 and 10.0.0.3.
const ADDR: B32 = B32::from_u32(10 << 24 | 2);
const PREFIX: usize = 24;
const GATEWAY: B32 = B32::from_u32(10 << 24 | 1);
const NAMESERVER: B32 = B32::from_u32(10 << 24 | 3);

pub struct Server {
    pub net: Word,              // the network server
    pub mac: Mac,               // the interface's Ethernet address
    pub addr: B32,              // ours,
    pub prefix: usize,          // how much of it names the network, 0 to 32,
    pub gateway: B32,           // and the way off it (0 for none)
    pub dns: B32,               // the name server, for resolvers
    pub ident: B32,             // the next packet's identification, below 2^16
    pub arp: arp::Cache,        // what ARP has said
    pub ping: Option<ip::Ping>, // the ping under way
    pub udp: udp::Udp,          // the ports, and what waits on them
    pub tcp: tcp::Tcp,          // the connections, listeners and held calls
    pub ephem: B32,             // the port bind(0) or a connect tries next
    pub heap: Heap,             // where it ends
}

/// A time on the clock, which counts in 54 trits: `high` x 3^27 + `low`,
/// each a word. Times compare the high words first and the low only when
/// they are equal, as ip_rearm compared them.
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Time {
    pub high: Word,
    pub low: Word,
}

// Spelled out, each always inline: derived over words, the comparisons
// are calls at opt-level z, each moving both times through memory.
impl Ord for Time {
    #[inline(always)]
    fn cmp(&self, o: &Time) -> core::cmp::Ordering {
        match self.high.cmp(&o.high) {
            core::cmp::Ordering::Equal => self.low.cmp(&o.low),
            order => order,
        }
    }
}

impl PartialOrd for Time {
    #[inline(always)]
    fn partial_cmp(&self, o: &Time) -> Option<core::cmp::Ordering> {
        Some(self.cmp(o))
    }
    #[inline(always)]
    fn lt(&self, o: &Time) -> bool {
        self.high < o.high || (self.high == o.high && self.low < o.low)
    }
    #[inline(always)]
    fn le(&self, o: &Time) -> bool {
        !o.lt(self)
    }
    #[inline(always)]
    fn gt(&self, o: &Time) -> bool {
        o.lt(self)
    }
    #[inline(always)]
    fn ge(&self, o: &Time) -> bool {
        !self.lt(o)
    }
}

impl Time {
    pub fn now() -> Time {
        let (low, high) = sys::now();
        Time { high, low }
    }

    /// `ticks` from now (0 <= ticks, a word).
    pub fn later(ticks: Word) -> Time {
        let (low, high) = sys::later(ticks);
        Time { high, low }
    }
}

/// The earlier of two times, either of which may be none. Inlined, as a
/// call would copy each time through memory.
#[inline(always)]
pub fn earliest(a: Option<Time>, b: Option<Time>) -> Option<Time> {
    match (a, b) {
        (Some(a), Some(b)) => Some(if b < a { b } else { a }),
        _ => a.or(b),
    }
}

/// Processes, each with an entry in the per-process tables.
pub const NP: usize = NPROC;

/// A process number from the kernel, as a table index.
pub fn index(pid: Word) -> Option<usize> {
    pid.to_usize().filter(|&p| p < NP)
}

/// The heap: the first tryte past what it has taken, an address. The
/// kernel's break is in whole pages, so each thing taken goes on from the
/// last, not from the break.
pub struct Heap(usize);

impl Heap {
    /// From the break; the server cannot serve without a heap, and ends
    /// if the kernel gives none.
    fn new() -> Heap {
        match sys::brk(BRK_QUERY).to_usize() {
            Some(at) => Heap(at),
            None => sys::exit(E_NOMEM),
        }
    }

    /// Room for `n` of `T` at the heap's end, which grows to hold them;
    /// at startup, which ends the server if it cannot. The room is the
    /// caller's for good: the heap never gives it again, nor shrinks.
    fn grow<T>(&mut self, n: usize) -> *mut T {
        let at = self.0.next_multiple_of(core::mem::align_of::<T>());
        self.0 = at + n * core::mem::size_of::<T>();
        if sys::brk(sys::word(self.0)) < Word::ZERO {
            sys::exit(E_NOMEM);
        }
        at as *mut T
    }

    /// Room for `n` trytes from the start of a word, as the assembly
    /// server's windows were (the kernel's memcpy once took words only
    /// when both ends started one; its tmove does not care); None,
    /// taking nothing, if the heap cannot grow to hold them. Like grow's,
    /// the room is the caller's for good.
    pub fn words(&mut self, n: usize) -> Option<*mut u8> {
        // A word starts at 3k - 1: on to the next such tryte. The heap's
        // end is an address, so not negative, and its remainders are the
        // machine's rem on it.
        let at = self.0 + (3 - (self.0 + 1) % 3) % 3;
        let end = at + n;
        if sys::brk(sys::word(end)) < Word::ZERO {
            return None;
        }
        self.0 = end;
        Some(at as *mut u8)
    }

    /// A table of `N` entries, each `x`, written in its place.
    fn table<T: Copy, const N: usize>(&mut self, x: T) -> &'static mut [T; N] {
        let at = self.grow::<T>(N);
        for i in 0..N {
            // SAFETY: grow::<T>(N) gave room for N aligned T, mapped and
            // writable (brk succeeded, or it ended the server), and i < N.
            unsafe { at.add(i).write(x) };
        }
        // SAFETY: all N entries were written above; the room is grow's,
        // the caller's for good and no one else's, so the reference made
        // here is the only one and may be 'static.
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
    let (ports, limits, calls) = (heap.table(frame::ZERO), heap.table(0), heap.table(None));
    // The first connection's buffers now, so that one connection always
    // opens, though others may take the memory later (tcp::alloc).
    let Some(first) = frame::Ring::take(&mut heap) else { sys::exit(E_NOMEM) };
    let tcp = tcp::Tcp::new(ports, limits, calls, tcbs, first);
    let new = Server {
        net: E_NOPROC,
        mac: Mac::NONE,
        addr: ADDR,
        prefix: PREFIX,
        gateway: GATEWAY,
        dns: NAMESERVER,
        ident: frame::ZERO,
        arp: arp::Cache::new(),
        ping: None,
        udp: udp::Udp::new(procs),
        tcp,
        ephem: udp::EPHEMERAL,
        heap,
    };
    // SAFETY: grow::<Server>(1) gave room for one aligned Server, mapped,
    // writable and the caller's for good; it is written here before the
    // reference is made, which is then the only one, and may be 'static.
    unsafe {
        srv.write(new);
        &mut *srv
    }
}

/// `r`, unless it is an error: then the server cannot serve, and ends
/// with it. A call cut short (E_INTR) never reaches here: trysys's entry
/// makes it again, so `r` is a real failure.
fn must(r: Word) -> Word {
    if r < Word::ZERO {
        sys::exit(r);
    }
    r
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    trysys::abort()
}

/// Start here (servers/ipd/ipd.s): find the network server, waiting for it
/// to start, learn its address and listen on its descriptor (NET_FD,
/// inherited from init: the only one it gives out), make the windows the
/// frames pass through (frame.rs), then register, then answer calls for
/// ever. A second IP server finds the name taken, and leaves with why.
#[unsafe(no_mangle)]
pub extern "C" fn ipd_main() -> ! {
    let srv = server();
    // For ps: a program of the image has no argv[0] to name it.
    sys::call(SYS_NAME, &[sys::addr(b"ipd\0".as_ptr())]);
    let net = must(sys::call(SYS_LOOKUP, &[sys::addr(b"net\0".as_ptr()), LOOKUP_WAIT]));
    if sys::more(0) != NET_PROTOCOL {
        sys::exit(E_INVAL); // a network server it would misread
    }
    srv.net = net;
    must(sys::call(SYS_CALL, &[net, NT_ADDRESS]));
    // Two halves of 24 bits, taken modulo 2^32 as the server always took
    // them: put_n writes the low 24 of each.
    let (hi, lo) = (sys::more(0), sys::more(1));
    srv.mac = Mac { hi: B32::wrapping_from_word(hi), lo: B32::wrapping_from_word(lo) };
    // Frames, and word of them, come through NET_FD, inherited from init.
    must(sys::call(SYS_IOCALL, &[NET_FD, IO_LISTEN]));
    // frame.rs's accesses are sound because nothing touches a frame
    // before these are made: they are, or the server has ended.
    must(sys::window(Word::ZERO)); // the frame sent,
    must(sys::window(Word::ONE)); // the one received,
    must(sys::window(Word::new(2))); // and the datagrams kept
    must(sys::call(SYS_REGISTER, &[sys::addr(b"ip\0".as_ptr()), IP_PROTOCOL]));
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
                let (prefix, gateway) = (sys::word(self.prefix), Word::from(self.gateway));
                let answer = [Word::ZERO, Word::from(self.addr), prefix, gateway];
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
        sys::reply(m.from, [r, Word::ZERO, Word::ZERO, Word::ZERO]);
    }

    /// IP_CONFIG: config(address `a[0]`, prefix length `a[1]`, gateway
    /// `a[2]` or 0). Each is checked as it comes from the client, a word:
    /// an address or gateway of 32 bits, an address not 0, a prefix 0 to
    /// 32.
    fn config(&mut self, a: [Word; 3]) -> Word {
        let [addr, prefix, gateway] = a;
        let (Some(addr), Some(prefix), Some(gateway)) =
            (B32::from_word(addr), prefix.to_usize(), B32::from_word(gateway))
        else {
            return E_INVAL;
        };
        if addr == frame::ZERO || prefix > 32 {
            return E_INVAL;
        }
        self.addr = addr;
        self.prefix = prefix;
        self.gateway = gateway;
        Word::ZERO
    }

    /// IP_NAMESERVER: nameserver(address `a`): the one it was, and with an
    /// address it is that now (NS_KEEP, below 0, keeps it). An address
    /// past 32 bits is E_INVAL.
    fn nameserver(&mut self, a: Word) -> Word {
        let was = Word::from(self.dns);
        if a < Word::ZERO {
            return was;
        }
        match B32::from_word(a) {
            Some(dns) => self.dns = dns,
            None => return E_INVAL,
        }
        was
    }

    /// A notice from the kernel, about process `pid` (for NOTE_CLOSED, the
    /// handle no descriptor names now). Without the network server it can
    /// do nothing more; what another process held goes with it.
    fn notice(&mut self, what: Word, pid: Word) {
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
        // A failure is negative, and no B32 holds it.
        let n = frame::receive().to_usize();
        let Some(len) = n.filter(|&n| n >= HDR && n <= FRAME_MAX) else { return };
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
            None => sys::alarm(NO_ALARM, Word::ZERO),
        };
    }
}
