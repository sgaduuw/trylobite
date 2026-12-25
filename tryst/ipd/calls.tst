// The table of calls held on connections, one per calling thread at
// most, by its number, and what is due when the alarm goes off: held.tst's
// half that needs no kernel, so that tests.tst can drive it. It is the
// module held::calls in the server and calls in the test image, so it
// names only the crates, and time.tst, which the test root holds too.
//
// A held call's deadline is a `T`: the server's Time, which is lib.tst's
// and so out of a test image's reach, and a Word in the tests. The
// Rust's table of NPROC Option<Held>s, reached through a `&'static mut`
// into the heap, is a field here, as a Tryst value cannot hold a
// reference: inside Tcp, inside the server's record in the heap.

use layout::E_TIMEDOUT;
use layout::NPROC;
use time::earliest;

// A held call: on which connection, the caller's buffer and its n, as
// the client gave them (n more than 0); and, writing, how much has gone
// in so far, 0 to n; and when it times out, if it can.
#[derive(Copy, Clone)]
pub enum Held[T] {
    Read { tcb: Word, buf: Word, n: Word, dead: Option[T] },
    Write { tcb: Word, buf: Word, n: Word, done: Word, dead: Option[T] },
    Accept,
}

impl[T: Copy + Ord] Held[T] {
    // When it times out, if it can.
    pub fn dead(self) -> Option[T] {
        match self {
            Held::Read { dead, .. } | Held::Write { dead, .. } => dead,
            Held::Accept => None,
        }
    }

    // What it is answered when the alarm goes off at `now`, if its
    // deadline is then or before: a read E_TIMEDOUT, taking nothing; a
    // write how much went in, or E_TIMEDOUT when none did.
    pub fn expiry(self, now: T) -> Option[Word] {
        if !self.dead().is_some_and(fn(dead) dead <= now) {
            return None;
        }
        match self {
            Held::Write { done, .. } => Some(if done != 0 { done } else { E_TIMEDOUT }),
            _ => Some(E_TIMEDOUT),
        }
    }
}

// Each thread's held call, by its number, and how many are held, with
// the numbers of those that hold one, lowest first: the walks before
// each receive (held::serve, earliest) go through those, not through
// the table up to the highest caller (#234). The fields are pub because
// held.tst, the parent, walks them in its serve and expire; only these
// methods change them.
pub struct Calls[T] {
    pub table: [Option[Held[T]]; NPROC],
    pub pids: [Word; NPROC], // the first `held` hold a call, in order
    pub held: Word,
}

impl[T: Copy + Ord] Calls[T] {
    // Every call none: written in place in the server's record, since the
    // heap's zeros are no Tryst value to rely on (lib.tst's server()).
    pub fn init(inout self) {
        for p in 0..NPROC {
            self.table[p] = None;
            self.pids[p] = 0;
        }
        self.held = 0;
    }

    // Hold process `p`'s call, in place of any it held.
    pub fn hold(inout self, p: Word, call: Held[T]) {
        if self.table[p].is_none() {
            // In its place among the numbers: those above it move up.
            let mut i = self.held;
            while i > 0 && self.pids[i - 1] > p {
                self.pids[i] = self.pids[i - 1];
                i -= 1;
            }
            self.pids[i] = p;
            self.held += 1;
        }
        self.table[p] = Some(call);
    }

    // Whether process `p`'s held call is an accept.
    pub fn accepts(self, p: Word) -> bool {
        match self.table[p] {
            Some(Held::Accept) => true,
            _ => false,
        }
    }

    // Process `p` holds no call now.
    pub fn forget(inout self, p: Word) {
        if self.table[p].is_some() {
            // Out of the numbers: those above it move down.
            let mut i = 0;
            while self.pids[i] != p {
                i += 1;
            }
            while i + 1 < self.held {
                self.pids[i] = self.pids[i + 1];
                i += 1;
            }
            self.held -= 1;
            self.table[p] = None;
        }
    }

    // Where a walk of the numbers goes after serving `p` at `i`: on, if
    // `p` still holds its call, or `i` again if it was answered, since
    // the next has moved down into its place. Serving one call forgets or
    // holds again only its own, so this sees each once, in order.
    pub fn after(self, i: Word, p: Word) -> Word {
        if i < self.held && self.pids[i] == p { i + 1 } else { i }
    }

    // The earliest time a held call times out.
    pub fn earliest(self) -> Option[T] {
        let mut first: Option[T] = None;
        for i in 0..self.held {
            let slot = self.table[self.pids[i]];
            if let Some(call) = slot {
                first = earliest(first, call.dead());
            }
        }
        first
    }
}

fn read(dead: Option[Word]) -> Held[Word] {
    Held::Read { tcb: 1, buf: 2, n: 3, dead: dead }
}

fn write(done: Word, dead: Option[Word]) -> Held[Word] {
    Held::Write { tcb: 1, buf: 2, n: 9, done: done, dead: dead }
}

// The count follows what is held: a call in place of another is one.
#[test]
fn holding_and_forgetting_keep_the_count() {
    let mut c: Calls[Word] = Calls { table: [None; NPROC], pids: [0; NPROC], held: 7 };
    c.init();
    assert_eq(c.held, 0);
    c.hold(5, read(None));
    c.hold(5, Held::Accept); // in place of the read
    assert_eq(c.held, 1);
    c.hold(NPROC - 1, read(None));
    assert_eq(c.held, 2);
    c.forget(4); // holds nothing: no change
    assert_eq(c.held, 2);
    c.forget(5);
    assert_eq(c.held, 1);
    assert(c.table[5].is_none());
    c.forget(5);
    assert_eq(c.held, 1);
}

// The numbers of those holding a call stay lowest first however they
// come, a call in place of another adds none, and each of the first,
// a middle and the last can go.
#[test]
fn the_numbers_held_stay_in_order() {
    let mut c: Calls[Word] = Calls { table: [None; NPROC], pids: [0; NPROC], held: 0 };
    c.init();
    c.hold(40, read(None));
    c.hold(3, read(None));
    c.hold(NPROC - 1, Held::Accept);
    c.hold(9, read(None));
    c.hold(9, write(0, None)); // in place of the read
    assert_eq(c.held, 4);
    assert_eq(c.pids[0], 3);
    assert_eq(c.pids[1], 9);
    assert_eq(c.pids[2], 40);
    assert_eq(c.pids[3], NPROC - 1);
    c.forget(3); // the first
    c.forget(40); // a middle one
    c.forget(NPROC - 1); // the last
    assert_eq(c.held, 1);
    assert_eq(c.pids[0], 9);
    c.forget(9);
    assert_eq(c.held, 0);
    assert(c.earliest().is_none());
}

// A walk that answers some of the calls it comes to, as held::serve's
// does, sees each held one once, in order, and leaves the rest.
#[test]
fn a_walk_that_answers_sees_each_once() {
    let mut c: Calls[Word] = Calls { table: [None; NPROC], pids: [0; NPROC], held: 0 };
    c.init();
    c.hold(2, read(None));
    c.hold(5, read(None));
    c.hold(7, read(None));
    c.hold(11, read(None));
    let mut seen = [0; 4];
    let mut n = 0;
    let mut i = 0;
    while i < c.held {
        let p = c.pids[i];
        seen[n] = p;
        n += 1;
        if p == 5 || p == 11 {
            c.forget(p); // answered, a middle one and the last
        } else if p == 7 {
            c.hold(p, write(1, None)); // held again, as a write that put some in
        }
        i = c.after(i, p);
    }
    assert_eq(n, 4);
    assert_eq(seen[0], 2);
    assert_eq(seen[1], 5);
    assert_eq(seen[2], 7);
    assert_eq(seen[3], 11);
    assert_eq(c.held, 2);
    assert_eq(c.pids[0], 2);
    assert_eq(c.pids[1], 7);
}

// Only an accept held is one, and a read in its place is not.
#[test]
fn an_accept_is_told_from_the_rest() {
    let mut c: Calls[Word] = Calls { table: [None; NPROC], pids: [0; NPROC], held: 0 };
    c.init();
    assert(!c.accepts(3)); // nothing held
    c.hold(3, Held::Accept);
    c.hold(4, read(None));
    assert(c.accepts(3));
    assert(!c.accepts(4));
    c.hold(3, write(0, None)); // in place of the accept
    assert(!c.accepts(3));
}

// The earliest deadline of those held, a call without one setting none,
// to the last process's.
#[test]
fn the_earliest_deadline_is_of_those_held() {
    let mut c: Calls[Word] = Calls { table: [None; NPROC], pids: [0; NPROC], held: 0 };
    c.init();
    assert(c.earliest().is_none());
    c.hold(3, Held::Accept);
    c.hold(9, read(None));
    assert(c.earliest().is_none());
    c.hold(40, write(0, Some(30)));
    c.hold(NPROC - 1, read(Some(10)));
    assert(c.earliest() == Some(10));
    c.forget(NPROC - 1);
    assert(c.earliest() == Some(30));
    c.hold(2, read(Some(31)));
    assert(c.earliest() == Some(30));
}

// A call is due at its deadline and after, not before; a write that put
// some in says how much, and an accept never times out.
#[test]
fn a_call_expires_at_its_deadline() {
    assert(read(Some(10)).expiry(9).is_none());
    assert(read(Some(10)).expiry(10) == Some(E_TIMEDOUT));
    assert(read(Some(10)).expiry(11) == Some(E_TIMEDOUT));
    assert(read(None).expiry(1000).is_none());
    assert(write(0, Some(10)).expiry(10) == Some(E_TIMEDOUT));
    assert(write(5, Some(10)).expiry(10) == Some(5));
    assert(write(5, Some(10)).expiry(4).is_none());
    assert(write(5, None).expiry(1000).is_none());
    let accept: Held[Word] = Held::Accept;
    assert(accept.expiry(1000).is_none());
}
