// tstname FILE: a name server for one query, on UDP port 53, whose answer
// is the query's number and then FILE as it is. What the resolver of
// tryst/trystd/names.tst gets from a server that need not be a good one.

use octets::field;
use trystd::env;
use trystd::fs;
use trystd::io;
use trystd::net;
use trystd::net::Address;
use trystd::net::Datagram;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    match serve(args.at(1)) {
        Ok(_) => 0,
        Err(e) => -e,
    }
}

fn serve(path: [Tryte]) -> Result[(), Word] {
    let file = fs::open(path)?;
    net::bind(53)?;
    let mut query = Datagram::new();
    query.receive(0)?;
    let mut reply = Vec::of(query.data()[..2]);
    io::read_to_end(file.fd(), inout reply)?;
    // The resolver numbers its query by the port it asks from.
    let port = field::get_n(query.data(), 0, 2).word();
    net::send(Address::parse("10.0.0.2").unwrap(), port, reply[..])
}
