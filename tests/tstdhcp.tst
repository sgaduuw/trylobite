// tstdhcp FLAGS ADDRESS OPTION..: a DHCP server for the tests, on UDP port
// 67, that answers a DISCOVER with an OFFER of ADDRESS and a REQUEST with an
// ACK, both with the options as given, an octet a word: `t` stands for the
// message type's, 53 1 TYPE. FLAGS, `-` for none, is letters: an answer
// `x` to another transaction, `m` to another machine, `c` without the
// cookie, `r` that is a request, `s` cut before the options, `p` from
// another port, `n` that refuses a REQUEST. With `v` it says of each message
// its length, the address it is from and its options, on a line. It ends once
// nothing has come for IDLE ticks.

use trystd::env;
use trystd::io;
use trystd::io::Out;
use trystd::net;
use trystd::net::Address;
use trystd::net::Datagram;

const IDLE: Word = 100000000; // past dhcp's RETRY, so that it can renew
const OPTIONS: Word = 240;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let flags = args.at(1);
    let has = fn(f: Tryte) flags.any(fn(t) t == f);
    let offered = Address::parse(args.at(2)).unwrap();
    let mut got = Datagram::new();
    loop {
        net::bind(67).unwrap();
        if got.receive(IDLE).is_err() {
            return 0;
        }
        if has('v') {
            say(got.data());
        }
        let asked = got.data()[OPTIONS + 2] as Word;
        let kind = if asked == 1 { 2 } else if has('n') { 6 } else { 5 };
        let mut m = Vec::of(got.data()[..OPTIONS]);
        m[0] = if has('r') { 1 } else { 2 };
        offered.put(inout m[..], 16);
        if has('x') {
            m[7] = ((m[7] as Word + 1) % 256) as Tryte;
        }
        if has('m') {
            m[33] = ((m[33] as Word + 1) % 256) as Tryte;
        }
        if has('c') {
            m[239] = 0;
        }
        for i in 3..args.count() {
            match env::number(args.at(i), 10, 3) {
                Some(n) => m.push(n as Tryte),
                None => {
                    m.push(53);
                    m.push(1);
                    m.push(kind as Tryte);
                }
            }
        }
        if has('p') {
            net::bind(1067).unwrap();
        }
        let n = if has('s') { OPTIONS - 1 } else { m.len() };
        net::send(Address::everyone(), 68, m[..n]).unwrap();
    }
}

fn say(m: [Tryte]) {
    let mut out = Out::to(io::STDERR);
    write(inout out, "asked {} {}", m.len(), Address::read(m, 12));
    let end = OPTIONS + m[OPTIONS..].position(fn(t) t as Word == 255).unwrap();
    for t in m[OPTIONS..end + 1] {
        write(inout out, " {}", t as Word);
    }
    out.line().unwrap();
}
