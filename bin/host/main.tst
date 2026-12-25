// host NAME [SERVER]: say the IPv4 addresses of the host NAME, one line
// each, as
//
//   example.org has address 93.184.215.14
//
// asking the IP server's name server (IP_NAMESERVER), or the one at
// address SERVER, as Unix's host does. Exit with 0, 1 if the name has
// no address or the lookup failed, and 2 for bad arguments or no IP
// server.

use trystd::env;
use trystd::io;
use trystd::io::Out;
use trystd::names;
use trystd::net;
use trystd::net::Address;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count() != 2 && args.count() != 3 {
        return usage();
    }
    let server = if args.count() == 3 { Address::parse(args.at(2)) } else { None };
    if args.count() == 3 && server.is_none() {
        return usage();
    }
    if !net::is_there() {
        io::eprint("host: no IP server");
        return 2;
    }
    let name = args.at(1);
    let found = match server {
        Some(s) => names::lookup_at(name, s),
        None => names::lookup(name),
    };
    match found {
        Ok(addresses) => {
            let mut out = Out::to(io::STDOUT);
            for a in addresses[..] {
                write(inout out, "{} has address {}\n", name, a);
            }
            if out.flush().is_ok() { 0 } else { 1 }
        }
        Err(e) => {
            names::complain("host", name, e);
            1
        }
    }
}

fn usage() -> Word {
    io::eprint("usage: host NAME [SERVER]");
    2
}
