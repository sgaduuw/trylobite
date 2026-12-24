// ARP for IPv4 on Ethernet: a stub until servers/ipd/src/arp.rs is
// ported. It declares what lib.tst and frame.tst take of it, so that the
// section builds, and nothing more; each body panics, or is as small as
// the server's start needs.
//
// The port provides, from arp.rs: ARPS, WAIT (pub), AHW, APROTO, AOP,
// ASHA, ASPA, ATHA, ATPA, ALEN, AFORM, REQUEST, REPLY; struct Entry;
// struct Cache (pub) and Cache::new (pub); and the functions resolve,
// ask and input (pub), and learn and send.
//
// As every module here: what the Rust held as B32 is octets::u32::U32,
// a usize is a Word, and a function on the server takes `inout srv:
// Server`.

use Server;
use frame::Mac;
use octets::u32::U32;

pub struct Cache {}

impl Cache {
    // Empty: no address known. Small enough to make on the stack and
    // store in the server's record (lib.tst's server()).
    pub fn new() -> Cache {
        Cache {}
    }
}

// The frame received, of `len` octets, is ARP.
pub fn input(inout srv: Server, len: Word) {
    panic("ipd: not ported");
}

// What the other modules take of this one (the port keeps these
// signatures, which udp.tst and tcp.tst are written against).

// How long a ping, send or connect waits for ARP, in ticks.
pub const WAIT: Word = 100000;

// The Ethernet address of `hop`, if ARP has said it.
pub fn resolve(srv: Server, hop: U32) -> Option[Mac] {
    panic("ipd: not ported");
}

// Ask who has `hop`.
pub fn ask(inout srv: Server, hop: U32) -> Result[(), Word] {
    panic("ipd: not ported");
}
