// tstserve PORT FILE: say http://10.0.0.2:PORT/ on standard output and
// close it, once it listens on PORT; then send FILE as it is to the first
// that connects, after what they send first, and end. What bin/fetch gets
// from a server that need not be a good one.

use trystd::env;
use trystd::fd;
use trystd::fs;
use trystd::io;
use trystd::io::Out;
use trystd::net;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    match serve(net::port(args.at(1)).unwrap(), args.at(2)) {
        Ok(_) => 0,
        Err(e) => -e,
    }
}

fn serve(port: Word, path: [Tryte]) -> Result[(), Word] {
    let file = fs::open(path)?;
    net::listen(port, 0)?;
    let mut out = Out::to(io::STDOUT);
    write(inout out, "http://10.0.0.2:{}/\n", port);
    out.flush()?;
    fd::close(io::STDOUT);
    let (peer, _) = net::accept()?;
    let mut buf: [Tryte; io::CHUNK] = [0; io::CHUNK];
    io::read(peer.fd(), inout buf[..])?;
    io::copy(file.fd(), peer.fd())
}
