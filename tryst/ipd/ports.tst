// UDP's state, the part of udp.tst that needs no kernel: each process's
// port and the receive it waits in, the datagrams kept for later receives
// (where in window 2 they are is udp.tst's), the send that waits for ARP,
// and the search for a free port. udp.tst holds one, inside the server's
// record, and does the copies, replies and frames around it.
//
// A module of udp's, but one that names nothing of the server's root, so
// that tests.tst can hold it as its own and run its tests with no kernel,
// as frame.tst's are. For that a time is a type parameter, `T`: the
// server's is lib.tst's Time, and the tests' a Word. The table needs only
// to compare two and copy them.

use frame::field;
use layout::E_BUSY;
use layout::E_INVAL;
use layout::NPROC;
use octets::u32::U32;

// The first port bind(0) and a connect try, and the ports there are: a
// search goes from EPHEMERAL up, below PORTS. udp.tst gives these to the
// other modules, as the Rust's udp.rs did.
pub const EPHEMERAL: Word = 49152;
pub const PORTS: Word = 65536;
// How many ports a search from EPHEMERAL has to try.
pub const EPHEMERALS: Word = PORTS - EPHEMERAL;

// How many datagrams are kept at once, at most.
pub const SLOTS: Word = 10;

// The port the search tries after `p`: on up, below PORTS, and round to
// EPHEMERAL again. U32 has no order, so the bound is a Word's compare.
pub fn next_port(p: U32) -> U32 {
    let next = p.wrapping_add(field(1));
    if next.word() < PORTS { next } else { field(EPHEMERAL) }
}

// A receive held until a datagram comes: the caller's buffer, which any
// datagram fits, and when it runs out of time (None: never).
#[derive(Copy, Clone)]
pub struct Recv[T] {
    pub buf: Word,
    pub dead: Option[T],
}

// A process's port (0 for none) and the receive it waits in.
#[derive(Copy, Clone)]
struct Proc[T] {
    port: U32,
    recv: Option[Recv[T]],
}

impl[T: Copy] Proc[T] {
    fn none() -> Proc[T] {
        Proc { port: field(0), recv: None }
    }
}

// A kept datagram: whose (None: the slot is free), how long, and its
// number, the oldest's the least: a count of the datagrams kept, which
// wraps, as the Rust's u32 usize did, after 2^32 of them.
#[derive(Copy, Clone)]
struct Slot {
    owner: Option[Word],
    len: Word,
    seq: Word,
}

impl Slot {
    fn free() -> Slot {
        Slot { owner: None, len: 0, seq: 0 }
    }
}

// The send that waits for ARP: whose, its buffer and length, the hop
// asked about and when it gives up.
#[derive(Copy, Clone)]
pub struct Waiting[T] {
    pub pid: Word,
    pub buf: Word,
    pub n: Word,
    pub hop: U32,
    pub dead: T,
}

pub struct Ports[T] {
    procs: [Proc[T]; NPROC], // by process number
    held: Word,              // receives waiting: those with a recv
    slots: [Slot; SLOTS],
    next: Word,              // the next kept datagram's number
    send: Option[Waiting[T]],
}

// The earlier of two times, either of which may be none: lib.tst's
// earliest, which this module cannot name.
fn first[T: Copy + Ord](a: Option[T], b: Option[T]) -> Option[T] {
    match a {
        Some(x) => match b {
            Some(y) => Some(if y < x { y } else { x }),
            None => a,
        },
        None => b,
    }
}

impl[T: Copy + Ord] Ports[T] {
    // Every process with no port, no receive waiting and nothing kept,
    // and no send waiting, written in place: the record in the heap
    // (lib.tst's server()) is too large to make on the stack and copy.
    pub fn init(inout self) {
        for p in 0..NPROC {
            self.procs[p] = Proc::none();
        }
        self.held = 0;
        for k in 0..SLOTS {
            self.slots[k] = Slot::free();
        }
        self.next = 0;
        self.send = None;
    }

    // Process `p`'s port, 0 for none.
    pub fn port(self, p: Word) -> U32 {
        self.procs[p].port
    }

    // Whose port `port` is; port 0 is nobody's.
    pub fn owner(self, port: U32) -> Option[Word] {
        if port == field(0) {
            return None;
        }
        for p in 0..NPROC {
            if self.procs[p].port == port {
                return Some(p);
            }
        }
        None
    }

    // The receive process `p` waits in, which waits no more.
    pub fn take(inout self, p: Word) -> Option[Recv[T]] {
        let r = self.procs[p].recv;
        if r.is_some() {
            self.procs[p].recv = None;
            self.held -= 1;
        }
        r
    }

    // Process `p` has no port now, no receive waiting, and nothing kept.
    pub fn unbind(inout self, p: Word) {
        self.procs[p].port = field(0);
        self.take(p);
        for k in 0..SLOTS {
            if self.slots[k].owner == Some(p) {
                self.slots[k].owner = None;
            }
        }
    }

    // bind(port) for process `me`, a process's number: give it `port`, or
    // with 0 a free one, in place of any it had: the port, or E_INVAL or
    // E_BUSY. `ephem` is where the search for a free one goes on from.
    pub fn bind(inout self, inout ephem: U32, me: Word, port: Word) -> Word {
        // One of 32 bits, below PORTS: 0 to PORTS - 1.
        if port < 0 || port >= PORTS {
            return E_INVAL;
        }
        let port = if port == 0 {
            match self.free(inout ephem) {
                Some(p) => p,
                None => return E_BUSY, // every one is taken
            }
        } else {
            let port = field(port);
            match self.owner(port) {
                Some(o) => if o != me {
                    return E_BUSY;
                },
                None => {}
            }
            port
        };
        self.unbind(me); // its old port, and what came to it
        self.procs[me].port = port;
        port.word()
    }

    // A port from EPHEMERAL up that nobody has, the search going on from
    // where the last left off; None if every one is taken.
    fn free(self, inout ephem: U32) -> Option[U32] {
        for _ in 0..EPHEMERALS {
            let p = ephem;
            ephem = next_port(p);
            if self.owner(p).is_none() {
                return Some(p);
            }
        }
        None
    }

    // Hold a receive for process `p`, into `buf`, until `dead` (None:
    // for ever), in place of any it held.
    pub fn hold(inout self, p: Word, buf: Word, dead: Option[T]) {
        if self.procs[p].recv.is_none() {
            self.held += 1;
        }
        self.procs[p].recv = Some(Recv { buf: buf, dead: dead });
    }

    // Whether any receive is held: with none there is nothing to look
    // for when the time comes.
    pub fn holding(self) -> bool {
        self.held > 0
    }

    // Whether process `p`'s receive has run out of time at `now`: then it
    // waits no more.
    pub fn due(inout self, p: Word, now: T) -> bool {
        let out = match self.procs[p].recv {
            Some(r) => match r.dead {
                Some(t) => t <= now,
                None => false,
            },
            None => false,
        };
        if out {
            self.take(p);
        }
        out
    }

    // The slot of the oldest datagram kept for process `p`.
    pub fn oldest(self, p: Word) -> Option[Word] {
        let mut best: Option[Word] = None;
        for k in 0..SLOTS {
            if self.slots[k].owner == Some(p) {
                let older = match best {
                    Some(b) => self.slots[k].seq < self.slots[b].seq,
                    None => true,
                };
                if older {
                    best = Some(k);
                }
            }
        }
        best
    }

    // Keep a datagram of `len` octets for process `p`'s next receive, in
    // a free slot: the slot, or None with none free, and it is dropped.
    pub fn keep(inout self, p: Word, len: Word) -> Option[Word] {
        for k in 0..SLOTS {
            if self.slots[k].owner.is_none() {
                self.slots[k] = Slot { owner: Some(p), len: len, seq: self.next };
                self.next = U32::wrap(self.next + 1).word();
                return Some(k);
            }
        }
        None
    }

    // The length of the datagram kept in slot `k`.
    pub fn kept(self, k: Word) -> Word {
        self.slots[k].len
    }

    // The datagram in slot `k` has been given: the slot is free.
    pub fn given(inout self, k: Word) {
        self.slots[k].owner = None;
    }

    // The send that waits for ARP.
    pub fn sending(self) -> Option[Waiting[T]] {
        self.send
    }

    // Make `w` the send that waits for ARP, or with None, none.
    pub fn wait_send(inout self, w: Option[Waiting[T]]) {
        self.send = w;
    }

    // The send that waits for ARP, if its time is up at `now`: then it
    // waits no more.
    pub fn send_due(inout self, now: T) -> Option[Waiting[T]] {
        let w = self.send; // a copy, so that the field may change
        match w {
            Some(s) => if s.dead <= now {
                self.send = None;
                return w;
            },
            None => {}
        }
        None
    }

    // Process `p` has ended: its port, receive, kept datagrams and any
    // send waiting for ARP go with it.
    pub fn ended(inout self, p: Word) {
        self.unbind(p);
        let mine = match self.send {
            Some(w) => w.pid == p,
            None => false,
        };
        if mine {
            self.send = None;
        }
    }

    // The earliest time anything here waits for: the send's ARP wait and
    // each receive's time limit.
    pub fn earliest(self) -> Option[T] {
        let mut t = match self.send {
            Some(w) => Some(w.dead),
            None => None,
        };
        if self.held > 0 {
            for p in 0..NPROC {
                match self.procs[p].recv {
                    Some(r) => t = first(t, r.dead),
                    None => {}
                }
            }
        }
        t
    }
}

// A table as init leaves it, for the tests: on the test's stack, which
// holds it, where the server's would not.
fn fresh() -> Ports[Word] {
    let mut t = Ports {
        procs: [Proc[Word]::none(); NPROC],
        held: 0,
        slots: [Slot::free(); SLOTS],
        next: 0,
        send: None,
    };
    t.init();
    t
}

#[test]
fn next_port_counts_up_and_wraps_to_ephemeral() {
    assert_eq(next_port(field(EPHEMERAL)).word(), EPHEMERAL + 1);
    assert_eq(next_port(field(7)).word(), 8);
    assert_eq(next_port(field(PORTS - 2)).word(), PORTS - 1);
    assert_eq(next_port(field(PORTS - 1)).word(), EPHEMERAL);
    assert_eq(EPHEMERALS, 16384);
}

#[test]
fn bind_takes_a_port_in_range_and_gives_it() {
    let mut t = fresh();
    let mut e = field(EPHEMERAL);
    assert_eq(t.bind(inout e, 3, -1), E_INVAL);
    assert_eq(t.bind(inout e, 3, PORTS), E_INVAL);
    assert_eq(t.port(3).word(), 0); // a refusal binds nothing
    assert_eq(t.bind(inout e, 3, PORTS - 1), PORTS - 1);
    assert_eq(t.bind(inout e, 4, 53), 53);
    assert_eq(t.owner(field(53)).unwrap(), 4);
    assert_eq(t.owner(field(PORTS - 1)).unwrap(), 3);
    assert(t.owner(field(54)).is_none());
    assert(t.owner(field(0)).is_none()); // port 0 is nobody's
    assert_eq(e.word(), EPHEMERAL); // a named port leaves the search be
}

#[test]
fn a_port_another_has_is_busy_and_ones_own_is_not() {
    let mut t = fresh();
    let mut e = field(EPHEMERAL);
    assert_eq(t.bind(inout e, 1, 68), 68);
    assert_eq(t.bind(inout e, 2, 68), E_BUSY);
    assert_eq(t.port(2).word(), 0);
    // Its own port again: bound afresh, and what was kept for it goes.
    t.keep(1, 30);
    assert_eq(t.bind(inout e, 1, 68), 68);
    assert(t.oldest(1).is_none());
    // A new port in place of the old: the old is free for another.
    assert_eq(t.bind(inout e, 1, 69), 69);
    assert_eq(t.bind(inout e, 2, 68), 68);
    assert_eq(t.owner(field(69)).unwrap(), 1);
}

#[test]
fn bind_zero_walks_on_from_the_last_and_skips_ports_taken() {
    let mut t = fresh();
    let mut e = field(EPHEMERAL);
    assert_eq(t.bind(inout e, 5, EPHEMERAL + 1), EPHEMERAL + 1);
    assert_eq(t.bind(inout e, 6, 0), EPHEMERAL);
    assert_eq(e.word(), EPHEMERAL + 1);
    // The next is taken: the one after, and the search is past both.
    assert_eq(t.bind(inout e, 7, 0), EPHEMERAL + 2);
    assert_eq(e.word(), EPHEMERAL + 3);
    // From the last port, round to EPHEMERAL, which process 6 still has.
    e = field(PORTS - 1);
    assert_eq(t.bind(inout e, 8, 0), PORTS - 1);
    assert_eq(t.bind(inout e, 9, 0), EPHEMERAL + 3);
    assert_eq(e.word(), EPHEMERAL + 4);
}

#[test]
fn bind_zero_passes_a_run_of_ports_taken() {
    let mut t = fresh();
    // Every process holds one of the first NPROC ports, process 0 the
    // first: its own counts as taken, since its old port goes only once
    // the new one is found. (There are more ports than processes, so the
    // search never comes back empty, and bind's E_BUSY for bind(0) is
    // there only as the Rust's was.)
    for p in 0..NPROC {
        t.procs[p].port = field(EPHEMERAL + p);
    }
    let mut e = field(EPHEMERAL + 5);
    assert_eq(t.bind(inout e, 0, 0), EPHEMERAL + NPROC);
    assert_eq(e.word(), EPHEMERAL + NPROC + 1);
    assert(t.owner(field(EPHEMERAL)).is_none());
}

#[test]
fn receives_are_held_counted_and_taken_once() {
    let mut t = fresh();
    assert(!t.holding());
    t.hold(4, 100, None);
    t.hold(4, 101, Some(50)); // in place of the first: still one held
    t.hold(9, 200, Some(70));
    assert(t.holding());
    let r = t.take(4).unwrap();
    assert_eq(r.buf, 101);
    assert_eq(r.dead.unwrap(), 50);
    assert(t.take(4).is_none());
    assert(t.holding());
    assert(t.take(9).is_some());
    assert(!t.holding());
}

#[test]
fn a_receive_runs_out_at_its_time_and_one_without_never() {
    let mut t = fresh();
    t.hold(1, 10, Some(50));
    t.hold(2, 20, None);
    t.hold(3, 30, Some(40));
    assert_eq(t.earliest().unwrap(), 40);
    assert(!t.due(1, 49));
    assert(!t.due(2, 1000000));
    assert(!t.due(5, 1000000)); // nothing held
    assert(t.due(3, 40)); // at its time, not only past it
    assert(!t.due(3, 40)); // and once
    assert_eq(t.earliest().unwrap(), 50);
    assert(t.due(1, 51));
    assert(t.earliest().is_none()); // a receive for ever waits for no time
    assert(t.holding());
    assert(t.take(2).is_some());
    assert(!t.holding());
}

#[test]
fn earliest_takes_the_send_and_the_receives() {
    let mut t = fresh();
    assert(t.earliest().is_none());
    t.wait_send(Some(Waiting { pid: 2, buf: 0, n: 6, hop: field(1), dead: 90 }));
    assert_eq(t.earliest().unwrap(), 90);
    t.hold(7, 0, Some(95));
    assert_eq(t.earliest().unwrap(), 90);
    t.hold(8, 0, Some(80));
    assert_eq(t.earliest().unwrap(), 80);
    assert(t.send_due(89).is_none());
    assert_eq(t.send_due(90).unwrap().pid, 2);
    assert(t.sending().is_none());
    assert_eq(t.earliest().unwrap(), 80);
}

#[test]
fn kept_datagrams_go_oldest_first_and_the_eleventh_is_dropped() {
    let mut t = fresh();
    // Process 3's first and third, and process 4's between.
    assert_eq(t.keep(3, 11).unwrap(), 0);
    assert_eq(t.keep(4, 12).unwrap(), 1);
    assert_eq(t.keep(3, 13).unwrap(), 2);
    assert_eq(t.oldest(3).unwrap(), 0);
    assert_eq(t.kept(0), 11);
    t.given(0);
    // Slot 0 is free again, and the next datagram takes it, but it is
    // the newest of process 3's.
    assert_eq(t.keep(3, 14).unwrap(), 0);
    assert_eq(t.oldest(3).unwrap(), 2);
    assert_eq(t.kept(2), 13);
    t.given(2);
    assert_eq(t.oldest(3).unwrap(), 0);
    assert_eq(t.kept(0), 14);
    assert_eq(t.oldest(4).unwrap(), 1);
    assert(t.oldest(5).is_none());
    // Fill the eight free slots: one with none free is dropped.
    let mut filled = 0;
    while filled < SLOTS - 2 {
        assert(t.keep(6, 20 + filled).is_some());
        filled += 1;
    }
    assert(t.keep(6, 99).is_none());
    assert(t.keep(3, 99).is_none());
}

#[test]
fn a_kept_number_that_wraps_counts_from_0() {
    let mut t = fresh();
    t.next = octets::u32::SIZE - 1;
    assert_eq(t.keep(1, 5).unwrap(), 0);
    assert_eq(t.next, 0);
    assert_eq(t.slots[0].seq, octets::u32::SIZE - 1);
}

#[test]
fn ended_forgets_the_port_receive_kept_and_its_send() {
    let mut t = fresh();
    let mut e = field(EPHEMERAL);
    assert_eq(t.bind(inout e, 2, 80), 80);
    assert_eq(t.bind(inout e, 3, 81), 81);
    t.hold(2, 0, Some(10));
    t.hold(3, 0, Some(20));
    t.keep(2, 7);
    t.keep(3, 8);
    t.wait_send(Some(Waiting { pid: 2, buf: 0, n: 6, hop: field(1), dead: 5 }));
    t.ended(2);
    assert(t.owner(field(80)).is_none());
    assert(t.oldest(2).is_none());
    assert(t.take(2).is_none());
    assert(t.sending().is_none());
    assert_eq(t.earliest().unwrap(), 20);
    // Process 3's are its own still.
    assert_eq(t.owner(field(81)).unwrap(), 3);
    assert_eq(t.oldest(3).unwrap(), 1);
    // Another's send stays when a process without one ends.
    t.wait_send(Some(Waiting { pid: 3, buf: 0, n: 6, hop: field(1), dead: 5 }));
    t.ended(9);
    assert_eq(t.sending().unwrap().pid, 3);
    // Its port is free for another.
    assert_eq(t.bind(inout e, 4, 80), 80);
}

// init leaves nothing of what was: the server's record is written by it
// alone (lib.tst's server()).
#[test]
fn init_forgets_every_port_receive_datagram_and_send() {
    let mut t = fresh();
    let mut e = field(EPHEMERAL);
    assert_eq(t.bind(inout e, 1, 99), 99);
    t.hold(1, 0, Some(3));
    t.keep(1, 4);
    t.keep(2, 4);
    t.wait_send(Some(Waiting { pid: 1, buf: 0, n: 6, hop: field(1), dead: 2 }));
    t.init();
    assert(t.owner(field(99)).is_none());
    assert(!t.holding());
    assert(t.take(1).is_none());
    assert(t.oldest(1).is_none() && t.oldest(2).is_none());
    assert(t.sending().is_none());
    assert(t.earliest().is_none());
    assert_eq(t.keep(3, 4).unwrap(), 0); // numbered from 0 again
    assert_eq(t.slots[0].seq, 0);
}
