// tcpmany: more connections at once than ipd used to hold (eight
// entries). Six loopback connections from one process, all accepted
// before any is closed: twelve entries, since each is two. A tryte goes
// over each and comes back.

use trystd::io;
use trystd::net;
use trystd::net::Address;
use trystd::net::Connection;

const PORT: Word = 7071;
const N: Word = 6;

pub fn run(_argc: Word, _argv: Word) -> Word {
    let here = Address::parse("10.0.0.2").unwrap();
    net::listen(PORT, N).unwrap();
    let mut mine: Vec[Connection] = Vec::new();
    let mut theirs: Vec[Connection] = Vec::new();
    // Connects and accepts go one at a time, so the Nth of each are a pair.
    for _ in 0..N {
        mine.push(net::connect(here, PORT).unwrap());
        let (peer, _) = net::accept().unwrap();
        theirs.push(peer);
    }
    // All twelve are open: a tryte each way over every pair.
    for i in 0..N {
        pass(mine[i].fd(), theirs[i].fd(), 'a' + i as Tryte);
        pass(theirs[i].fd(), mine[i].fd(), 'a' + i as Tryte);
    }
    println("ok {}", N);
    0
}

// `t`, written to `out`, is what comes from `input`.
fn pass(out: Word, input: Word, t: Tryte) {
    io::write_all(out, [t][..]).unwrap();
    let mut got: [Tryte; 1] = [0];
    assert(io::read(input, inout got[..]).unwrap() == 1 && got[0] == t);
}
