// dhcpsd ADDRESS [nak]: a DHCP server for the tests, on UDP port 67, which
// offers ADDRESS/24 with 10.0.0.1 as the router, 10.0.0.9 as the name
// server and a lease of 7,200 s, acknowledges a REQUEST for it and refuses
// (NAK) one for any other address; with "nak" it refuses every REQUEST.
// `dhcpsd 10.0.0.42 | dhcp` runs the two side by side over a loop link, as
// tests/ntpsd.tst is run; it ends once nothing has come for IDLE ticks. Its
// answers go to everyone, as a real server's do. tests/tstdhcp.tst is the one
// that gives answers a good server would not.

use layout::E_TIMEDOUT;
use trystd::env;
use trystd::net;
use trystd::net::Address;
use trystd::net::Datagram;

const IDLE: Word = 6000000;
const OPTIONS: Word = 240;
const LENGTH: Word = 300; // of an answer, 0 from its last option on

// The message types.
const DISCOVER: Word = 1;
const OFFER: Word = 2;
const REQUEST: Word = 3;
const ACK: Word = 5;
const NAK: Word = 6;

// What an answer starts with; the cookie, its type and the server; and what
// it offers: the lease, the network's mask, the router and the name server.
static REPLY: [Tryte; 4] = [2, 1, 6, 0];
static OPENING: [Tryte; 13] = [99, 130, 83, 99, 53, 1, 0, 54, 4, 10, 0, 0, 1];
static LEASE: [Tryte; 24] = [
    51, 4, 0, 0, 28, 32, 1, 4, 255, 255, 255, 0, 3, 4, 10, 0, 0, 1, 6, 4, 10, 0, 0, 9,
];

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let offered = Address::parse(args.at(1)).unwrap();
    let refuse = args.count() > 2 && args.at(2).same("nak");
    net::bind(67).unwrap();
    let mut got = Datagram::new();
    loop {
        if let Err(e) = got.receive(IDLE) {
            assert_eq(e, E_TIMEDOUT);
            return 0;
        }
        let m = got.data();
        if m.len() < OPTIONS + 3 || m[0] != 1 || m[OPTIONS] != 53 {
            continue;
        }
        let asked = m[OPTIONS + 2] as Word;
        // The address asked for: option 50 if it comes next, else ciaddr.
        let wanted = Address::read(m, if m[OPTIONS + 3] == 50 { OPTIONS + 5 } else { 12 });
        let answer = if asked == DISCOVER {
            OFFER
        } else if asked == REQUEST {
            if !refuse && wanted == offered { ACK } else { NAK }
        } else {
            continue
        };
        let mut r = Vec::of(REPLY[..]);
        r.append(m[4..8]); // the transaction
        fill(inout r, 10);
        r.append(m[10..12]); // the flags
        fill(inout r, 28);
        if answer != NAK {
            offered.put(inout r[..], 16);
        }
        r[20] = 10;
        r[23] = 1;
        r.append(m[28..44]); // the machine's Ethernet address
        fill(inout r, OPTIONS - 4);
        r.append(OPENING[..]);
        r[OPTIONS + 2] = answer as Tryte;
        if answer != NAK {
            r.append(LEASE[..]);
        }
        r.push(255);
        fill(inout r, LENGTH);
        net::send(Address::everyone(), 68, r[..]).unwrap();
    }
}

// Add 0s to `v` until it has `n` trytes.
fn fill(inout v: Vec[Tryte], n: Word) {
    while v.len() < n {
        v.push(0);
    }
}
