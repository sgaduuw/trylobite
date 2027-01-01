// Messages: send and recv's one-word mailbox, and for servers call, receive and
// reply, notify, and copying between a server and a process whose call it holds
// (docs/kernel.md, "Messages for servers").
//
// A call is four words, from the caller's a2..a5; the caller sleeps until the
// server replies with four words of its own, which its call returns in a0..a3.
// The server takes calls one at a time with receive, which says who sent each;
// while it holds a call (the caller is ST_REPLY, with the server as its
// PCB_PEER), it may copy to and from the caller's memory with copyin and copyout.
//
// A process that has called receive once is told of every process that ends, by
// a message from FROM_KERNEL, before any call that came later, so a server can
// drop what it kept for a process before a new process with the same number
// reaches it. A process that ends while others call it fails their calls with
// E_NOPROC.
//
// A server asleep in receive is woken by setting PCB_RETRY (rouse, retry_if): it
// runs receive again and finds the call or the notice itself.
//
// receive never takes a call queued (ST_CALL) by a process that is stopped or
// held (halted): the call stays queued, whole, and the server is woken when the
// process goes on (signal::unpark). A stopped job must not have a call
// taken that hands it what comes for whoever runs next, such as console input
// typed after Ctrl-Z. While such a caller waits, it stays in the server's calling
// set, and a receive with nothing else to take walks the set's slots, finds
// every caller counted halted there, and sleeps without the lap of the set.

use desc;
use kdata;
use layout::E_BADF;
use layout::E_FAULT;
use layout::E_FULL;
use layout::E_INVAL;
use layout::E_NOPROC;
use layout::E_SELF;
use layout::FROM_KERNEL;
use layout::NHANDLE;
use layout::NOTE_ALARM;
use layout::NOTE_CLOSED;
use layout::NOTE_ENDED;
use layout::NOTE_INTR;
use layout::NOTE_IRQ;
use layout::NOTE_SIGNAL;
use layout::NPROC;
use layout::NSRC;
use layout::PASSED;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_A4;
use layout::PCB_A5;
use layout::PCB_CALLERS;
use layout::PCB_CALL_HI;
use layout::PCB_CALL_LO;
use layout::PCB_CLOSED;
use layout::PCB_FULL;
use layout::PCB_INTR;
use layout::PCB_INTRS;
use layout::PCB_IRQS;
use layout::PCB_KILLED;
use layout::PCB_MAIL;
use layout::PCB_NFLAGS;
use layout::PCB_NOTES;
use layout::PCB_NOTE_NEXT;
use layout::PCB_PARENT;
use layout::PCB_PEER;
use layout::PCB_PENDING;
use layout::PCB_PINNED;
use layout::PCB_RANG;
use layout::PCB_RESV;
use layout::PCB_SERVES;
use layout::PCB_SIGNALS;
use layout::PCB_SIGNOTE;
use layout::PCB_TURN;
use layout::ST_CALL;
use layout::ST_EXITED;
use layout::ST_RECEIVE;
use layout::ST_RECV;
use layout::ST_REPLY;
use lock;
use mem::page_left;
use mem::user_at;
use mem::lookup;
use proc::Proc;
use proc::is_pid;
use signal;
use word::copy;
use word::load;
use word::load_tryte;
use word::store_tryte;

// No flag set (first_set, first_flag), or no caller to name.
const NONE: Word = -1;

// send(pid, value): deliver straight to a receiver waiting in recv, else leave
// the value in its one-word mailbox, else report the mailbox full. recv gives
// the value in a1 and 0 in a0, so that a value may be any word, E_INTR's too: a0
// is E_INTR only when a signal cut the wait short.
pub fn send(p: Proc) -> Word {
    let pid = p.get(PCB_A1);
    if !is_pid(pid) {
        return E_NOPROC;
    }
    let q = Proc::of(pid);
    q.lock(); // its state and mailbox, which recv tests under it (design 5.1)
    let r = if q.reachable() { deliver(q, p.get(PCB_A2)) } else { E_NOPROC };
    q.unlock();
    r
}

// send's delivery of `value` to `q`, whose lock the caller holds.
fn deliver(q: Proc, value: Word) -> Word {
    if q.state() == ST_RECV {
        q.set(PCB_A0, 0); // its recv returns the value
        q.set(PCB_A1, value);
        q.ready();
        return 0;
    }
    if q.get(PCB_FULL) != 0 {
        return E_FULL;
    }
    q.set(PCB_MAIL, value);
    q.set(PCB_FULL, 1);
    0
}

// recv(): take the waiting message, or sleep until send delivers one: a0 = 0 and
// a1 = the value, or a0 = E_INTR if a caught signal cut the wait short. Whether
// it sleeps.
pub fn recv(p: Proc) -> bool {
    lock::hold_ticks(kdata::recv_hold()); // a kill's window, in tests
    p.lock(); // send's test and this one's are the same lock's
    let sleeps = p.get(PCB_FULL) == 0;
    if sleeps {
        p.enter(ST_RECV);
        signal::interrupt_sleeper(p);
    } else {
        p.set(PCB_FULL, 0);
        p.set(PCB_A1, p.get(PCB_MAIL));
        p.set(PCB_A0, 0);
    }
    p.unlock();
    sleeps
}

// call(pid, w1, w2, w3, w4). A negative w1 is an IO_ operation, which only a
// descriptor call (desc.tst) sends, through `call`. Whether the caller sleeps.
pub fn user_call(p: Proc) -> bool {
    if p.get(PCB_A2) < 0 {
        p.set(PCB_A0, E_INVAL);
        return false;
    }
    call(p)
}

// The caller's call to the server its saved a1 names, with its saved a2..a5: it
// sleeps in ST_CALL until the server replies, unless there is no such server.
pub fn call(p: Proc) -> bool {
    let pid = p.get(PCB_A1);
    if !is_pid(pid) {
        p.set(PCB_A0, E_NOPROC);
        return false;
    }
    let q = Proc::of(pid);
    if q == p {
        p.set(PCB_A0, E_SELF);
        return false;
    }
    p.lock_with(q);
    if !q.reachable() {
        p.unlock_with(q);
        p.set(PCB_A0, E_NOPROC);
        return false;
    }
    start_call(p, q);
    signal::interrupt_sleeper(p);
    p.unlock_with(q);
    true
}

// `p` calls `q`: the caller holds both their locks, as `q`'s receive tests its
// calling set under its own (design 5.1).
fn start_call(p: Proc, q: Proc) {
    p.set(PCB_PEER, q.pid());
    p.enter(ST_CALL);
    lock::hold(kdata::call_hold()); // a window, in tests: p asleep, q not yet rung
    // Here is the only place a process starts to call; take and Proc::ready,
    // the ways out, unmark it.
    q.mark_calling(p.pid());
    q.retry_if(ST_RECEIVE);
}

// receive's sleep, under p's lock, which goes: true, it sleeps.
fn sleep_in_receive(p: Proc) -> bool {
    p.enter(ST_RECEIVE);
    signal::interrupt_sleeper(p);
    p.unlock();
    true
}

// receive(): a notice first (take_notice), else the next caller by slot after
// the last one taken, wrapping (round robin, which tests/test_ipc.py pins), else
// sleep until rouse wakes it. Whether it sleeps.
pub fn receive(p: Proc) -> bool {
    // What it chooses from is its own, and call's test is under its lock, which
    // it gives only to wait for a caller it chose, or in take_notice's walks of
    // the callers (interrupted_caller, fail_closed).
    p.lock();
    loop {
        p.set(PCB_SERVES, 1);
        if p.get(PCB_PENDING) != 0 {
            // Cleared first, as take_notice may give p's lock (its walks), and a
            // notice made then sets it again. Its rouse finds p running and
            // wakes nobody, so p looks again rather than sleep on it.
            p.set(PCB_PENDING, 0);
            if take_notice(p) {
                p.set(PCB_PENDING, 1); // more may be left
                p.unlock();
                return false;
            }
            if p.get(PCB_PENDING) != 0 {
                lock::count(kdata::gap_seen()); // for tests: it came this way
                continue;
            }
        }
        let callers = p.get(PCB_CALLERS);
        if callers == 0 {
            return sleep_in_receive(p);
        }
        // The next caller after the one it took last, that one's turn last, in its
        // calling set, between the slots mark_calling keeps every caller in: no
        // slot outside them calls, so it is the caller a lap of the whole set would
        // find. One is marked there, as PCB_CALLERS counts.
        let after = p.get(PCB_TURN) + 1;
        // Clamped to the table's slots: mark_calling only ever stores a slot's
        // number, but a wrong one must cost time, never walk past the set.
        let lo = slot(p.get(PCB_CALL_LO));
        let hi = slot(p.get(PCB_CALL_HI)) + 1;
        let mut n = next_caller(p, after, lo, hi);
        if n == NONE && callers_in(p, lo, hi) < callers {
            // None to take there, and not every caller counted is one passed over
            // there (halted): the slots were kept wrong. The lap of the whole set,
            // which serves the caller anyway, so a mistake in them costs time,
            // never a call. When every caller counted is halted in them, there is
            // nothing to take anywhere, and no lap.
            n = next_caller(p, after, 0, NPROC);
        }
        if n == NONE {
            return sleep_in_receive(p);
        }
        // A caller above p is taken in order. One below it would be a take out of
        // order (design 6): it is tried, and if another hart holds it, p's lock
        // goes and both are taken lowest first. Either way the caller is tested
        // again under its lock, as the walk read it without: its process may
        // have stopped since (signal::stop writes the stop before it gives the
        // caller's lock, and marks only a held call, so a call taken now would
        // be a stopped job's), or, with p's lock given, it may have left the
        // call. If so, p chooses again. A notice that came while p's lock was
        // given waits for the next receive, as one coming just after the take
        // would.
        let c = Proc::of(n);
        lock::hold(kdata::take_hold()); // a window, in tests: chosen, not yet locked
        lock_caller(p, c);
        if may_take(p, n) {
            take(p, c);
            c.unlock();
            p.unlock();
            return false;
        }
        // Not taken: p's lock goes too and is taken again, so the next take
        // starts from nothing. A take after a P given must still be above the
        // last one taken (kernel/lock.s, ptake), and the next caller chosen may
        // be below c. A notice that came meanwhile is seen at the top.
        c.unlock();
        p.unlock();
        p.lock();
    }
}

// The slot nearest to `n`.
fn slot(n: Word) -> Word {
    builtin::min(builtin::max(n, 0), NPROC - 1)
}

// Server `p` holds the call of `c` from now on: receive's results. It holds
// both their locks.
fn take(p: Proc, c: Proc) {
    let pid = c.pid();
    // The set chose it: it must be calling p, or the set was kept wrong.
    debug_assert(c.state() == ST_CALL && c.get(PCB_PEER) == p.pid());
    p.set(PCB_TURN, pid);
    p.unmark_calling(pid);
    c.enter(ST_REPLY);
    p.set(PCB_A0, pid);
    p.set(PCB_A1, c.get(PCB_A2));
    p.set(PCB_A2, c.get(PCB_A3));
    p.set(PCB_A3, c.get(PCB_A4));
    p.set(PCB_A4, c.get(PCB_A5));
    p.set(PCB_A5, c.space().pid()); // its process: a thread's differs
}

// receive's notices: a held caller's caught signal or stop first, then in
// turn an interrupt's, its alarm's and the counted flags' (a closed handle's,
// a notification's, an ending's), from the turn after the one that gave last
// (PCB_NOTE_NEXT, KINDS): with one of each waiting they come in that order.
// Whether there is one, which is then the caller's result.
fn take_notice(p: Proc) -> bool {
    // A held caller's first: it is about a call the server holds now, and checked
    // as it is given, so it costs the others nothing, while any other could have
    // the server answer that call otherwise (the console's interrupt, a stopped
    // reader handed what was typed after Ctrl-Z). Each mark names a call once, so
    // it cannot keep the others waiting.
    if p.get(PCB_INTRS) != 0 {
        // Cleared first: the walk may give p's lock, and a mark made then sets
        // it again (mark_held): found past c by the next receive, or, if the
        // walk found none, by this one looking again (receive).
        p.set(PCB_INTRS, 0);
        let c = interrupted_caller(p);
        if c != NONE {
            p.set(PCB_INTRS, 1); // more may be left, past c
            return notice(p, NOTE_INTR, c);
        }
    }
    // The others in turn: in a fixed order a kind that waits again by each
    // receive (an alarm the server sets anew, already due when it receives)
    // would keep every later kind from it for ever (#234: ipd's retransmit
    // alarm kept netd's notice of a frame from it). None waiting, what most
    // receives after a notice find, costs no turn; any word in PCB_NOTE_NEXT
    // costs the order, never a notice.
    if !any_set(p.addr() + PCB_IRQS, NSRC) && p.get(PCB_RANG) == 0 && p.get(PCB_NFLAGS) == 0 {
        return false;
    }
    let next = p.get(PCB_NOTE_NEXT);
    let first = if next > 0 && next < KINDS { next } else { 0 };
    for i in 0..KINDS {
        let k = (first + i) % KINDS;
        if take_kind(p, k) {
            p.set(PCB_NOTE_NEXT, (k + 1) % KINDS);
            return true;
        }
    }
    // Counted but none set: the count was kept wrong. Mend it, so that a mistake
    // costs walks, never a notice.
    p.set(PCB_NFLAGS, 0);
    false
}

// The turns take_notice takes after a held caller's: an interrupt, the
// alarm, and the counted flags. ponytail: the flags keep one order among
// themselves (a closed handle's, a notification's, an ending's, and by number
// in each), which every kind of them had before: each waits again only once
// some other process acts again, unlike an alarm set anew or a device's
// level, and a turn of each would walk every one's flags (81 words for the
// endings) on the receives that most often find a notice, a frame's.
const KINDS: Word = 3;

// take_notice's turn `k`, 0 to KINDS - 1. Whether a notice waited there,
// which is then the caller's result.
fn take_kind(p: Proc, k: Word) -> bool {
    if k == 0 {
        let src = first_set(p.addr() + PCB_IRQS, NSRC);
        return src != NONE && notice(p, NOTE_IRQ, src + 1);
    }
    if k == 1 {
        if p.get(PCB_RANG) == 0 {
            return false;
        }
        p.set(PCB_RANG, 0);
        return notice(p, NOTE_ALARM, 0);
    }
    // The flags are counted (PCB_NFLAGS): with none set there is nothing to walk.
    if p.get(PCB_NFLAGS) == 0 {
        return false;
    }
    let h = first_flag(p.addr() + PCB_CLOSED, NHANDLE);
    if h != NONE {
        fail_closed(p, h);
        return flagged(p, NOTE_CLOSED, h);
    }
    let sender = first_flag(p.addr() + PCB_SIGNALS, NPROC);
    if sender != NONE {
        return flagged(p, NOTE_SIGNAL, sender);
    }
    let gone = first_flag(p.addr() + PCB_NOTES, NPROC);
    gone != NONE && flagged(p, NOTE_ENDED, gone)
}

// Handle `h` of server `p` has closed, and `p` is about to hear of it, after
// which it may give the number to something else: a call still queued on it, from
// before the close (another thread of its process made it), would reach that
// (#476). It fails with E_BADF. No more can come: io finds no descriptor to make
// one by. The caller holds p's lock, which may be given and taken again. If a
// thread of the server gives `h` out meanwhile, it is in use, and its calls stay.
fn fail_closed(p: Proc, h: Word) {
    if p.get(PCB_CALLERS) == 0 {
        return;
    }
    let end = slot(p.get(PCB_CALL_HI)) + 1; // every caller is between the two (receive)
    for n in slot(p.get(PCB_CALL_LO))..end {
        if is_stale(p, n, h) {
            let c = Proc::of(n);
            lock_caller(p, c);
            if is_stale(p, n, h) {
                c.set(PCB_A0, E_BADF);
                c.ready();
            }
            c.unlock();
        }
    }
}

// Whether slot `n`'s call waits for `p` and is a descriptor's, on handle `h`,
// which no descriptor names. A queued caller's words stay as they are while p's
// lock is held, as it leaves the set only under it.
fn is_stale(p: Proc, n: Word, h: Word) -> bool {
    let c = Proc::of(n);
    p.calling(n)
        && c.get(PCB_A3) == h
        && c.get(PCB_A2) < 0
        && c.get(PCB_A2) != PASSED
        && !desc::is_named(p, h)
}

// Take the lock of `c`, a caller of `p`, whose lock is held. One above p is taken
// in order. One below it is tried, and if another hart holds it, p's lock goes
// and both are taken lowest first (design 6): test the caller again after.
fn lock_caller(p: Proc, c: Proc) {
    if c.addr() > p.addr() {
        c.lock();
    } else if !c.try_lock() {
        p.unlock();
        p.lock_with(c);
    }
}

// receive's result for a counted flag first_flag took (and cleared).
fn flagged(p: Proc, what: Word, of: Word) -> bool {
    p.set(PCB_NFLAGS, p.get(PCB_NFLAGS) - 1);
    notice(p, what, of)
}

// receive's result for a notice: what it is, and of which. True, as there is one.
fn notice(p: Proc, what: Word, of: Word) -> bool {
    p.set(PCB_A0, FROM_KERNEL);
    p.set(PCB_A1, what);
    p.set(PCB_A2, of);
    true
}

// The first caller marked for server `p` (PCB_INTR, signal.tst,
// mark_held) that is still held by `p` and should be answered now (a signal its
// mask lets in waits, or its process is stopped), or NONE. Each mark for `p` it
// passes is cleared, so a mark names a call at most once, and a mark whose call
// was answered, whose signal was taken, or whose stop was undone, since names
// nobody. The walk reads each record without its lock, and a caller it reads
// as p's may by now call another server, whose mark it would erase: so the
// mark is tested again, and cleared, under the caller's lock, which mark_held
// holds too (design 5.8). One below p is tried, and if another hart holds it,
// p's lock goes and both are taken lowest first, as receive takes a caller.
// Once it has taken any, p's lock goes and comes back before it returns: a
// take after a P given must still be above the last taken (kernel/lock.s,
// ptake), and receive may take a caller below that one next.
fn interrupted_caller(p: Proc) -> Word {
    let me = p.pid();
    let mut c = Proc::of(0);
    let end = Proc::end();
    let mut found = NONE;
    let mut took = false;
    while found == NONE && c.addr() < end {
        if c != p && c.get(PCB_INTR) != 0 && c.get(PCB_PEER) == me {
            took = true;
            lock::hold(kdata::intr_hold()); // a window, in tests: read, not yet locked
            lock_caller(p, c);
            let mine = c.get(PCB_INTR) != 0 && c.get(PCB_PEER) == me;
            lock::hold(kdata::clear_hold()); // a window, in tests: tested, not yet cleared
            if mine {
                c.set(PCB_INTR, 0);
            }
            let answer = mine && c.state() == ST_REPLY && signal::should_answer(c);
            c.unlock();
            if answer {
                found = c.pid();
            }
        }
        c = c.next();
    }
    if took {
        p.unlock();
        p.lock();
    }
    found
}

// The first slot in p's calling set from `start` up to `end`, taken in the order
// of a lap that starts at slot `after` and wraps: from `after` (or `start`, if
// later) up to `end`, then from `start` up to `after`. NONE for none.
fn next_caller(p: Proc, after: Word, start: Word, end: Word) -> Word {
    let c = first_caller(p, builtin::max(after, start), end);
    if c != NONE { c } else { first_caller(p, start, builtin::min(after, end)) }
}

// The first slot from `start` up to `end` in p's calling set whose process is
// not halted (stopped or held), or NONE. A halted caller's call stays queued, whole,
// until it goes on: taken now, it could be handed what comes for whoever runs
// next (console input typed after Ctrl-Z). signal.tst's unpark wakes the server
// when it does. The test is may_take's, so that the bounded walk, receive's
// fallback lap and receive's test again once it holds the caller's lock all make
// it. It reads the caller's note and process, never its state.
//
// The caller's own PCB_SIGNOTE filters first, one load, and only a caller with
// its note set is asked about its process: while a process is halted, each of its
// threads waiting in a call has its note set. signal.tst's stop and jobs.tst's
// join set the note as they halt it; renote keeps it set while halted, so neither
// a thread that clears it in sigmask or sigreturn on another hart before it parks
// nor a thread started then (inherit_mask) is without one; take_signal clears it
// only for the thread resuming, after its own halted test, or for an ending
// process, whose queued threads thread::end has already taken out of their calls;
// and unpark recomputes it only once the process may go on. Checking halted alone
// cost the benchmark 0.69% of its steps with no process stopped
// (docs/decisions/2026-12-03-receive-takes-no-queued-call-of-a-stopped-process.md).
fn first_caller(p: Proc, start: Word, end: Word) -> Word {
    let mut n = start;
    while n < end {
        // may_take's two tests, calling first: most slots are not, and a call
        // for each would cost the walk some 3 steps a slot (8 with checks).
        if p.calling(n) && not_halted(Proc::of(n)) {
            return n;
        }
        n += 1;
    }
    NONE
}

// Whether slot `n` is a caller of p's that receive may take: first_caller's test,
// and receive's again once it holds the caller's lock.
fn may_take(p: Proc, n: Word) -> bool {
    p.calling(n) && not_halted(Proc::of(n))
}

// may_take's second test, of a caller: its process is not halted.
fn not_halted(c: Proc) -> bool {
    c.get(PCB_SIGNOTE) == 0 || !c.space().halted()
}

// How many slots from `start` up to `end` are in p's calling set. receive asks
// once its walk there found no caller to take, so each one counted is halted
// (first_caller passed it over); when they are every caller PCB_CALLERS counts,
// it sleeps without the lap of the whole set. Counted then rather than kept as
// a second count through every stop, continue, kill and end.
fn callers_in(p: Proc, start: Word, end: Word) -> Word {
    let mut k = 0;
    for n in start..end {
        if p.calling(n) {
            k += 1;
        }
    }
    k
}

// Which of the `n` flag trytes at `at` is the first set, cleared; or NONE.
fn first_set(at: Word, n: Word) -> Word {
    for k in 0..n {
        if load_tryte(at + k) != 0 {
            store_tryte(at + k, 0);
            return k;
        }
    }
    NONE
}

// Whether any of the `n` flags from `at` is set: first_set's test, taking none.
fn any_set(at: Word, n: Word) -> bool {
    for k in 0..n {
        if load_tryte(at + k) != 0 {
            return true;
        }
    }
    false
}

// first_set for `n` flags, a multiple of 3, from `at`, where `at + 1` is a word's
// address, so that a word at a time tells whether any of its three is
// (include/layout.s asserts both).
fn first_flag(at: Word, n: Word) -> Word {
    let mut w = at;
    let end = at + n;
    while w < end {
        if load(w + 1) != 0 {
            return w - at + first_set(w, 3);
        }
        w += 3;
    }
    NONE
}

// reply(pid, w1, w2, w3, w4): the caller's call returns them. What the server
// reserved for the call and did not fill is free again, under its process's D,
// taken first.
pub fn reply(p: Proc) -> Word {
    let pid = p.get(PCB_A1);
    let d = desc::lock_reserved(pid);
    let r = replies(p, pid);
    desc::unlock_reserved(d);
    r
}

fn replies(p: Proc, pid: Word) -> Word {
    let c = match lock_client(p, pid) {
        Some(c) => c,
        None => return E_NOPROC,
    };
    desc::release(p, c);
    c.set(PCB_A0, p.get(PCB_A2));
    c.set(PCB_A1, p.get(PCB_A3));
    c.set(PCB_A2, p.get(PCB_A4));
    c.set(PCB_A3, p.get(PCB_A5));
    c.ready();
    c.unlock();
    0
}

// pass(pid, to, x, y): the call of `pid`, which the caller holds, goes to server
// `to` as if `pid` had called it there, with the words PASSED, the caller's
// process, x and y. PASSED is below every IO_ operation (include/layout.s asserts
// it), so neither a call nor a descriptor sends it, and `to` knows the call came
// through the passer, and which one. The passer's reservations for the call are
// freed, as a reply frees them. When it fails the passer still holds the call, to
// answer itself (#297).
//
// The caller's a1..a5 become the passed call's, as a descriptor call's are
// rewritten (desc.tst, io): its a4 and a5 come back as x and y.
pub fn pass(p: Proc) -> Word {
    let pid = p.get(PCB_A1);
    let to = p.get(PCB_A2);
    if !is_pid(pid) || !is_pid(to) {
        return E_NOPROC;
    }
    let c = Proc::of(pid);
    let q = Proc::of(to);
    if q == p || q == c {
        return if client_of(p, pid).is_some() { E_SELF } else { E_NOPROC };
    }
    // The call moves from p to q under c's lock and q's, as a call is made,
    // after the D that freeing c's reservations takes (desc::lock_reserved).
    let d = desc::lock_reserved(pid);
    lock::hold_ticks(kdata::pass_hold()); // a kill's window, in tests
    c.lock_with(q);
    let r = if q.reachable() { pass_held(p, c, q) } else { E_NOPROC };
    c.unlock_with(q);
    desc::unlock_reserved(d);
    r
}

// pass, holding the locks of `c` and of `q`, the server the call goes to.
fn pass_held(p: Proc, c: Proc, q: Proc) -> Word {
    if client_of(p, c.pid()).is_none() {
        return E_NOPROC;
    }
    desc::release(p, c);
    c.set(PCB_A1, q.pid());
    c.set(PCB_A2, PASSED);
    c.set(PCB_A3, p.space().pid());
    c.set(PCB_A4, p.get(PCB_A3));
    c.set(PCB_A5, p.get(PCB_A4));
    start_call(c, q);
    // Queued now, as a call is: a caught signal that waits cuts it short, as it
    // would one made just now (call). Nothing of it has happened at `to` yet.
    signal::interrupt_sleeper(c);
    0
}

// copyin(pid, from, to, n): from the caller's memory to the server's.
pub fn copyin(p: Proc) -> Word {
    match lock_client(p, p.get(PCB_A1)) {
        Some(c) => {
            let r = copy_call(p, c, c, p.get(PCB_A2), p, p.get(PCB_A3), p.get(PCB_A4));
            c.unlock();
            r
        }
        None => E_NOPROC,
    }
}

// copyout(pid, from, to, n): from the server's memory to the caller's.
pub fn copyout(p: Proc) -> Word {
    match lock_client(p, p.get(PCB_A1)) {
        Some(c) => {
            let r = copy_call(p, c, p, p.get(PCB_A2), c, p.get(PCB_A3), p.get(PCB_A4));
            c.unlock();
            r
        }
        None => E_NOPROC,
    }
}

// A copy of more trytes than this is made with the client's lock given: below
// it, giving the lock and taking it again holds the lock longer than the copy
// would. Where the two crossed for the kernel lock, which a copy gave before
// C1, measured (docs/decisions, 2026-12-26, copies outside the kernel lock);
// not measured again for a P, whose give and take are cheaper.
pub const COPY_UNLOCKED: Word = 570;

// copy_mem for server `p`, which holds client `c`'s call: a long copy is made
// with `c`'s lock given. Both ranges are checked whole under the lock first,
// which may grow a stack; then `c` is pinned (PCB_PINNED), so its pages stay
// while the bytes go: only `p` can answer its call, `p` cannot end while it
// copies, and thread::end leaves a pinned thread for the unpin to ready. The
// copy's walk finds only pages the check found, as a page, once mapped, stays
// while its process lives (space.tst). `p`'s own pages stay as `p` is a live
// thread of its space. The caller holds `c`'s lock, which it gives for the
// bytes and takes again to unpin. The call runs without K (C1): no lock is
// held while the bytes go.
fn copy_call(p: Proc, c: Proc, src: Proc, at: Word, dst: Proc, to: Word, n: Word) -> Word {
    if n <= COPY_UNLOCKED {
        return copy_mem(src, at, dst, to, n);
    }
    if !chunks(src, at, dst, to, n, false) {
        return E_FAULT;
    }
    c.set(PCB_PINNED, 1);
    c.unlock();
    lock::hold(kdata::copy_hold()); // the copy's window, in tests
    chunks(src, at, dst, to, n, true);
    c.lock();
    c.set(PCB_PINNED, 0);
    if c.get(PCB_KILLED) != 0 && c.state() == ST_REPLY {
        c.ready(); // its process ended while pinned: thread::end left it
    }
    0
}

// notify(pid): mark the caller in process pid's PCB_SIGNALS and wake it if it
// sleeps in receive. Nothing waits: a process may notify a server it also calls,
// and the server may notify a process that is calling it.
pub fn notify(p: Proc) -> Word {
    let pid = p.get(PCB_A1);
    if !is_pid(pid) {
        return E_NOPROC;
    }
    let q = Proc::of(pid);
    if q == p {
        return E_SELF;
    }
    q.lock();
    if !q.reachable() {
        q.unlock();
        return E_NOPROC;
    }
    q.flag_on(PCB_SIGNALS + p.pid());
    q.rouse();
    q.unlock();
    0
}

// client_of, with the client's lock taken, under which it is tested: a client
// leaves p's hold only under its own lock. None, holding nothing, if it is not.
pub fn lock_client(p: Proc, pid: Word) -> Option[Proc] {
    if !is_pid(pid) {
        return None;
    }
    let c = Proc::of(pid);
    c.lock();
    let is = client_of(p, pid);
    if is.is_none() {
        c.unlock();
    }
    is
}

// Process `pid`, any word, if it is waiting for `p`'s reply (ST_REPLY, its
// PCB_PEER `p`), and so alive; None is E_NOPROC.
pub fn client_of(p: Proc, pid: Word) -> Option[Proc] {
    if !is_pid(pid) {
        return None;
    }
    let c = Proc::of(pid);
    if c.state() == ST_REPLY && c.get(PCB_PEER) == p.pid() { Some(c) } else { None }
}

// Process or thread `p` has ended (bury, of wait.tst and thread.tst). Tell
// every process that receives, and its parent, whether it has received yet or not
// (so init hears of a server that ends before init first receives), and fail the
// calls made to it, freeing what it reserved for those it held.
pub fn ended(p: Proc) {
    let pid = p.pid();
    let parent = p.get(PCB_PARENT); // below 0 for none, so nobody's number
    let mut q = Proc::of(0);
    let end = Proc::end();
    let mut n = 0; // q's number
    while q.addr() < end {
        // Most records are neither: looked at first without their locks, then
        // again with q's and p's, lowest first, which a ready out of ST_CALL
        // needs, as it unmarks p's set.
        if q != p && (q.get(PCB_SERVES) != 0 || n == parent || q.get(PCB_PEER) == pid) {
            // D first, for what p reserved for q's call (desc::release). Peeked
            // here, not by the call: a record never used has PCB_PEER 0, init's,
            // and an ended one keeps its last, so the walk's test above passes
            // on many it has no business with.
            let d = if q.get(PCB_RESV) != 0 { desc::lock_reserved(n) } else { -1 };
            q.lock_with(p);
            let state = q.state();
            if state != ST_EXITED {
                if q.get(PCB_SERVES) != 0 || n == parent {
                    q.flag_on(PCB_NOTES + pid);
                    q.flag_off(PCB_SIGNALS + pid); // a notification from it is stale
                    q.rouse();
                }
                if (state == ST_CALL || state == ST_REPLY) && q.get(PCB_PEER) == pid {
                    desc::release(p, q);
                    q.set(PCB_A0, E_NOPROC); // its call fails
                    q.ready();
                }
            }
            q.unlock_with(p);
            if d >= 0 {
                desc::unlock_reserved(d);
            }
        }
        q = q.next();
        n += 1;
    }
}

// Copy `n` trytes from `at` in process `src` to `to` in process `dst`. It
// checks the whole of both ranges first, so it copies all or nothing: 0, or
// E_FAULT.
pub fn copy_mem(src: Proc, at: Word, dst: Proc, to: Word, n: Word) -> Word {
    if n < 0 {
        return E_FAULT;
    }
    // Most copies are a few trytes, within a page on each side: one look at each,
    // then one copy.
    let a = user_at(src, at);
    let b = user_at(dst, to);
    if a != 0 && b != 0 && n <= builtin::min(page_left(at), page_left(to)) {
        copy(b, a, n);
        return 0;
    }
    if !chunks(src, at, dst, to, n, false) {
        return E_FAULT;
    }
    chunks(src, at, dst, to, n, true);
    0
}

// Walk copy_mem's pieces, a piece ending where either side's page does, copying
// each if `copies`; false, having stopped, at a tryte either process does not
// have. Only the check, without `copies`, may grow a stack: the copy follows
// one, so finds every page there, and may run without the kernel lock.
fn chunks(src: Proc, at: Word, dst: Proc, to: Word, n: Word, copies: bool) -> bool {
    let mut done = 0;
    while done < n {
        let a = lookup(src, at + done, !copies);
        let b = lookup(dst, to + done, !copies);
        if a == 0 || b == 0 {
            debug_assert(!copies); // the check found every page
            return false;
        }
        let left = builtin::min(page_left(at + done), page_left(to + done));
        let k = builtin::min(left, n - done);
        if copies {
            copy(b, a, k);
        }
        done += k;
    }
    true
}
