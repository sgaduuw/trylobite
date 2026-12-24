// TCP: a stub until servers/ipd/src/tcp.rs is ported. It declares what
// lib.tst and frame.tst take of it, so that the section builds, and
// nothing more; each body panics, or is as small as the server's start
// needs.
//
// The port provides, from tcp.rs: TCP, NTCP, MSS, WSCALE (pub),
// MSS_DEFAULT, WSMAX, WMAX, RTO, RTOMIN, RTOMAX, RTTMAX, TRIES, LINGER,
// the build's four asserts, SPORT, DPORT, SEQ, ACK, OFF, FLAGS, WND,
// CSUM, URG, TCPHDR, F_FIN, F_SYN, F_RST, F_PSH, F_ACK, NO_DATA; enum
// State (pub); struct Tcb (pub) with Tcb::FREE, tx, rx and rx_drop
// (pub), and tx_drop, head, peer_window and scale; struct Tcp (pub) with
// Tcp::new (as `init`, below) and earliest (pub); structs Head and Seg;
// and the functions connect, listen, accept, io, closed, ended, serve,
// timers, input and ack (pub), and alloc, count, reserved, free,
// port_free, step, echo, options, find, refuse, arrive, acked, take,
// synsent, die, push, goback, data, rtt, within, syn, rst, send, isn and
// ttime. TBUF is frame.tst's (frame::TBUF), so that the frame layer's
// tests need nothing of TCP.
//
// The Rust's Tcp held its tables (the NTCP Tcbs, and each process's
// port, limit and held call) through `&'static mut`s into the heap,
// which Tryst cannot store: they are fields of Tcp (and of held::Calls
// in it), arrays in the server's record in the heap (lib.tst), and
// `init` writes them in place, as udp.tst says of Udp. A Tcb's rings are
// an `Option[frame::Ring]`, as the Rust's were; alloc takes another pair
// with `frame::Ring::take(inout srv.heap)`.
//
// As every module here: what the Rust held as B32 is octets::u32::U32,
// a usize is a Word, a u8 is a Word, and a function on the server takes
// `inout srv: Server`.

use frame::Ring;
use Server;
use Time;

pub struct Tcp {}

impl Tcp {
    // Every port and limit 0, every call none and every entry free, entry
    // 0 with the rings `first`: written in place in the server's record.
    pub fn init(inout self, first: Ring) {}

    // The earliest time a connection sends again, or a held call on one
    // times out.
    pub fn earliest(self) -> Option[Time] {
        None
    }
}

// Move what connections can move: each held call's, and each one's
// waiting for ARP.
pub fn serve(inout srv: Server) {
    panic("ipd: not ported");
}

// The connections' timers: send again what has waited too long, and fail
// what has tried too often.
pub fn timers(inout srv: Server) {
    panic("ipd: not ported");
}

// IP_CONNECT: connect(address a[0], port a[1]) for process `pid`: the
// answer, or None until it is open or fails.
pub fn connect(inout srv: Server, pid: Word, a: [Word; 3]) -> Option[Word] {
    panic("ipd: not ported");
}

// IP_LISTEN: listen(port, limit) for process `pid`.
pub fn listen(inout srv: Server, pid: Word, port: Word, limit: Word) -> Word {
    panic("ipd: not ported");
}

// IP_ACCEPT for process `pid`: the answer, or None while it is held.
pub fn accept(inout srv: Server, pid: Word) -> Option[Word] {
    panic("ipd: not ported");
}

// IO_READ, IO_WRITE, IO_SHUTDOWN and IO_TIMEOUT (`op`) on a connection's
// descriptor (handle a[0], then the call's words) for process `pid`: the
// answer now, or None while it is held.
pub fn io(inout srv: Server, pid: Word, op: Word, a: [Word; 3]) -> Option[Word] {
    panic("ipd: not ported");
}

// NOTE_CLOSED: no descriptor names handle `h` now.
pub fn closed(inout srv: Server, h: Word) {
    panic("ipd: not ported");
}

// Process `pid` has ended: what it held goes with it.
pub fn ended(inout srv: Server, pid: Word) {
    panic("ipd: not ported");
}

// What the other modules take of this one (the port keeps these
// signatures, which ip.tst is written against).

pub const TCP: Word = 6; // the protocol number

// The frame received holds a TCP segment of `n` octets at `at`.
pub fn input(inout srv: Server, at: Word, n: Word) {
    panic("ipd: not ported");
}
