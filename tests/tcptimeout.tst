// tcptimeout: IO_TIMEOUT, a connection's time limits, on a looped link
// (docs/kernel.md, The network). A read with a limit that sees no data times
// out and leaves the connection as it was; a write with a limit whose peer
// stops reading answers how much went in, then times out, while one whose
// peer keeps reading goes on past its limit, as each part that goes in starts
// the wait again; a negative limit, or IO_TIMEOUT to a server that does not
// know it, is refused; and a limit taken away waits for ever again. One line
// per check, then ok.
//
// A limit counts ticks of the time CSR, a microsecond each by convention but
// steps of the machine, which ipd's own work spends too: sending one window
// of segments takes about a million ticks on this link, so a limit shorter
// than that can pass before ipd sees an acknowledgement that is already on
// its way.

use layout::E_INVAL;
use layout::E_TIMEDOUT;
use layout::IO_TIMEOUT;
use layout::SYS_IOCALL;
use trystd::fs;
use trystd::io;
use trystd::net;
use trystd::net::Address;
use trystd::net::Connection;
use trystd::process;
use trystd::thread;
use trystd::time;

const PORT: Word = 7072;
// More than the two rings of a looped connection hold, the writer's and the
// reader's (ipd's TBUF each), so the write waits.
const BIG: Word = 400000;
// Partial writes after the first before one must time out.
const TRIES: Word = 4;
// The write limit while the peer reads: well over the ticks ipd spends
// sending a window.
const DRAIN_LIMIT: Word = 2000000;
// What the reader takes at a time, and the ticks it waits after each: a
// quarter of DRAIN_LIMIT, so each part of the write goes in well within the
// limit. The write ends only once all but what the two rings hold has been
// read, at least 12 pieces and their pauses, some 6,000,000 ticks, three
// limits, however fast ipd moves them. Ticks, as the limit counts.
const PIECE: Word = 19683;
const PACE: Word = 500000;

const STACK: Word = 600; // words of the thread's stack
static mut STACKS: [Word; STACK] = [0; STACK]; // one thread at a time
const LATE: Word = 100; // the late writer's argument: this and its descriptor

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

// The program fails unless `ok`, what `what` says did not hold.
fn need(ok: bool, what: [Tryte]) {
    if !ok {
        eprintln("tcptimeout: {}", what);
        process::exit(1);
    }
}

// `n` trytes of 0, from the heap: in a static they would be in the file too.
fn zeros(n: Word) -> Vec[Tryte] {
    let mut v: Vec[Tryte] = Vec::new();
    for _ in 0..n {
        v.push(0);
    }
    v
}

fn sleep(ticks: Word) { time::sleep_until(time::ticks() + ticks as DWord); }

// A connection to the port this listens on, and its accepted end.
fn pair() -> (Connection, Connection) {
    let client = net::connect(Address::parse("10.0.0.2").unwrap(), PORT).unwrap();
    let (server, _) = net::accept().unwrap();
    (client, server)
}

fn timed_out(r: Result[Word, Word]) -> bool {
    match r {
        Err(e) => e == E_TIMEDOUT,
        Ok(_) => false,
    }
}

// IO_TIMEOUT on descriptor `fd` itself, as the kernel takes it.
fn raw_timeout(fd: Word, read: Word) -> Word {
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_IOCALL, fd, IO_TIMEOUT, read, 0, 0) }
}

fn start(arg: Word) -> Word {
    // SAFETY: the one thread there is at a time has the stack, a static: the
    // first is joined before the second starts.
    unsafe { thread::tst_thread(arg, builtin::addr(STACKS[STACK - 1]) as Word + 3) }
}

// With a descriptor, read it to its end, slowly: how much came. With LATE and
// one, write to it after a while.
pub fn thread(arg: Word) -> Word {
    if arg >= LATE {
        sleep(500000);
        io::write_all(arg - LATE, "y").unwrap();
        return 0;
    }
    let mut buf = zeros(PIECE);
    let mut got = 0;
    loop {
        let n = io::read(arg, inout buf[..]).unwrap();
        if n == 0 {
            return got;
        }
        got += n;
        sleep(PACE);
    }
}

pub fn run(_argc: Word, _argv: Word) -> Word {
    net::listen(PORT, 0).unwrap();
    let (client, server) = pair();
    let mut b: [Tryte; 1] = [0];

    // read: nothing comes in time; what comes later is still read.
    client.set_limits(200000, 0).unwrap();
    need(timed_out(io::read(client.fd(), inout b[..])), "read did not time out");
    println("read timed out");
    io::write_all(server.fd(), "x").unwrap();
    need(io::read(client.fd(), inout b[..]).unwrap() == 1, "read after");
    println("read after: {}", b[..]);

    // write: the peer never reads, so some goes in, then none. How much each
    // write gets in depends on how far the writer's ring has drained into the
    // reader's when its limit passes (a lost segment waits an RTO), so writes
    // go on, each partial, until one times out: the two rings hold less than
    // BIG, so a few do.
    let big = zeros(BIG);
    let (writer, _deaf) = pair();
    writer.set_limits(0, 300000).unwrap();
    let partial = fn(r: Result[Word, Word]) r.map(fn(n) 0 < n && n < BIG).unwrap_or(false);
    need(partial(io::write_some(writer.fd(), big[..])), "write was not partial");
    println("write partial");
    let mut tries = 0;
    loop {
        let r = io::write_some(writer.fd(), big[..]);
        if timed_out(r) {
            break;
        }
        tries += 1;
        need(partial(r) && tries < TRIES, "write did not time out");
    }
    println("write timed out");

    drain(big[..]);

    // raw: a negative limit, and a server that does not take IO_TIMEOUT.
    need(raw_timeout(client.fd(), -1) == E_INVAL, "negative limit taken");
    println("negative refused");
    let file = fs::open("/bin/tcptimeout").unwrap();
    need(raw_timeout(file.fd(), 1000) == E_INVAL, "file took IO_TIMEOUT");
    println("file refused");

    // none: the read limit taken away, a read waits past it.
    client.set_limits(0, 0).unwrap();
    let late = start(LATE + server.fd());
    let got = io::read(client.fd(), inout b[..]);
    need(got.unwrap() == 1 && b[0] == 'y', "read after none");
    println("none waits");
    thread::join(late).unwrap();

    println("ok");
    0
}

// The peer reads all it gets, a piece at a time with a pause after each, so
// the write goes on for several limits, every part that goes in starting the
// wait again. The pauses, not ipd's speed, make it last; one that ended
// within a single limit would show nothing.
fn drain(big: [Tryte]) {
    let (writer, reader) = pair();
    writer.set_limits(0, DRAIN_LIMIT).unwrap();
    let tid = start(reader.fd());
    let begun = time::ticks();
    let wrote = io::write_some(writer.fd(), big[..]).unwrap();
    need(wrote == BIG, "write to a reader stopped");
    need(time::ticks() - begun > DRAIN_LIMIT as DWord, "write to a reader within one limit");
    drop(writer);
    need(thread::join(tid).unwrap() == BIG, "reader got less");
    println("write drained");
}
