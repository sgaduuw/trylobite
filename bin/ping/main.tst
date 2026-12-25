// ping HOST [COUNT]: send COUNT echo requests (3 if not given) to HOST,
// an IPv4 address a.b.c.d or a name to resolve, through the IP server,
// one after another, and say for each how long its reply took in
// milliseconds, by the monotonic clock, or that none came in time, as
// Unix's ping -c does. Exit with 0 if any reply came, 1 if none did, the
// name has no address or the network failed, and 2 for bad arguments or
// no IP server.

use layout::E_BUSY;
use layout::E_IO;
use layout::E_NOROUTE;
use layout::E_TIMEDOUT;
use trystd::env;
use trystd::error;
use trystd::io;
use trystd::io::Out;
use trystd::names;
use trystd::net;
use trystd::time;

// Ticks to wait for each reply: a second, as ipd waits before it sends
// a TCP segment again (RTO, tryst/ipd/tcp.tst). The first ping's
// ARP and echo exchange alone takes some 76,000 ticks on one hart, so a
// tenth of a second left no room for anything else that runs meanwhile.
const WAIT: Word = 1000000;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let count = match args.count() {
        2 => 3,
        3 => env::number(args.at(2), 10, 6).unwrap_or(0),
        _ => 0,
    };
    if count == 0 {
        io::eprint("usage: ping HOST [COUNT]");
        return 2;
    }
    if !net::is_there() {
        io::eprint("ping: no IP server");
        return 2;
    }
    let host = args.at(1);
    let to = match names::address(host) {
        Ok(a) => a,
        Err(e) => {
            names::complain("ping", host, e);
            return 1;
        }
    };
    let mut code = 1;
    let mut out = Out::to(io::STDOUT);
    for seq in 1..count + 1 {
        let sent = time::uptime_nanos();
        match net::ping(to, seq % 65536, WAIT) {
            Ok(_) => {
                let took = ((time::uptime_nanos() - sent) / 1000) as Word;
                code = 0;
                write(inout out, "reply from {}: seq {}, ", host, seq);
                write(inout out, "{}.{:03} ms", took / 1000, took % 1000);
            }
            Err(E_TIMEDOUT) => write(inout out, "no reply from {}: seq {}", host, seq),
            Err(e) => {
                error::because("ping", host, match e {
                    E_NOROUTE => "no route there",
                    E_IO => "the network is down",
                    E_BUSY => "another ping is under way",
                    _ => "failed",
                });
                return 1;
            }
        }
        if out.line().is_err() {
            return 1;
        }
    }
    code
}
