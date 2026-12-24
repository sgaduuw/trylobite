// IPv4 and ICMP: a stub until servers/ipd/src/ip.rs is ported. It
// declares what lib.tst and frame.tst take of it, so that the section
// builds, and nothing more; each body panics.
//
// The port provides, from ip.rs: VHL, TOS, TOTAL, IDENT, FRAG, TTLAT,
// PROTO, CSUM, ISRC (pub), IDST, IHDR (pub), ICMP, UDP (pub), TTL,
// EVERYONE (pub), LOW16, CTYPE, CCSUM, CID, CSEQ, CDATA, ECHO_REQUEST,
// ECHO_REPLY, DATA; struct Ping (pub, with pub pid and dead and its
// other fields); and the functions route, send, input, pseudo, ping,
// ready, done and forget (pub), and head, icmp, pong, echoed and echo.
//
// As every module here: what the Rust held as B32 is octets::u32::U32,
// a usize is a Word, a u8 field value is a Word, and a function on the
// server takes `inout srv: Server`.

use Server;
use frame::Mac;
use octets::u32::U32;
use Time;

// The ping under way: whose it is and when it runs out of time. The port
// adds the rest of the Rust's fields.
#[derive(Copy, Clone)]
pub struct Ping {
    pub pid: Word,
    pub dead: Time,
}

// The frame received, of `len` octets, is IPv4.
pub fn input(inout srv: Server, len: Word) {
    panic("ipd: not ported");
}

// IP_PING: ping(address a[0], seq a[1], wait a[2]) for process `pid`:
// the answer now, or None while it is under way.
pub fn ping(inout srv: Server, pid: Word, a: [Word; 3]) -> Option[Word] {
    panic("ipd: not ported");
}

// The ping that waits for ARP, if ARP has answered.
pub fn ready(inout srv: Server) {
    panic("ipd: not ported");
}

// Answer the ping under way with `r`, and forget it.
pub fn done(inout srv: Server, r: Word) {
    panic("ipd: not ported");
}

// Forget the ping under way, answering nobody.
pub fn forget(inout srv: Server) {
    panic("ipd: not ported");
}

// What the other modules take of this one (the port keeps these
// signatures, which udp.tst and tcp.tst are written against).

pub const ISRC: Word = 26; // the source address in a frame
pub const IHDR: Word = 34; // where what IP carries starts
pub const UDP: Word = 17;  // the protocol numbers

// 255.255.255.255, every host on the network. A function, since a
// struct is no constant.
pub fn everyone() -> U32 {
    U32::wrap(4294967295)
}

// The next hop toward `addr`: itself on our network, else the gateway;
// None with no way there.
pub fn route(srv: Server, addr: U32) -> Option[U32] {
    panic("ipd: not ported");
}

// Send the `len` octets at IHDR in the frame being sent, as protocol
// `proto`, to `dst` by Ethernet address `to`.
pub fn send(inout srv: Server, to: Mac, dst: U32, proto: Word, len: Word) -> Result[(), Word] {
    panic("ipd: not ported");
}

// The pseudo-header's sum, the start of a UDP or TCP checksum.
pub fn pseudo(a: U32, b: U32, proto: Word, len: Word) -> U32 {
    panic("ipd: not ported");
}
