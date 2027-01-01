// tcplimit CASE: ipd's per-listener limits and reservations
// (tryst/ipd/tcp.tst, `count`, `reserved`, admission), one case a run, on a
// looped link; prints `ok CASE`, or says what went wrong and exits 1.
//
// A loopback connection is two of ipd's entries: the connecting end, which
// is outgoing and counts against no listener, and the accepted end, which
// counts against its port's listener. ipd keeps `NTCP - UNRESERVED` (28) of
// its `NTCP` (32) entries for listeners at most; the cases' limits and counts
// are worked out for those.
//
// A thread has one listener: another `listen` is in its place, and
// `listen(0, 0)` stops it.
//
// - limit: a listener of limit 2 holds one accepted connection and one not
//   yet accepted; a third connect waits until a pair closes.
// - default: a limit of 0 gives 4; a fifth connect waits.
// - reserve: A (20) in a thread and B (8): four connections to B leave 24
//   reserved and 24 free, so a fifth connect anywhere is E_NOSPC; once a pair
//   has gone, one to A is taken.
// - overcommit: beside A's 20, a listen with 9 is refused, and the caller's
//   earlier listener of 4 still takes connections; one with 8 is taken, as
//   the 4 it replaces do not count.
// - release: a listener of 24 stopped, or its thread ended without stopping
//   it, gives its reservation back at once.
// - closing: an accepted end still open counts after the other end has
//   closed.
// - outgoing: an outgoing connection from port P does not count against a
//   listener that later takes P.
// - echo: a SYN to the echo service is taken only when more entries are free
//   than listeners hold back.
// - orphan: a thread that listens again elsewhere leaves its accepted
//   connections counted to nobody; a listener may then take only what the
//   others do not hold back, not entries another listener needs: none when
//   as many are free as the others hold back, one when one more is.

use layout::E_NOSPC;
use layout::LISTEN_DEFAULT;
use layout::NTCP;
use layout::UNRESERVED;
use trystd::env;
use trystd::net;
use trystd::net::Address;
use trystd::net::Connection;
use trystd::net::End;
use trystd::process;
use trystd::thread;
use trystd::time;

const A: Word = 7081;
const B: Word = 7082;
const C: Word = 7083;
const D: Word = 7084;
const ECHO: Word = 7;

// Ticks a connect past a limit is given to come back, as it would if its SYN
// were taken: well over what a loopback handshake takes (a window of segments
// is about a million ticks on this link, tests/tcptimeout.tst), and well
// under the some 15,000,000 a connect sends its SYN again for before it gives
// up (tryst/ipd/tcp.tst, RTO and TRIES), so it is still trying when room is
// made.
const WAIT: Word = 4000000;
// How long, and how many times, to wait for another thread or for ipd to free
// an entry: at most 5,000,000 ticks in all.
const STEP: Word = 100000;
const TRIES: Word = 50;
// How many times a thread that holds a listener waits for the first thread's
// go: at most 30,000,000 ticks, past a WAIT and all of a connect's SYNs.
const PARK: Word = 300;

// A thread has listened; the first thread says go; a thread has stopped; the
// first has seen it stop; a connect aside has come back.
static READY: AtomicWord = AtomicWord::new(0);
static GO: AtomicWord = AtomicWord::new(0);
static STOPPED: AtomicWord = AtomicWord::new(0);
static BACK: AtomicWord = AtomicWord::new(0);
static DONE: AtomicWord = AtomicWord::new(0);
// orphan: a thread has accepted its connections; it listens elsewhere.
static ACCEPTED: AtomicWord = AtomicWord::new(0);
static MOVED: AtomicWord = AtomicWord::new(0);

// What a thread does, with a port and a limit: its argument is all three
// (`start`).
const ASIDE: Word = 0; // connect to the port, and set DONE when it comes back
const HOLD: Word = 1; // listen, and end once told to go
const STOP: Word = 2; // listen, stop once told to go, and end once told of it
const TAKE: Word = 3; // listen, and take one connection
const MOVE: Word = 4; // `move_on`

const STACK: Word = 600; // words of each thread's stack
static mut STACKS: [Word; 1200] = [0; 1200]; // two threads at once

// --- what the cases are made of -----------------------------------------------

// The program fails unless `ok`, what `what` says did not hold.
fn need(ok: bool, what: [Tryte]) {
    if !ok {
        eprintln("tcplimit: {}", what);
        process::exit(1);
    }
}

fn sleep(ticks: Word) { time::sleep_until(time::ticks() + ticks as DWord); }

fn connect(port: Word) -> Result[Connection, Word] {
    net::connect(Address::parse("10.0.0.2").unwrap(), port)
}

fn full[T](r: Result[T, Word]) -> bool {
    match r {
        Err(e) => e == E_NOSPC,
        Ok(_) => false,
    }
}

fn set(flag: AtomicWord) { flag.store(1, Order::Release); }

// Wait for `flag`, a STEP at a time, at most `tries` times.
fn wait_for(flag: AtomicWord, tries: Word, what: [Tryte]) {
    for _ in 0..tries {
        if flag.load(Order::Acquire) != 0 {
            return;
        }
        sleep(STEP);
    }
    need(false, what);
}

// Start a thread that does `what` with `port` and `limit`, on stack `n`, 0 or
// 1.
fn start(what: Word, port: Word, limit: Word, n: Word) -> Word {
    let arg = (what * 65536 + port) * 100 + limit;
    // SAFETY: no case starts a thread on a stack before it has joined the one
    // that had it, and STACKS is a static.
    let tid = unsafe {
        thread::tst_thread(arg, builtin::addr(STACKS[(n + 1) * STACK - 1]) as Word + 3)
    };
    need(tid > 0, "no thread");
    tid
}

fn join(tid: Word) { need(thread::join(tid).unwrap() == 0, "a thread failed"); }

pub fn thread(arg: Word) -> Word {
    let what = arg / 100 / 65536;
    let port = arg / 100 % 65536;
    if what == ASIDE {
        let r = connect(port);
        set(DONE);
        return if r.is_ok() { 0 } else { 1 };
    }
    listen(port, arg % 100);
    if what == MOVE {
        move_on();
    } else if what == TAKE {
        let _taken = net::accept().unwrap();
    } else {
        wait_for(GO, PARK, "no go");
        if what == STOP {
            stop();
            set(STOPPED);
            wait_for(BACK, PARK, "no word back");
        }
    }
    0
}

// Listen on `port`, and say so.
fn listen(port: Word, limit: Word) {
    net::listen(port, limit).unwrap();
    set(READY);
}

// Stop listening.
fn stop() { net::listen(0, 0).unwrap(); }

fn connect_aside(port: Word) -> Word { start(ASIDE, port, 0, 1) }

// The connect aside has not come back after WAIT: its SYN was dropped.
fn still_waiting(what: [Tryte]) {
    sleep(WAIT);
    need(DONE.load(Order::Acquire) == 0, what);
}

// A connection to `port`, which this thread listens on, and its accepted end.
fn pair(port: Word) -> (Connection, (Connection, End)) {
    let client = connect(port).unwrap();
    (client, net::accept().unwrap())
}

fn pairs(port: Word, n: Word) -> Vec[(Connection, (Connection, End))] {
    let mut v: Vec[(Connection, (Connection, End))] = Vec::new();
    for _ in 0..n {
        v.push(pair(port));
    }
    v
}

fn connects(port: Word, n: Word) -> Vec[Connection] {
    let mut v: Vec[Connection] = Vec::new();
    for _ in 0..n {
        v.push(connect(port).unwrap());
    }
    v
}

// --- the cases ----------------------------------------------------------------

fn limit() {
    net::listen(A, 2).unwrap();
    let first = pair(A);
    let _waiting = connect(A).unwrap(); // not accepted: it counts too
    let third = connect_aside(A);
    still_waiting("a third connection got past a limit of 2");
    drop(first);
    join(third);
}

fn by_default() {
    net::listen(A, 0).unwrap();
    let _held = connects(A, LISTEN_DEFAULT);
    connect_aside(A);
    still_waiting("a fifth connection got past the default of 4");
}

fn reserve() {
    let a = start(TAKE, A, 20, 0);
    wait_for(READY, TRIES, "A was not listened on");
    net::listen(B, 8).unwrap();
    let mut held = pairs(B, 4);
    // B counts 4 and holds 4 back, A holds 20 back: 24 reserved, and 24 of
    // the 32 free.
    need(full(connect(A)), "a connect to A took a reserved entry");
    need(full(connect(B)), "a connect to B took a reserved entry");
    drop(held.pop());
    // Once enough of its entries are free: its outgoing end alone gives 25
    // free against 24 reserved (B still counts 4), both give 26 against 25.
    // The new pair may come while the old accepted end lingers: 9 entries at
    // most.
    let mut tries = 0;
    let mut to_a = connect(A);
    while full(to_a) && tries < TRIES {
        tries += 1;
        sleep(STEP);
        to_a = connect(A);
    }
    to_a.unwrap();
    join(a);
}

fn overcommit() {
    let a = start(HOLD, A, 20, 0);
    wait_for(READY, TRIES, "A was not listened on");
    net::listen(B, 4).unwrap();
    need(full(net::listen(C, 9)), "a limit of 9 beside 20 was not refused");
    let _p = pair(B); // the refused listen left B as it was
    need(net::listen(B, 8).is_ok(), "B's old limit counted against its new one");
    set(GO);
    join(a);
}

fn release() {
    // Stopping gives it back at once, while the thread still runs.
    let t = start(STOP, A, 24, 0);
    wait_for(READY, TRIES, "A was not listened on");
    need(full(net::listen(B, 9)), "9 fit beside 24");
    set(GO);
    wait_for(STOPPED, TRIES, "A was not stopped");
    net::listen(B, 9).unwrap();
    stop();
    set(BACK);
    join(t);

    // A thread that ends listening gives it back too (NOTE_ENDED, by the
    // thread's number).
    READY.store(0, Order::Release);
    GO.store(0, Order::Release);
    let t = start(HOLD, A, 24, 0);
    wait_for(READY, TRIES, "A was not listened on again");
    need(full(net::listen(B, 9)), "9 fit beside 24 again");
    set(GO);
    // Ended once join returns, and ipd hears of an end before any call after
    // it (receive takes notices first).
    join(t);
    net::listen(B, 9).unwrap();
}

fn closing() {
    net::listen(A, 1).unwrap();
    let (c, s) = pair(A);
    drop(c); // its FIN goes; the accepted end is still open
    let next = connect_aside(A);
    still_waiting("a connection got in while the accepted end was open");
    drop(s);
    join(next);
}

fn outgoing() {
    net::listen(A, 0).unwrap();
    let (_out, (_s, other)) = pair(A);
    let p = other.port; // the outgoing connection's own port
    let t = start(TAKE, p, 1, 0);
    wait_for(READY, TRIES, "P was not listened on");
    let _in = connect(p).unwrap();
    join(t);
}

fn echo() {
    let a = start(HOLD, A, 20, 0);
    wait_for(READY, TRIES, "A was not listened on");
    net::listen(B, 8).unwrap();
    let mut held = pairs(B, 3);
    // 26 free, 25 reserved: the connect is taken, and leaves 25 free, so the
    // echo service's end of it is not.
    let e = connect_aside(ECHO);
    still_waiting("the echo service took a reserved entry");
    drop(held.pop()); // 27 free, 26 reserved, once both ends have gone
    join(e);
    set(GO);
    join(a);
}

// orphan's thread, which listens on A.
fn move_on() {
    let mut accepted: Vec[(Connection, End)] = Vec::new();
    for _ in 0..6 {
        accepted.push(net::accept().unwrap());
    }
    set(ACCEPTED);
    wait_for(GO, PARK, "no go");
    // In place of A, so A's six accepted ends count to no listener.
    net::listen(D, 17).unwrap();
    set(MOVED);
    wait_for(BACK, PARK, "no word back");
    net::listen(D, 16).unwrap();
    wait_for(DONE, PARK, "B did not take the entry D gave up");
}

fn orphan() {
    let t = start(MOVE, A, 6, 0);
    wait_for(READY, TRIES, "A was not listened on");
    net::listen(B, 1).unwrap();
    let clients = connects(A, 6);
    wait_for(ACCEPTED, TRIES, "A's connections were not accepted");
    let _b = connect(B).unwrap(); // B's one, not accepted
    let aside = connect_aside(B);
    still_waiting("a second connection got past B's limit of 1");
    set(GO);
    wait_for(MOVED, TRIES, "D was not listened on");
    net::listen(B, 4).unwrap();
    // 15 entries in use (six pairs, B's pair, the connect aside's end), 17
    // free; D holds 17 back and B 3, so B may take none: every free entry is
    // D's.
    still_waiting("B took an entry held back for D");
    // D now holds 16 back, with all else as it was: B takes the one over.
    set(BACK);
    join(aside);
    join(t);
    drop(clients);
}

pub fn run(argc: Word, argv: Word) -> Word {
    need(
        NTCP == 32 && UNRESERVED == 4 && LISTEN_DEFAULT == 4,
        "the cases' limits and counts are worked out for other ones",
    );
    let args = env::args(argc, argv);
    let case = args.at(1);
    if case.same("limit") {
        limit();
    } else if case.same("default") {
        by_default();
    } else if case.same("reserve") {
        reserve();
    } else if case.same("overcommit") {
        overcommit();
    } else if case.same("release") {
        release();
    } else if case.same("closing") {
        closing();
    } else if case.same("outgoing") {
        outgoing();
    } else if case.same("echo") {
        echo();
    } else if case.same("orphan") {
        orphan();
    } else {
        need(false, "usage: tcplimit CASE");
    }
    println("ok {}", case);
    0
}
