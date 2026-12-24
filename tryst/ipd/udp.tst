// UDP: a stub until servers/ipd/src/udp.rs is ported. It declares what
// lib.tst and frame.tst take of it, so that the section builds, and
// nothing more; each body panics, or is as small as the server's start
// needs.
//
// The port provides, from udp.rs: SPORT, DPORT, ULEN, UCSUM, UDATA,
// PEER, CLIENT, MOST, ECHO, EPHEMERAL, PORTS, EPHEMERALS (pub), SLOTS,
// SLOT, KEPT, NO_SUM, and the build's three asserts; struct Proc (pub)
// and Proc::NONE; structs Recv, Slot and Waiting; struct Udp (pub) with
// Udp::new (as `init`, below), owner, take, unbind, oldest and earliest
// (pub); and the functions next_port, bind, send, ready, receive, input,
// expire, expire_send and ended (pub), and free, copyin, address, out,
// deliver, keep and echo.
//
// The Rust's Udp held its table of NPROC Procs through a `&'static mut`
// into the heap, which Tryst cannot store: the table is a field of Udp,
// `[Proc; NP]`, in the server's record in the heap (lib.tst), and `init`
// writes it in place, since the heap's zeros are no Tryst `false` and a
// Udp made on the stack and copied would not fit it.
//
// As every module here: what the Rust held as B32 is octets::u32::U32,
// a usize is a Word, and a function on the server takes `inout srv:
// Server`.

use Server;
use octets::u32::U32;
use Time;

// The first port bind(0) or a connect tries.
pub const EPHEMERAL: Word = 49152;

pub struct Udp {}

impl Udp {
    // Every process with no port, no receive waiting and nothing kept,
    // written in place in the server's record.
    pub fn init(inout self) {}

    // The earliest time anything here waits for: the send's ARP wait and
    // each receive's time limit.
    pub fn earliest(self) -> Option[Time] {
        None
    }
}

// IP_BIND: bind(port) for process `pid`.
pub fn bind(inout srv: Server, pid: Word, port: Word) -> Word {
    panic("ipd: not ported");
}

// IP_SEND: send(buffer a[0], n a[1]) for process `pid`: the answer now,
// or None while it waits for ARP.
pub fn send(inout srv: Server, pid: Word, a: [Word; 3]) -> Option[Word] {
    panic("ipd: not ported");
}

// The send that waits for ARP, if ARP has answered.
pub fn ready(inout srv: Server) {
    panic("ipd: not ported");
}

// IP_RECEIVE: receive(buffer a[0], size a[1], wait a[2]) for process
// `pid`: the answer now, or None while it waits.
pub fn receive(inout srv: Server, pid: Word, a: [Word; 3]) -> Option[Word] {
    panic("ipd: not ported");
}

// Fail each receive whose time is up at `now`.
pub fn expire(inout srv: Server, now: Time) {
    panic("ipd: not ported");
}

// Fail the send that waits for ARP, if its time is up at `now`.
pub fn expire_send(inout srv: Server, now: Time) {
    panic("ipd: not ported");
}

// Process `pid` has ended: what it held goes with it.
pub fn ended(inout srv: Server, pid: Word) {
    panic("ipd: not ported");
}

// What the other modules take of this one (the port keeps these
// signatures, which ip.tst and tcp.tst are written against).

pub const ECHO: Word = 7;          // the port that echoes
pub const PORTS: Word = 65536;     // the ports there are
pub const EPHEMERALS: Word = PORTS - EPHEMERAL;

// The port after `p`, from EPHEMERAL on, round again past the last.
pub fn next_port(p: U32) -> U32 {
    panic("ipd: not ported");
}

// The frame received holds a UDP datagram of `n` octets at `at`, sent to
// `dst`.
pub fn input(inout srv: Server, at: Word, n: Word, dst: U32) {
    panic("ipd: not ported");
}
