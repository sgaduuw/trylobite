// nc HOST PORT: open a TCP connection to port PORT at HOST (an address
// a.b.c.d, or a name to resolve), send it everything standard input
// gives, then print what comes back until the other end closes. nc -l
// PORT: wait for one connection to port PORT and print what it sends
// until it closes. One direction at a time, as there is no waiting on
// two descriptors at once: a peer that answers before it has read
// everything may wait for nc as nc waits for it.
//
// nc -u HOST PORT: send what standard input gives, each read as one
// UDP datagram, and after each print what comes back within a moment.
// nc -u -l PORT: print what each datagram to port PORT carries, until
// killed (Ctrl-C) or output fails.
//
// As Unix's nc. Exit with 0, 1 if the network fails or standard input
// cannot be read or gives what is not octets, and 2 for bad arguments or no IP server.

use layout::DATAGRAM_MAX;
use layout::E_BUSY;
use layout::E_IO;
use layout::E_NOROUTE;
use layout::E_REFUSED;
use layout::E_RESET;
use layout::E_TIMEDOUT;
use trystd::env;
use trystd::io;
use trystd::io::Out;
use trystd::names;
use trystd::net;
use trystd::net::Address;
use trystd::net::Connection;
use trystd::net::Datagram;

// Ticks to wait for what comes back to a datagram.
const WAIT: Word = 200000;
// Octets a connection's read or write moves at a time.
const CHUNK: Word = 1460;

// Why nc stops early: the network failed, standard input gave what cannot
// be sent, or it could not be read, which is not said.
enum Failure { Net(Word), NotOctets, Input }

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let udp = args.count() > 1 && args.at(1).same("-u");
    let first = if udp { 2 } else { 1 };
    if args.count() != first + 2 {
        return usage();
    }
    let host = args.at(first);
    let port = match net::port(args.at(first + 1)) {
        Some(p) => p,
        None => return usage(),
    };
    if !net::is_there() {
        io::eprint("nc: no IP server");
        return 2;
    }
    let done = if host.same("-l") {
        if udp { print_datagrams(port) } else { accept_one(port) }
    } else {
        let to = match names::address(host) {
            Ok(a) => a,
            Err(e) => {
                names::complain("nc", host, e);
                return 1;
            }
        };
        if udp { talk(to, port) } else { connect(to, port) }
    };
    match done {
        Ok(_) => return 0,
        Err(Failure::Net(e)) => failed(e),
        Err(Failure::NotOctets) => io::eprint("nc: the input is not all octets"),
        Err(Failure::Input) => {}
    }
    1
}

fn usage() -> Word {
    io::eprint("usage: nc [-u] HOST PORT, or nc [-u] -l PORT");
    2
}

// Say why the network failed.
fn failed(code: Word) {
    io::eprint(match code {
        E_NOROUTE => "nc: no route there",
        E_TIMEDOUT => "nc: no answer",
        E_IO => "nc: the network is down",
        E_BUSY => "nc: the port is taken",
        E_REFUSED => "nc: connection refused",
        E_RESET => "nc: connection reset",
        _ => "nc: failed",
    });
}

fn net[T](sink r: Result[T, Word]) -> Result[T, Failure] { r.map_err(fn(e) Failure::Net(e)) }

// The next of standard input, to send: how much, 0 at the end.
fn input(inout buf: [Tryte]) -> Result[Word, Failure] {
    let n = io::read(io::STDIN, inout buf).map_err(fn(_) Failure::Input)?;
    if net::are_octets(buf[..n]) { Ok(n) } else { Err(Failure::NotOctets) }
}

// Write to standard output: false once that fails, which ends nc well, as
// a closed pipe is no news.
fn print_all(octets: [Tryte]) -> bool { io::write_all(io::STDOUT, octets).is_ok() }

fn print_datagrams(port: Word) -> Result[(), Failure] {
    net(net::bind(port))?;
    let mut got = Datagram::new();
    loop {
        net(got.receive(0))?;
        if !print_all(got.data()) {
            return Ok(());
        }
    }
}

fn talk(to: Address, port: Word) -> Result[(), Failure] {
    net(net::bind(0))?;
    let mut buf: [Tryte; DATAGRAM_MAX] = [0; DATAGRAM_MAX];
    let mut got = Datagram::new();
    loop {
        let n = input(inout buf[..])?;
        if n == 0 {
            return Ok(());
        }
        net(net::send(to, port, buf[..n]))?;
        if got.receive(WAIT).is_ok() {
            print_all(got.data());
        }
    }
}

// Print what `peer` gives until its end.
fn drain(peer: Connection) -> Result[(), Failure] {
    let mut buf: [Tryte; CHUNK] = [0; CHUNK];
    loop {
        let n = net(io::read(peer.fd(), inout buf[..]))?;
        if n == 0 || !print_all(buf[..n]) {
            return Ok(());
        }
    }
}

fn accept_one(port: Word) -> Result[(), Failure] {
    net(net::listen(port, 0))?;
    let (peer, _) = net(net::accept())?;
    net(net::listen(0, 0))?;
    drain(peer)
}

fn connect(to: Address, port: Word) -> Result[(), Failure] {
    let peer = net(net::connect(to, port))?;
    let mut buf: [Tryte; CHUNK] = [0; CHUNK];
    loop {
        let n = input(inout buf[..])?;
        if n == 0 {
            break;
        }
        net(io::write_all(peer.fd(), buf[..n]))?;
    }
    net(peer.end_writing())?;
    drain(peer)
}
