// tcpthreads: threads of one process each waiting in a TCP read at once,
// on a looped link. ipd keeps one held call per calling thread
// (tryst/ipd/held.tst), so three reads wait together and each gets its own
// text while the others wait. First three client threads read what the
// first thread, accepting, writes to their connections; then three server
// threads read accepted connections that the first thread, the client side,
// writes to. Three connections at a time: each takes two of ipd's entries.

use trystd::io;
use trystd::net;
use trystd::net::Address;
use trystd::net::Connection;
use trystd::thread;

const PORT: Word = 7070;
const N: Word = 3;
const STACK: Word = 600; // words of each thread's stack
const SERVER: Word = 100; // a server thread's argument: this and its descriptor

static mut STACKS: [Word; 1800] = [0; 1800]; // N * STACK

fn start(arg: Word, n: Word) -> Word {
    // SAFETY: thread n alone uses its part of STACKS, a static, until it is
    // joined in `report`, before another gets it.
    unsafe { thread::tst_thread(arg, builtin::addr(STACKS[(n + 1) * STACK - 1]) as Word + 3) }
}

// What the thread was told, a number.
pub fn thread(arg: Word) -> Word {
    if arg >= SERVER {
        return told(arg - SERVER, "to ");
    }
    let c = connect();
    // Who this is, as the accepts come in no order of ours.
    say(c.fd(), "", arg);
    told(c.fd(), "to ")
}

fn connect() -> Connection {
    net::connect(Address::parse("10.0.0.2").unwrap(), PORT).unwrap()
}

fn say(fd: Word, before: [Tryte], n: Word) {
    io::write_all(fd, format("{}{}\n", before, n)[..]).unwrap();
}

// The number `say` sent after `before`, and nothing else on its line.
fn told(fd: Word, before: [Tryte]) -> Word {
    for t in before {
        assert(one(fd) == t);
    }
    let n = one(fd) as Word - '0' as Word;
    assert(one(fd) == '\n');
    n
}

fn one(fd: Word) -> Tryte {
    let mut got: [Tryte; 1] = [0];
    assert(io::read(fd, inout got[..]).unwrap() == 1);
    got[0]
}

// Print what the threads read, in thread order, then ok: each its own.
fn report(tids: [Word]) {
    for i in tids.indices() {
        let n = thread::join(tids[i]).unwrap();
        println("to {}", n);
        assert(n == i + 1);
    }
    println("ok");
}

pub fn run(_argc: Word, _argv: Word) -> Word {
    net::listen(PORT, 0).unwrap();
    let mut tids = [0; 3];

    // Clients wait in reads, this thread accepts and answers.
    for i in 0..N {
        tids[i] = start(i + 1, i);
    }
    let mut accepted: Vec[Connection] = Vec::new();
    let mut who = [0; 3];
    for i in 0..N {
        let (c, _) = net::accept().unwrap();
        who[i] = told(c.fd(), "");
        accepted.push(c);
    }
    for i in 0..N {
        let last = N - 1 - i;
        say(accepted[last].fd(), "to ", who[last]);
    }
    report(tids[..]);
    drop(accepted);

    // Servers wait in reads, this thread, the client side, answers.
    // Connects and accepts go one at a time, so the Nth of each are a pair.
    let mut mine: Vec[Connection] = Vec::new();
    let mut theirs: Vec[Connection] = Vec::new(); // open until all have read
    for i in 0..N {
        mine.push(connect());
        let (c, _) = net::accept().unwrap();
        tids[i] = start(SERVER + c.fd(), i);
        theirs.push(c);
    }
    for i in 0..N {
        let last = N - 1 - i;
        say(mine[last].fd(), "to ", last + 1);
    }
    report(tids[..]);
    0
}
