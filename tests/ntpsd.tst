// ntpsd OFFSET: an NTP server for the tests, on UDP port 123, whose time is
// the machine's own clock moved by OFFSET seconds, later or, with a "-",
// earlier, so that sbin/ntpd finds the clock OFFSET seconds off. `ntpsd 60 |
// ntpd -n 10.0.0.2` runs the two side by side, as tests/dnsd.tc is run; it
// ends once no question has come for IDLE ticks. OFFSET "kiss" answers with a
// kiss of death instead, as a server that will not serve does.
// tests/tstntp.tst is the one that gives answers a good server would not.

use layout::E_TIMEDOUT;
use octets::field;
use octets::u32::U32;
use trystd::env;
use trystd::net;
use trystd::net::Address;
use trystd::net::Datagram;
use trystd::time;

const IDLE: Word = 3000000;
// Seconds from 1900-01-01, where NTP counts from, to 1970-01-01.
const NTP_UNIX: Word = 2208988800;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let kiss = args.at(1).same("kiss");
    let offset = if kiss { 0 } else { parse_word(args.at(1)).unwrap() };
    let here = Address::parse("10.0.0.2").unwrap(); // over the loop link
    net::bind(123).unwrap();
    let mut got = Datagram::new();
    loop {
        if let Err(e) = got.receive(IDLE) {
            assert_eq(e, E_TIMEDOUT);
            return 0;
        }
        let asked = got.data();
        // Mode 3, a client, is the low three bits of the first octet.
        if asked.len() < 48 || asked[0] as Word % 8 != 3 {
            continue;
        }
        // A time before 1900 has no NTP time to give: no reply.
        let (now, us) = time::now_parts();
        let secs = now + offset + NTP_UNIX;
        if secs < 0 {
            continue;
        }
        // The fraction is µs × 2^32 / 10^6, which is µs × 4294.967296: in
        // two parts, so that no product outgrows a word.
        let frac = us * 4294 + us * 967296 / 1000000;
        let mut m: [Tryte; 48] = [0; 48];
        // Their version, mode 4 (server), and the stratum.
        m[0] = (asked[0] as Word / 8 % 8 * 8 + 4) as Tryte;
        m[1] = if kiss { 0 } else { 2 };
        // The reference: for stratum 2, its own server's address.
        let reference: [Tryte; 4] = if kiss { ['D', 'E', 'N', 'Y'] } else { [192, 0, 2, 1] };
        for i in 0..4 {
            m[12 + i] = reference[i];
        }
        for i in 0..8 {
            m[24 + i] = asked[40 + i]; // originate: their transmit
        }
        for at in [16, 32, 40][..] { // reference, receive, transmit
            field::put_n(inout m[..], at, U32::wrap(secs), 4);
            field::put_n(inout m[..], at + 4, U32::wrap(frac), 4);
        }
        net::send(here, got.port(), m[..]).unwrap();
    }
}
