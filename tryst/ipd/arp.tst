// ARP for IPv4 on Ethernet: the server answers requests for its own
// address, asks for the hops it sends through, and keeps what it hears in
// a cache of ARPS entries, replacing the oldest when it is full, as the
// assembly server's ip_arp, ip_arpsend, ip_lookup and ip_learn did.
// The Rust server's arp.rs in Tryst.
//
// The cache itself is arp_cache.tst's, a module that needs nothing of the
// server, so that tests.tst can reach it; `Cache` here is what the
// server's record holds of it.
//
// As every module here: what the Rust held as B32 is octets::u32::U32,
// a usize is a Word, and a function on the server takes `inout srv:
// Server`.

mod arp_cache;

use Server;
use arp::arp_cache::Table;
use frame;
use frame::DST;
use frame::Frame;
use frame::HDR;
use frame::Mac;
use frame::SRC;
use frame::TYPE;
use frame::T_ARP;
use frame::field;
use octets::u32::U32;

// How long a ping, send or connect waits for ARP, in ticks.
pub const WAIT: Word = 100000;

// A message after the Ethernet header: the hardware, Ethernet (1),
const AHW: Word = HDR;
// the protocol and both sizes (AFORM),
const APROTO: Word = 16;
// the operation, REQUEST or REPLY,
const AOP: Word = 20;
// the sender's Ethernet and IP addresses, the target's, and the end.
const ASHA: Word = 22;
const ASPA: Word = 28;
const ATHA: Word = 32;
const ATPA: Word = 38;
const ALEN: Word = 42;

// ARP for IPv4 on Ethernet: 0800 06 04.
const AFORM: Word = 0x08000604;
const REQUEST: Word = 1;
const REPLY: Word = 2;

pub struct Cache {
    table: Table,
}

impl Cache {
    // Empty: no address known. Small enough to make on the stack and
    // store in the server's record (lib.tst's server()).
    pub fn new() -> Cache {
        Cache { table: Table::new() }
    }
}

// The Ethernet address of `hop`, if ARP has said it.
pub fn resolve(srv: Server, hop: U32) -> Option[Mac] {
    srv.arp.table.find(hop)
}

// Keep `addr` at `mac` (arp_cache.tst says how).
fn learn(inout srv: Server, addr: U32, mac: Mac) {
    srv.arp.table.learn(addr, mac);
}

// Ask every host on the wire for `hop`'s Ethernet address: what the send
// said when it failed.
pub fn ask(inout srv: Server, hop: U32) -> Result[(), Word] {
    send(inout srv, REQUEST, Mac::none(), hop)
}

// Send ARP message `op` about address `tpa`: a request to everyone, a
// reply to `to`.
fn send(inout srv: Server, op: Word, to: Mac, tpa: U32) -> Result[(), Word] {
    let dst = if op == REQUEST { Mac::broadcast() } else { to };
    let f = Frame::send();
    f.put_mac(DST, dst);
    f.put_mac(SRC, srv.mac);
    f.put_n(TYPE, field(T_ARP), 2);
    f.put_n(AHW, field(1), 2);
    f.put_n(APROTO, field(AFORM), 4);
    f.put_n(AOP, field(op), 2);
    f.put_mac(ASHA, srv.mac);
    f.put_n(ASPA, srv.addr, 4);
    f.put_mac(ATHA, to);
    f.put_n(ATPA, tpa, 4);
    frame::send(ALEN)
}

// The frame received, of `len` octets, is ARP: learn the sender if it
// speaks to us, and answer a request. What waited for the address is
// looked at again before the next receive.
pub fn input(inout srv: Server, len: Word) {
    let f = Frame::recv();
    if len < ALEN || f.get_n(AHW, 2) != field(1) || f.get_n(APROTO, 4) != field(AFORM) {
        return;
    }
    if f.get_n(ATPA, 4) != srv.addr {
        return; // not for us
    }
    let spa = f.get_n(ASPA, 4);
    let sha = f.get_mac(ASHA);
    learn(inout srv, spa, sha);
    if f.get_n(AOP, 2) == field(REQUEST) {
        // A reply that fails to leave is the asker's to ask again.
        let _ = send(inout srv, REPLY, sha, spa);
    }
}
