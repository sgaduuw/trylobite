// The IP server: the layer of the network stack above the network
// server, speaking ARP, ICMP, UDP and TCP over IPv4 for the calls of
// IP_PROTOCOL (include/layout.s), built as a section of the kernel image
// (tools/server.py). Its entry is ipd_main, which servers/ipd/ipd.s
// calls. It is the Rust server in Tryst, behaviour for behaviour (#385),
// as that was the assembly server's (#189; "the assembly server" in
// these comments is that one, in the history): ARP, IPv4, ICMP echo, UDP
// and TCP (arp.tst, ip.tst, udp.tst, tcp.tst and held.tst), over the
// frames of frame.tst. It answers IP_PING, IP_ADDRESS, IP_CONFIG,
// IP_NAMESERVER, IP_BIND, IP_SEND, IP_RECEIVE, IP_CONNECT, IP_LISTEN and
// IP_ACCEPT, and IO_READ, IO_WRITE, IO_SHUTDOWN and IO_TIMEOUT on a
// connection's descriptor, and any other call with E_INVAL. Its address
// is 10.0.0.2/24 with gateway 10.0.0.1 until IP_CONFIG says otherwise. It
// keeps the name server's address for resolvers (IP_NAMESERVER, 10.0.0.3
// until set) but asks it nothing.
//
// Like every server it waits only in its own receive. The network server
// notifies it (NOTE_SIGNAL) when a frame waits, and IO_READ then takes
// the frame at once; a ping's time limit is its alarm (SYS_ALARM), which
// comes as NOTE_ALARM, set for the earliest of everything that waits for
// a time (`Server::rearm`), as are a UDP receive's, a send's waiting for
// ARP, each connection's and each time-limited call held on one. What
// waits for ARP is looked at again before each receive, and what
// connections can move.
//
// Its state is one `Server`, in its heap rather than its image, as the
// file server's is (tryst/fsd), and after it the first connection's
// buffers. The Rust's record held its tables of NPROC entries (UDP's and
// TCP's) and its connections through `&'static mut`s into the heap; a
// Tryst value cannot hold a reference, so they are arrays inside the
// record, which is reached through the one raw pointer server() makes.
// The heap grows after startup only for another connection's buffers
// (tcp.tst).

mod arp;
mod frame;
mod heap;
mod held;
mod ip;
mod sys;
mod tcp;
mod time;
mod tx;
mod udp;

use frame::Frame;
use frame::HDR;
use frame::Mac;
use frame::Ring;
use frame::TYPE;
use frame::T_ARP;
use frame::T_IP;
use heap::Heap;
use layout::E_INVAL;
use layout::E_IO;
use layout::E_NOMEM;
use layout::E_NOPROC;
use layout::E_TIMEDOUT;
use layout::FRAME_MAX;
use layout::FROM_KERNEL;
use layout::IP_SENDER_STACK;
use layout::IO_READ;
use layout::IO_SHUTDOWN;
use layout::IO_TIMEOUT;
use layout::IO_WRITE;
use layout::IP_ACCEPT;
use layout::IP_ADDRESS;
use layout::IP_BIND;
use layout::IP_CONFIG;
use layout::IP_CONNECT;
use layout::IP_LISTEN;
use layout::IP_NAMESERVER;
use layout::IP_PING;
use layout::IP_PROTOCOL;
use layout::IP_RECEIVE;
use layout::IP_SEND;
use layout::LOOKUP_WAIT;
use layout::NET_PROTOCOL;
use layout::NOTE_ALARM;
use layout::NOTE_CLOSED;
use layout::NOTE_ENDED;
use layout::NOTE_SIGNAL;
use layout::NO_ALARM;
use layout::NPROC;
use layout::NT_ADDRESS;
use layout::NWIN;
use octets::u32::U32;
use time::earliest;

// The address, prefix length, gateway and name server until told
// otherwise: 10.0.0.2/24, 10.0.0.1 and 10.0.0.3.
const ADDR: Word = 167772162;
const PREFIX: Word = 24;
const GATEWAY: Word = 167772161;
const NAMESERVER: Word = 167772163;

pub struct Server {
    pub net: Word,           // the network server
    pub mac: Mac,            // the interface's Ethernet address
    pub addr: U32,           // ours,
    pub prefix: Word,        // how much of it names the network, 0 to 32,
    pub gateway: U32,        // and the way off it (0 for none)
    pub dns: U32,            // the name server, for resolvers
    pub ident: U32,          // the next packet's identification, below 2^16
    pub arp: arp::arp_cache::Table, // what ARP has said
    pub ping: Option[ip::Ping], // the ping under way
    pub udp: udp::ports::Ports[Time], // the ports, and what waits on them
    pub tcp: tcp::Tcp,       // the connections, listeners and held calls
    pub ephem: U32,          // the port bind(0) or a connect tries next
    pub tx: *mut tx::Tx,     // the send ring's record, shared with the sender
    pub heap: Heap,          // where it ends
}


// A time on the clock, which counts in 54 trits: `high` x 3^27 + `low`,
// each a word. Times compare the high words first and the low only when
// they are equal, as ip_rearm compared them: the derived order, field by
// field in the order they are declared.
#[derive(Copy, Clone, Eq, Ord)]
pub struct Time {
    pub high: Word,
    pub low: Word,
}

impl Time {
    pub fn now() -> Time {
        let (low, high) = sys::now();
        Time { high: high, low: low }
    }

    // `ticks` from now (0 <= ticks).
    pub fn later(ticks: Word) -> Time {
        let (low, high) = sys::later(ticks);
        Time { high: high, low: low }
    }
}

// A process number from the kernel, as an index into the per-process
// tables, which have NPROC entries.
pub fn index(pid: Word) -> Option[Word] {
    if pid >= 0 && pid < NPROC { Some(pid) } else { None }
}

// End with `code`: the server cannot serve. Gives any type, for a value a
// failure leaves none of; exit does not come back.
fn gone[T](code: Word) -> T {
    trysrv::exit(code);
    panic("ipd: exit came back")
}

// The server's state, in its heap, made new: the `Server`, then the first
// connection's buffers. brk gives zeroed pages, but a Tryst `false` is not
// zero (abi.md 1.1), so every field is written here before the record is
// used, the tables in place by their own modules' init.
fn server() -> *mut Server {
    let mut heap = Heap::new();
    // SAFETY: size reads nothing; it is the record's stride, a constant.
    let size = unsafe { builtin::size(0 as *const Server) };
    let p = heap.record(size) as *mut Server;
    // SAFETY: as size's above.
    let ring = tx::init(heap.record(unsafe { builtin::size(0 as *const tx::Tx) }));
    // The first connection's buffers now, so that one connection always
    // opens, though others may take the memory later (tcp::alloc).
    let first = match Ring::take(inout heap) {
        Some(r) => r,
        None => gone(E_NOMEM),
    };
    // SAFETY: record gave a Server's room, mapped, writable and aligned,
    // for the rest of the server's life and nothing else's; the server has
    // one thread and calls this once, so nothing else reaches it. Each
    // field is written before any is read.
    unsafe {
        (*p).net = E_NOPROC;
        (*p).mac = Mac::none();
        (*p).addr = U32::wrap(ADDR);
        (*p).prefix = PREFIX;
        (*p).gateway = U32::wrap(GATEWAY);
        (*p).dns = U32::wrap(NAMESERVER);
        (*p).ident = frame::field(0);
        (*p).arp = arp::arp_cache::Table::new();
        (*p).ping = None;
        udp::init(inout (*p).udp);
        (*p).tcp.init(first);
        (*p).ephem = U32::wrap(udp::ports::EPHEMERAL);
        (*p).tx = ring;
        (*p).heap = heap;
    }
    p
}

// `r`, unless it is an error: then the server cannot serve, and ends with
// it. The server catches no signals, so `r` is a real failure.
fn must(r: Word) -> Word {
    if r < 0 {
        trysrv::exit(r);
    }
    r
}

// Start here (servers/ipd/ipd.s): find the network server, waiting
// for it to start, learn its address and listen on its descriptor (NET_FD,
// inherited from init: the only one it gives out), make the windows the
// frames pass through (frame.tst), then register, then answer calls for
// ever. A second IP server finds the name taken, and leaves with why.
pub fn ipd_main() {
    let srv = server();
    trysrv::set_name("ipd\0"); // for ps: a program of the image has no argv[0]
    let (net, protocol) = sys::lookup("net\0", LOOKUP_WAIT);
    must(net);
    if protocol != NET_PROTOCOL {
        trysrv::exit(E_INVAL); // a network server it would misread
    }
    // SAFETY: srv is the server's record, which server() made and nothing
    // else reaches; so for each unsafe block below.
    unsafe { (*srv).net = net };
    let (answer, hi, lo) = sys::call(net, NT_ADDRESS);
    must(answer);
    // Two halves of 24 bits, taken modulo 2^32 as the server always took
    // them: put_n writes the low 24 of each.
    // SAFETY: as above.
    unsafe { (*srv).mac = Mac { hi: U32::wrap(hi), lo: U32::wrap(lo) } };
    // Frames, and word of them, come through NET_FD, inherited from init.
    must(sys::listen());
    // frame.tst's accesses are sound because nothing touches a frame
    // before these are made: they are, or the server has ended.
    must(sys::window(0)); // the frame sent,
    must(sys::window(1)); // the one received,
    must(sys::window(2)); // and the datagrams kept,
    for k in 0..tx::SLOTS {
        must(sys::window(3 + k)); // and the send ring's slots (tx.tst)
    }
    // The sender thread, which puts the ring's frames on the wire. It
    // touches only the ring (tx.tst), so the Server record stays this
    // thread's alone, as every unsafe block here assumes.
    // SAFETY: as above.
    let stack = match unsafe { (*srv).heap.words(IP_SENDER_STACK) } {
        Some(at) => at,
        None => gone(E_NOMEM),
    };
    // The stack runs down from the centre of the word past its room, as
    // the first thread's does from V_USER's.
    // SAFETY: the stack's room is the sender's alone, mapped and
    // word-aligned, and the ring's record lives for ever.
    let tid = must(unsafe { sys::ip_thread((*srv).tx as Word, stack + IP_SENDER_STACK + 1) });
    // SAFETY: as above.
    tx::started(unsafe { (*srv).tx }, tid);
    must(trysrv::register_as("ip\0", IP_PROTOCOL));
    loop {
        // SAFETY: as above.
        unsafe { (*srv).serve() };
    }
}

// Where the sender thread starts (ipd.s's ip_thread), with the ring's
// record: it puts the ring's frames on the wire for ever (tx.tst).
pub fn sender(ring: Word) {
    tx::send(ring as *mut tx::Tx);
}

impl Server {
    // Take one call or notice and answer it, or hold it.
    fn serve(inout self) {
        tcp::serve(inout self); // what connections can move
        udp::ready(inout self); // a send that ARP has answered for
        ip::ready(inout self); // and a ping
        let m = sys::receive();
        if m.who == FROM_KERNEL {
            self.notice(m.op, m.a[0]);
            return;
        }
        let op = m.op;
        // Tried in the Rust's order. A constant cannot be a pattern (a
        // name in one binds), so the operations are compared in turn.
        let r = if op == IP_PING {
            match ip::ping(inout self, m.who, m.a) {
                Some(r) => r,
                None => return, // under way
            }
        } else if op == IP_ADDRESS {
            let answer = [0, self.addr.word(), self.prefix, self.gateway.word()];
            sys::reply(m.who, answer);
            return;
        } else if op == IP_CONFIG {
            self.config(m.a)
        } else if op == IP_NAMESERVER {
            self.nameserver(m.a[0])
        } else if op == IP_BIND {
            udp::bind(inout self, m.who, m.a[0])
        } else if op == IP_SEND {
            match udp::send(inout self, m.who, m.a) {
                Some(r) => r,
                None => return, // waiting for ARP
            }
        } else if op == IP_RECEIVE {
            match udp::receive(inout self, m.who, m.a) {
                Some(r) => r,
                None => return, // waiting for a datagram
            }
        } else if op == IP_CONNECT {
            match tcp::connect(inout self, m.who, m.a) {
                Some(r) => r,
                None => return, // until it is open, or fails
            }
        } else if op == IP_LISTEN {
            tcp::listen(inout self, m.who, m.a[0], m.a[1])
        } else if op == IP_ACCEPT {
            match tcp::accept(inout self, m.who) {
                Some(r) => r,
                None => return, // held
            }
        } else if op == IO_READ || op == IO_WRITE || op == IO_SHUTDOWN || op == IO_TIMEOUT {
            match tcp::io(inout self, m.who, op, m.a) {
                Some(r) => r,
                None => return, // held
            }
        } else {
            E_INVAL
        };
        sys::reply(m.who, [r, 0, 0, 0]);
    }

    // IP_CONFIG: config(address `a[0]`, prefix length `a[1]`, gateway
    // `a[2]` or 0). Each is checked as it comes from the client, a word:
    // an address or gateway of 32 bits, an address not 0, a prefix 0 to 32.
    fn config(inout self, a: [Word; 3]) -> Word {
        let addr = U32::new(a[0]);
        let gateway = U32::new(a[2]);
        let prefix = a[1];
        if addr.is_none() || gateway.is_none() || prefix < 0 || prefix > 32 {
            return E_INVAL;
        }
        if a[0] == 0 {
            return E_INVAL;
        }
        self.addr = addr.unwrap();
        self.prefix = prefix;
        self.gateway = gateway.unwrap();
        0
    }

    // IP_NAMESERVER: nameserver(address `a`): the one it was, and with an
    // address it is that now (NS_KEEP, below 0, keeps it). An address past
    // 32 bits is E_INVAL.
    fn nameserver(inout self, a: Word) -> Word {
        let was = self.dns.word();
        if a < 0 {
            return was;
        }
        match U32::new(a) {
            Some(dns) => self.dns = dns,
            None => return E_INVAL,
        }
        was
    }

    // A notice from the kernel, about process `pid` (for NOTE_CLOSED, the
    // handle no descriptor names now). Without the network server it can
    // do nothing more; what another process held goes with it. Any other
    // notice is not for the IP server.
    fn notice(inout self, what: Word, pid: Word) {
        if what == NOTE_SIGNAL {
            if pid == self.net {
                self.frame();
            }
        } else if what == NOTE_ALARM {
            self.alarm();
        } else if what == NOTE_CLOSED {
            tcp::closed(inout self, pid);
        } else if what == NOTE_ENDED {
            if pid == self.net {
                trysrv::exit(E_IO);
            }
            udp::ended(inout self, pid);
            tcp::ended(inout self, pid);
            if self.ping.is_some_and(fn(p) p.pid == pid) {
                ip::forget(inout self); // nobody to answer
            } else {
                self.rearm();
            }
        }
    }

    // The time has come for something: fail each receive, send, ping or
    // time-limited connection call whose time is up, and send again what a
    // connection has waited too long to see acknowledged.
    fn alarm(inout self) {
        udp::expire(inout self, Time::now());
        tcp::timers(inout self);
        let now = Time::now(); // read again, after the connections' work
        udp::expire_send(inout self, now);
        if self.ping.is_some_and(fn(p) p.dead <= now) {
            ip::done(inout self, E_TIMEDOUT);
        } else {
            self.rearm();
        }
    }

    // The network server has a frame for us: take it, and see what it is.
    // A failure is negative, below HDR.
    fn frame(inout self) {
        let len = frame::receive();
        if len < HDR || len > FRAME_MAX {
            return;
        }
        let kind = Frame::recv().get_n(TYPE, 2).word();
        if kind == T_ARP {
            arp::input(inout self, len);
        } else if kind == T_IP {
            ip::input(inout self, len);
        }
    }

    // Set the alarm for the earliest time anything waits for: the ping's
    // time limit, a send's ARP wait, each receive's time limit, each
    // connection's, each held call's on one; cancel it if nothing waits
    // for a time.
    pub fn rearm(inout self) {
        let first = earliest(self.ping.map(fn(p) p.dead), self.udp.earliest());
        let first = earliest(first, self.tcp.earliest());
        match first {
            Some(t) => sys::alarm(t.low, t.high),
            None => sys::alarm(NO_ALARM, 0),
        };
    }
}
