// tstntp FLAGS FIRST STRATUM A B C D SECONDS FRACTION: an NTP server for the
// tests, on UDP port 123, whose answers have FIRST for their first octet,
// STRATUM and the reference A B C D, and the time SECONDS and FRACTION, as
// NTP counts them, for when the question came and the answer left. FLAGS,
// `-` for none, is letters: an answer `o` to another question, `s` a tryte
// short, `p` from another port. `n` has the machine's own time in place of
// SECONDS and FRACTION, `e` the time the question says it was sent, and `d`
// holds the first question for half a second. With `v` it says of each question
// its first octet and when it was sent, in Unix seconds and NTP's fraction. It
// ends once nothing has come for IDLE ticks, or with `l` for LONG.

use octets::field;
use octets::u32::U32;
use trystd::env;
use trystd::io;
use trystd::io::Out;
use trystd::net;
use trystd::net::Address;
use trystd::net::Datagram;
use trystd::time;

const IDLE: Word = 6000000;
const LONG: Word = 1100000000; // past ntpd's POLL

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let flags = args.at(1);
    let has = fn(f: Tryte) flags.any(fn(t) t == f);
    let number = fn(i: Word) env::number(args.at(i), 10, 10).unwrap();
    let here = Address::parse("10.0.0.2").unwrap(); // over the loop link
    let mut held = !has('d');
    let mut got = Datagram::new();
    loop {
        net::bind(123).unwrap();
        if got.receive(if has('l') { LONG } else { IDLE }).is_err() {
            return 0;
        }
        let mut m = Vec::of(got.data());
        if has('v') {
            let mut out = Out::to(io::STDERR);
            let secs = field::get_n(m[..], 40, 4).word() - 2208988800;
            write(inout out, "asked {} {} {}", m[0] as Word, secs, field::get_n(m[..], 44, 4).word());
            out.line().unwrap();
        }
        for i in 0..8 {
            m[24 + i] = m[40 + i];
        }
        m[0] = number(2) as Tryte;
        m[1] = number(3) as Tryte;
        for i in 0..4 {
            m[12 + i] = number(4 + i) as Tryte;
        }
        put_time(inout m[..], 32, has('n'), number(8), number(9));
        if !held {
            time::sleep_until(time::ticks() + 500000);
            held = true;
        }
        put_time(inout m[..], 40, has('n'), number(8), number(9));
        if has('e') {
            for i in 0..8 {
                m[32 + i] = m[24 + i];
                m[40 + i] = m[24 + i];
            }
        }
        if has('o') {
            m[31] = ((m[31] as Word + 1) % 256) as Tryte;
        }
        if has('p') {
            net::bind(1123).unwrap();
        }
        let n = if has('s') { m.len() - 1 } else { m.len() };
        net::send(here, got.port(), m[..n]).unwrap();
    }
}

// Make the timestamp of `m` at `at` the machine's time, or else the one given.
fn put_time(inout m: [Tryte], at: Word, now: bool, seconds: Word, fraction: Word) {
    let us = time::now_micros();
    let secs = if now { (us / 1000000) as Word + 2208988800 } else { seconds };
    let part = if now { (us % 1000000) as Word * 4295 } else { fraction };
    field::put_n(inout m, at, U32::wrap(secs), 4);
    field::put_n(inout m, at + 4, U32::wrap(part), 4);
}
