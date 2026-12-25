// tstspoof: a name server for one query, on UDP port 53, that first sends
// two answers the resolver must not take, 6.6.6.6 under another number and
// 7.7.7.7 from another port, and then its own, 1.2.3.4.

use octets::field;
use octets::u32::U32;
use trystd::net;
use trystd::net::Address;
use trystd::net::Datagram;

pub fn run(argc: Word, argv: Word) -> Word {
    match serve() {
        Ok(_) => 0,
        Err(e) => -e,
    }
}

fn serve() -> Result[(), Word] {
    net::bind(53)?;
    let mut query = Datagram::new();
    query.receive(0)?;
    // The resolver numbers its query by the port it asks from.
    let id = field::get_n(query.data(), 0, 2).word();
    answer(id, id + 1, [6, 6, 6, 6])?;
    net::bind(54)?;
    answer(id, id, [7, 7, 7, 7])?;
    net::bind(53)?;
    answer(id, id, [1, 2, 3, 4])
}

// Send `port` the answer numbered `id`: no question, and one address.
fn answer(port: Word, id: Word, a: [Tryte; 4]) -> Result[(), Word] {
    let mut m: [Tryte; 27] = [
        0, 0, 129, 128, 0, 0, 0, 1, 0, 0, 0, 0,
        0, 0, 1, 0, 1, 0, 0, 0, 1, 0, 4, a[0], a[1], a[2], a[3],
    ];
    field::put_n(inout m[..], 0, U32::wrap(id), 2);
    net::send(Address::parse("10.0.0.2").unwrap(), port, m[..])
}
