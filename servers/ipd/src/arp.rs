//! ARP for IPv4 on Ethernet: the server answers requests for its own
//! address, asks for the hops it sends through, and keeps what it hears in
//! a cache of `ARPS` entries, replacing the oldest when it is full, as
//! the assembly server's ip_arp, ip_arpsend, ip_lookup and ip_learn did.

use crate::Server;
use crate::frame::{self, DST, Frame, HDR, Mac, ONE, SRC, T_ARP, TYPE, ZERO};
use trynum::{B32, Word};

/// Entries in the cache.
const ARPS: usize = 8;

/// Ticks a send waits for ARP before it fails.
pub const WAIT: Word = Word::new(100_000);

/// A message after the Ethernet header: the hardware, Ethernet (`ONE`),
const AHW: usize = HDR;
/// the protocol and both sizes (`AFORM`),
const APROTO: usize = 16;
/// the operation, `REQUEST` or `REPLY`,
const AOP: usize = 20;
/// the sender's Ethernet and IP addresses, the target's, and the end.
const ASHA: usize = 22;
const ASPA: usize = 28;
const ATHA: usize = 32;
const ATPA: usize = 38;
const ALEN: usize = 42;

/// ARP for IPv4 on Ethernet: 0800 06 04.
const AFORM: B32 = B32::from_u32(0x0800_0604);
const REQUEST: B32 = ONE;
const REPLY: B32 = B32::from_u32(2);

#[derive(Clone, Copy)]
struct Entry {
    addr: B32, // 0: none
    mac: Mac,
}

pub struct Cache {
    e: [Entry; ARPS],
    next: usize, // the entry to replace next: the oldest
}

impl Cache {
    pub const fn new() -> Cache {
        Cache { e: [Entry { addr: ZERO, mac: Mac::NONE }; ARPS], next: 0 }
    }
}

/// The Ethernet address of `hop`, if the cache has it.
pub fn resolve(srv: &Server, hop: B32) -> Option<Mac> {
    srv.arp.e.iter().find(|e| e.addr == hop && hop != ZERO).map(|e| e.mac)
}

/// Keep `addr` at `mac`, in its entry if it has one, else in place of the
/// oldest. Address 0, a host that does not know its own yet, is not kept.
fn learn(srv: &mut Server, addr: B32, mac: Mac) {
    if addr == ZERO {
        return;
    }
    let c = &mut srv.arp;
    let k = match c.e.iter().position(|e| e.addr == addr) {
        Some(k) => k,
        None => {
            let k = c.next;
            c.next = (k + 1) % ARPS;
            k
        }
    };
    c.e[k] = Entry { addr, mac };
}

/// Ask every host on the wire for `hop`'s Ethernet address: what the send
/// said when it failed.
pub fn ask(srv: &mut Server, hop: B32) -> Result<(), Word> {
    send(srv, REQUEST, Mac::NONE, hop)
}

/// Send ARP message `op` about address `tpa`: a request to everyone, a
/// reply to `to`.
fn send(srv: &mut Server, op: B32, to: Mac, tpa: B32) -> Result<(), Word> {
    let dst = if op == REQUEST { Mac::BROADCAST } else { to };
    let f = Frame::SEND;
    f.put_mac(DST, dst);
    f.put_mac(SRC, srv.mac);
    f.put_n(TYPE, T_ARP, 2);
    f.put_n(AHW, ONE, 2);
    f.put_n(APROTO, AFORM, 4);
    f.put_n(AOP, op, 2);
    f.put_mac(ASHA, srv.mac);
    f.put_n(ASPA, srv.addr, 4);
    f.put_mac(ATHA, to);
    f.put_n(ATPA, tpa, 4);
    frame::send(srv.net, ALEN)
}

/// An ARP message in `Frame::RECV`, `len` octets long: learn the sender if
/// it speaks to us, and answer a request. What waited for the address is
/// looked at again before the next receive.
pub fn input(srv: &mut Server, len: usize) {
    let f = Frame::RECV;
    if len < ALEN || f.get_n(AHW, 2) != ONE || f.get_n(APROTO, 4) != AFORM {
        return;
    }
    if f.get_n(ATPA, 4) != srv.addr {
        return; // not for us
    }
    let spa = f.get_n(ASPA, 4);
    let sha = f.get_mac(ASHA);
    learn(srv, spa, sha);
    if f.get_n(AOP, 2) == REQUEST {
        let _ = send(srv, REPLY, sha, spa);
    }
}
