// ifconfig [ADDRESS/PREFIX [GATEWAY]]: say the IP server's address, the
// length of its network prefix, its gateway and the name server that
// resolvers ask, as
//
//   inet 10.0.0.2/24 gateway 10.0.0.1 nameserver 10.0.0.3
//
// or set the first three: the gateway stays as it was if none is
// given, and 0.0.0.0 means none. ifconfig nameserver ADDRESS sets the
// name server, 0.0.0.0 for none. Exit with 0, 1 if the server refuses,
// and 2 for bad arguments or no IP server.

use trystd::env;
use trystd::io;
use trystd::io::Out;
use trystd::net;
use trystd::net::Address;
use trystd::net::Config;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count() > 3 {
        return usage();
    }
    if !net::is_there() {
        io::eprint("ifconfig: no IP server");
        return 2;
    }
    if args.count() == 3 && args.at(1).same("nameserver") {
        return match Address::parse(args.at(2)) {
            Some(server) => done(net::set_nameserver(server.given())),
            None => usage(),
        };
    }
    let mut c = match net::config() {
        Ok(c) => c,
        Err(_) => {
            io::eprint("ifconfig: the IP server failed");
            return 1;
        }
    };
    if args.count() < 2 {
        return say(c);
    }
    let first = args.at(1);
    let slash = match first.position(fn(t) t == '/') {
        Some(i) => i,
        None => return usage(),
    };
    c.address = match Address::parse(first[..slash]) {
        Some(a) => a,
        None => return usage(),
    };
    c.prefix = match env::number(first[slash + 1..], 10, 2).filter(fn(n) n <= 32) {
        Some(n) => n,
        None => return usage(),
    };
    if args.count() == 3 {
        c.gateway = match Address::parse(args.at(2)) {
            Some(g) => g.given(),
            None => return usage(),
        };
    }
    done(net::set_config(c))
}

fn say(c: Config) -> Word {
    let mut out = Out::to(io::STDOUT);
    write(inout out, "inet {}/{} gateway ", c.address, c.prefix);
    or_none(inout out, c.gateway);
    out.str(" nameserver ");
    or_none(inout out, net::nameserver().unwrap_or(None));
    if out.line().is_ok() { 0 } else { 1 }
}

fn or_none(inout out: Out, a: Option[Address]) {
    match a {
        Some(a) => write(inout out, "{}", a),
        None => out.str("none"),
    }
}

fn done(set: Result[(), Word]) -> Word {
    if set.is_ok() {
        return 0;
    }
    io::eprint("ifconfig: the IP server refused");
    1
}

fn usage() -> Word {
    io::eprint("usage: ifconfig [ADDRESS/PREFIX [GATEWAY]], or ifconfig nameserver ADDRESS");
    2
}
