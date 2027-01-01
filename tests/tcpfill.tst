// tcpfill PORT N TICKS, tcpfill hold PORT LIMIT TICKS: what a listener with
// a limit lets in, and what that leaves for others (ipd's per-listener
// limits, tryst/ipd/tcp.tst), on a looped link.
//
// Fill opens N connections to PORT, at most MOST, each from a thread of its
// own, and sends nothing on them. After TICKS ticks it prints `in K of N`, K
// the connects that came back with a connection (a connect past the
// listener's limit has its SYN dropped, and goes on trying), then listens on
// a port nobody else uses with a limit of 1, connects to it and prints
// `other ok`: a listener that is full does not stop another one. It exits 0
// at once, without waiting for the connects still trying; ending the process
// ends their threads. The threads that got in keep their connections open
// until then, so that the room they take is not given back.
//
// Hold listens on PORT with LIMIT, prints `held`, and sleeps TICKS ticks,
// for a test that needs ipd's reservations used up.

use layout::E_REFUSED;
use trystd::env;
use trystd::net;
use trystd::net::Address;
use trystd::net::Connection;
use trystd::thread;
use trystd::time;

const OTHER: Word = 7090; // the port of the listener that has room
// How long a thread that has its connection sleeps, over and over, until
// the process ends.
const KEEP: Word = 1000000;

// How long, and how many times, to wait for a server to listen: at most
// 10,000,000 ticks in all.
const STEP: Word = 100000;
const TRIES: Word = 100;

const MOST: Word = 4;
const STACK: Word = 600; // words of each thread's stack
static mut STACKS: [Word; 2400] = [0; 2400]; // MOST * STACK

// Connects that came back with a connection.
static IN: AtomicWord = AtomicWord::new(0);

// Connect to port `arg`, and keep the connection.
pub fn thread(arg: Word) -> Word {
    let conn = connect(arg);
    if conn.is_ok() {
        IN.fetch_add(1, Order::AcqRel);
    }
    loop {
        sleep(KEEP);
    }
}

fn sleep(ticks: Word) { time::sleep_until(time::ticks() + ticks as DWord); }

fn here() -> Address { Address::parse("10.0.0.2").unwrap() }

// A connect to `port`, tried again while nothing listens there yet: the
// server a test starts beside tcpfill may not be listening when it starts. A
// SYN dropped for a limit is not that, and waits in connect.
fn connect(port: Word) -> Result[Connection, Word] {
    for _ in 0..TRIES {
        match net::connect(here(), port) {
            Err(E_REFUSED) => sleep(STEP),
            r => return r,
        }
    }
    net::connect(here(), port)
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let hold = args.at(1).same("hold");
    let first = if hold { 2 } else { 1 };
    let number = fn(i: Word) parse_word(args.at(first + i)).unwrap();
    if hold {
        net::listen(number(0), number(1)).unwrap();
        println("held");
        sleep(number(2));
    } else {
        fill(number(0), number(1), number(2));
    }
    0
}

fn fill(port: Word, n: Word, ticks: Word) {
    assert(n <= MOST);
    for k in 0..n {
        // Never joined: a connect that is refused does not come back.
        // SAFETY: thread k alone uses its part of STACKS, which is a static.
        let tid = unsafe {
            thread::tst_thread(port, builtin::addr(STACKS[(k + 1) * STACK - 1]) as Word + 3)
        };
        assert(tid > 0);
    }
    sleep(ticks);
    println("in {} of {}", IN.load(Order::Acquire), n);
    net::listen(OTHER, 1).unwrap();
    let _client = net::connect(here(), OTHER).unwrap();
    println("other ok");
}
