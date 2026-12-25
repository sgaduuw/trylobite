// dhcp [-d] [-n]: ask the network for an address by DHCP (RFC 2131)
// and give it to the IP server: the address and its prefix length,
// the gateway and the name server, which it prints as ifconfig does,
// with the lease:
//
//   inet 10.0.0.15/24 gateway 10.0.0.1 nameserver 10.0.0.3 lease 86400 s
//
// It broadcasts a DISCOVER from UDP port 68, takes the first OFFER,
// REQUESTs it and sets what the ACK says. -n asks the same and prints
// it, setting nothing. -d is the daemon svcd starts, as _dhcp
// (/usr/share/svc/dhcp, enabled in /etc/svc.d): it keeps the lease,
// asking again at half of it
// (a REQUEST for the address it has, to everyone), and starts over
// after RETRY if nobody answers; with no answer to its first DISCOVER
// it keeps the address it had (10.0.0.2 until set), and says so only
// once QUIET rounds in a row have failed.
//
// What a client asks from is the IP server's current address rather
// than 0.0.0.0, which RFC 2131 says: the machine keeps working while it
// asks. Servers answer to everyone, and the IP server takes what comes
// to 255.255.255.255 as if to us. Exit 0 with an address, 1 with none,
// 2 for bad arguments.

use layout::E_TIMEDOUT;
use octets::field;
use octets::u32::U32;
use trystd::env;
use trystd::error;
use trystd::io;
use trystd::io::Out;
use trystd::net;
use trystd::net::Address;
use trystd::net::Config;
use trystd::net::Datagram;
use trystd::time;

// Servers listen on port 67, a client on 68.
const SERVER_PORT: Word = 67;
const CLIENT_PORT: Word = 68;
const WAIT: Word = 1000000; // ticks to wait for an answer: a second,
const TRIES: Word = 4; // and how many times to ask, the wait doubling
const RETRY: Word = 60000000; // ticks before a daemon that got nothing asks again
const QUIET: Word = 3; // failed rounds in a row before one is reported
const HALF_SECOND: Word = 500000; // ticks

// Where a message has what is used of its fixed part, which ends with the
// cookie; the length one is sent with, as some servers drop a shorter one.
const XID: Word = 4;
const FLAGS: Word = 10;
const CLIENT: Word = 12;
const OFFERED: Word = 16;
const NEXT_SERVER: Word = 20;
const HARDWARE: Word = 28;
const COOKIE: Word = 236;
const OPTIONS: Word = 240;
const LENGTH: Word = 300;
const MAGIC: Word = 1669485411; // the cookie: 99, 130, 83, 99

// The types of message.
const DISCOVER: Word = 1;
const OFFER: Word = 2;
const REQUEST: Word = 3;
const ACK: Word = 5;
const NAK: Word = 6;

// Options.
const PAD: Word = 0;
const MASK: Word = 1;
const ROUTER: Word = 3;
const DNS: Word = 6;
const REQUESTED: Word = 50;
const LEASE: Word = 51;
const TYPE: Word = 53;
const SERVER_ID: Word = 54;
const PARAMS: Word = 55;
const END: Word = 255;

// What a server offered or acknowledged.
#[derive(Copy, Clone)]
struct Lease {
    config: Config,
    nameserver: Option[Address],
    server: Address,
    secs: Word,
}

// Why there is no lease: a server said NAK, or none said anything.
enum Failure { Refused, NoAnswer }

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut daemon = false;
    let mut show = false;
    for i in 1..args.count() {
        if args.at(i).same("-d") {
            daemon = true;
        } else if args.at(i).same("-n") {
            show = true;
        } else {
            return usage();
        }
    }
    if daemon && show {
        return usage();
    }
    let mut client = match Client::new() {
        Ok(c) => c,
        Err(e) => {
            error::failed("dhcp", e);
            return 1;
        }
    };
    if daemon {
        return keep(inout client);
    }
    match client.obtain() {
        Ok(lease) => {
            if !show && lease.set().is_err() {
                io::eprint("dhcp: the IP server refused");
                return 1;
            }
            if lease.say("") { 0 } else { 1 }
        }
        Err(why) => {
            io::eprint(match why {
                Failure::Refused => "dhcp: the DHCP server refused",
                Failure::NoAnswer => "dhcp: no DHCP server answered",
            });
            1
        }
    }
}

fn usage() -> Word {
    io::eprint("usage: dhcp [-d] [-n]");
    2
}

// The daemon: get a lease and keep it, for ever.
fn keep(inout client: Client) -> Word {
    let mut failures = 0;
    let mut held: Option[Address] = None;
    loop {
        let mut got = if held.is_some() { client.renew() } else { client.obtain() };
        if got.is_err() && held.is_some() {
            got = client.obtain();
        }
        let wait = match got {
            Ok(lease) => {
                let address = lease.config.address;
                let changed = match held {
                    Some(h) => h != address,
                    None => true,
                };
                if lease.set().is_ok() && changed {
                    lease.say("dhcp: ");
                }
                held = Some(address);
                failures = 0;
                // Half the lease, which can pass a word of ticks.
                (lease.secs as DWord * HALF_SECOND as DWord).max(RETRY as DWord)
            }
            Err(_) => {
                failures += 1;
                if failures == QUIET {
                    io::eprint("dhcp: no DHCP server answered");
                }
                RETRY as DWord
            }
        };
        time::sleep_until(time::ticks() + wait);
    }
}

impl Lease {
    // Give it to the IP server.
    fn set(self) -> Result[(), Word] {
        net::set_config(self.config)?;
        if self.nameserver.is_some() {
            net::set_nameserver(self.nameserver)?;
        }
        Ok(())
    }

    // Print it after `before`, which names dhcp in a log or on the console:
    // whether that worked.
    fn say(self, before: [Tryte]) -> bool {
        let mut out = Out::to(io::STDOUT);
        out.str(before);
        self.config.describe(inout out, self.nameserver);
        write(inout out, " lease {} s", self.secs);
        out.line().is_ok()
    }
}

struct Client {
    mac: [Tryte; 6],
    xid: U32, // the transaction's number
}

impl Client {
    // Numbered from the time and the machine's address, so that two that
    // start at once differ.
    fn new() -> Result[Client, Word] {
        let mac = net::hardware_address()?;
        net::bind(CLIENT_PORT)?;
        let start = U32::wrap(time::ticks() as Word);
        Ok(Client { mac: mac, xid: start.wrapping_add(field::get_n(mac[..], 2, 4)) })
    }

    // DISCOVER, then REQUEST what is offered: the lease acknowledged.
    fn obtain(inout self) -> Result[Lease, Failure] {
        self.xid = self.xid.wrapping_add(U32::wrap(1));
        let offer = self.exchange(self.message(DISCOVER)[..], OFFER)?;
        let mut m = self.message(REQUEST);
        option(inout m, REQUESTED, offer.config.address);
        option(inout m, SERVER_ID, offer.server);
        self.exchange(m[..], ACK)
    }

    // Ask to keep the address it has: a REQUEST from it, to everyone.
    fn renew(inout self) -> Result[Lease, Failure] {
        self.xid = self.xid.wrapping_add(U32::wrap(1));
        let config = net::config().map_err(fn(_) Failure::NoAnswer)?;
        let mut m = self.message(REQUEST);
        config.address.put(inout m[..], CLIENT);
        self.exchange(m[..], ACK)
    }

    // A message of type `kind`, to which more options may be added.
    fn message(self, kind: Word) -> Vec[Tryte] {
        let mut fixed: [Tryte; OPTIONS] = [0; OPTIONS];
        fixed[0] = 1; // a request,
        fixed[1] = 1; // on Ethernet,
        fixed[2] = 6; // whose addresses are six octets
        field::put_n(inout fixed[..], XID, self.xid, 4);
        fixed[FLAGS] = 128; // answer to everyone
        for i in self.mac[..].indices() {
            fixed[HARDWARE + i] = self.mac[i];
        }
        field::put_n(inout fixed[..], COOKIE, U32::wrap(MAGIC), 4);
        let mut m = Vec::of(fixed[..]);
        let options: [Tryte; 3] = [TYPE as Tryte, 1, kind as Tryte];
        m.append(options[..]);
        m
    }

    // Send the message `asked`, with what every one ends with, to everyone
    // and wait for an answer of type `want` to it, asking again as it waits
    // longer.
    fn exchange(self, asked: [Tryte], want: Word) -> Result[Lease, Failure] {
        let mut m = Vec::of(asked);
        let last: [Tryte; 6] = [
            PARAMS as Tryte, 3, MASK as Tryte, ROUTER as Tryte, DNS as Tryte, END as Tryte,
        ];
        m.append(last[..]);
        while m.len() < LENGTH {
            m.push(0);
        }
        let mut wait = WAIT;
        let mut got = Datagram::new();
        for _ in 0..TRIES {
            net::send(Address::everyone(), SERVER_PORT, m[..]).map_err(fn(_) Failure::NoAnswer)?;
            loop {
                match got.receive(wait) {
                    Ok(_) => {}
                    Err(E_TIMEDOUT) => break,
                    Err(_) => return Err(Failure::NoAnswer),
                }
                if got.port() != SERVER_PORT {
                    continue;
                }
                if let Some((kind, lease)) = self.answer(got.data()) {
                    if kind == want {
                        return Ok(lease);
                    }
                    if kind == NAK {
                        return Err(Failure::Refused);
                    }
                }
            }
            wait = wait * 2;
        }
        Err(Failure::NoAnswer)
    }

    // A server's answer to our transaction: its type and what it says.
    fn answer(self, m: [Tryte]) -> Option[(Word, Lease)] {
        if m.len() < OPTIONS
            || m[0] != 2
            || field::get_n(m, XID, 4) != self.xid
            || !m[HARDWARE..HARDWARE + 6].same(self.mac[..])
            || field::get_n(m, COOKIE, 4).word() != MAGIC
        {
            return None;
        }
        let mut lease = Lease {
            config: Config { address: Address::read(m, OFFERED), prefix: 24, gateway: None },
            nameserver: None,
            server: Address::read(m, NEXT_SERVER),
            secs: 0,
        };
        let mut kind = 0;
        let mut at = OPTIONS;
        while at < m.len() {
            let code = m[at] as Word;
            at += 1;
            if code == PAD {
                continue;
            }
            if code == END || at == m.len() {
                break;
            }
            let len = m[at] as Word;
            at += 1;
            if at + len > m.len() {
                break;
            }
            if code == TYPE && len == 1 {
                kind = m[at] as Word;
            } else if len >= 4 {
                // The first, of several routers or name servers.
                let first = Address::read(m, at);
                match code {
                    ROUTER => lease.config.gateway = Some(first),
                    DNS => lease.nameserver = Some(first),
                    MASK => lease.config.prefix = ones(field::get_n(m, at, 4).word()),
                    SERVER_ID => lease.server = first,
                    LEASE => lease.secs = field::get_n(m, at, 4).word(),
                    _ => {}
                }
            }
            at += len;
        }
        if kind != NAK && lease.config.address.given().is_none() {
            return None;
        }
        Some((kind, lease))
    }
}

// Add option `code`, an address.
fn option(inout m: Vec[Tryte], code: Word, a: Address) {
    let mut o: [Tryte; 6] = [code as Tryte, 4, 0, 0, 0, 0];
    a.put(inout o[..], 2);
    m.append(o[..]);
}

// How many of the bits of `n` are 1.
fn ones(n: Word) -> Word {
    let mut left = n;
    let mut count = 0;
    while left > 0 {
        count += left % 2;
        left = left / 2;
    }
    count
}
