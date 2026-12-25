//! Messages: send and recv's one-word mailbox, and for servers call,
//! receive and reply, notify, and copying between a server and a process
//! whose call it holds (docs/kernel.md, "Messages for servers").
//!
//! A call is four words, from the caller's a2..a5; the caller sleeps
//! until the server replies with four words of its own, which its call
//! returns in a0..a3. The server takes calls one at a time with receive,
//! which says who sent each; while it holds a call (the caller is
//! ST_REPLY, with the server as its PCB_PEER), it may copy to and from
//! the caller's memory with copyin and copyout.
//!
//! A process that has called receive once is told of every process that
//! ends, by a message from FROM_KERNEL, before any call that came later,
//! so a server can drop what it kept for a process before a new process
//! with the same number reaches it. A process that ends while others
//! call it fails their calls with E_NOPROC.
//!
//! A server asleep in receive is woken by setting PCB_RETRY (rouse,
//! `Proc::retry_if`): it runs receive again and finds the call or the
//! notice itself.
//!
//! receive never takes a call queued (ST_CALL) by a process that is
//! stopped or held (signal::halted): the call stays queued, whole, and
//! the server is woken when the process goes on (signal::unpark). A
//! stopped job must not have a call taken that hands it what comes for
//! whoever runs next, such as console input typed after Ctrl-Z. While
//! such a caller waits, PCB_CALLERS counts it, and a receive with nothing
//! else to take walks its calling slots, finds every caller counted
//! halted there, and sleeps without the lap of the whole table.

use crate::layout::*;
use crate::mem::{page_left, user_at};
use crate::proc::Proc;
use crate::{desc, signal, trytes};
use crate::word::{Word, load_small_at};

/// What a system call's stub does next: resume the caller, or schedule
/// (it sleeps).
pub const RESUME: i32 = 0;
pub const SCHEDULE: i32 = 1;

/// send(pid, value): deliver straight to a receiver waiting in recv, else
/// leave the value in its one-word mailbox, else report the mailbox full.
/// recv gives the value in a1 and 0 in a0, so that a value may be any
/// word, E_INTR's too: a0 is E_INTR only when a signal cut the wait short.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_send(p: *mut u8) -> i32 {
    let p = Proc(p);
    let value = p.get(PCB_A2);
    let r = match Proc::alive(p.get(PCB_A1)) {
        None => E_NOPROC,
        Some(q) if q.is(ST_RECV) => {
            q.set(PCB_A0, 0); // its recv returns the value
            q.set(PCB_A1, value);
            q.ready();
            0
        }
        Some(q) if q.get(PCB_FULL) != 0 => E_FULL,
        Some(q) => {
            q.set(PCB_MAIL, value);
            q.set(PCB_FULL, 1);
            0
        }
    };
    done(p, r)
}

/// recv(): take the waiting message, or sleep until send delivers one:
/// a0 = 0 and a1 = the value, or a0 = E_INTR if a caught signal cut the
/// wait short (signal.rs), as wait gives its status and the exit code.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_recv(p: *mut u8) -> i32 {
    let p = Proc(p);
    if p.get(PCB_FULL) == 0 {
        p.set(PCB_STATE, ST_RECV);
        return SCHEDULE;
    }
    p.set(PCB_FULL, 0);
    p.set(PCB_A1, p.get(PCB_MAIL));
    done(p, 0)
}

/// call(pid, w1, w2, w3, w4). A negative w1 is an IO_ operation, which
/// only a descriptor call (desc.rs) sends, through `call`.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_call(p: *mut u8) -> i32 {
    let p = Proc(p);
    if p.get(PCB_A2) < 0 {
        return done(p, E_INVAL);
    }
    call(p)
}

/// The caller's call to the server its saved a1 names, with its saved
/// a2..a5: it sleeps in ST_CALL until the server replies.
pub fn call(p: Proc) -> i32 {
    let pid = p.get(PCB_A1);
    let Some(q) = Proc::alive(pid) else {
        return done(p, E_NOPROC);
    };
    if q == p {
        return done(p, E_SELF);
    }
    p.set(PCB_PEER, pid);
    p.set(PCB_STATE, ST_CALL);
    // The slots receive walks for q's callers: this one alone if nobody
    // else calls q, else widened to take this one in. Here is the only
    // place a process starts to call, so every caller is in them while
    // PCB_CALLERS counts any.
    let me = p.pid() as i32;
    let n = load_small_at(q.0, PCB_CALLERS);
    if n == 0 || me < load_small_at(q.0, PCB_CALL_LO) {
        q.set(PCB_CALL_LO, me as Word);
    }
    if n == 0 || me > load_small_at(q.0, PCB_CALL_HI) {
        q.set(PCB_CALL_HI, me as Word);
    }
    q.set(PCB_CALLERS, (n + 1) as Word); // Proc::ready takes it off
    q.retry_if(ST_RECEIVE);
    SCHEDULE
}

/// receive(): a notice first (a held caller's caught signal or stop,
/// then an interrupt's, then its alarm's, then a closed handle's, then a
/// notification's, then an ending's), else the
/// next caller by slot after the last one taken, wrapping (round robin,
/// which tests/test_ipc.py pins), else sleep until rouse wakes it.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_receive(p: *mut u8) -> i32 {
    let p = Proc(p);
    p.set(PCB_SERVES, 1);
    // Results here are i32s with NONE for none, rather than an Option of
    // a word, which comes back through memory a limb at a time.
    if load_small_at(p.0, PCB_PENDING) != 0 {
        let r = take_notice(p);
        if r != NONE {
            return r;
        }
        p.set(PCB_PENDING, 0); // none left
    }
    if load_small_at(p.0, PCB_CALLERS) == 0 {
        p.set(PCB_STATE, ST_RECEIVE);
        return SCHEDULE;
    }
    // The next caller after the one it took last, that one's turn last,
    // among the slots call keeps every caller in: no slot outside them
    // calls, so it is the caller a lap of the whole table would find.
    // One is there, as PCB_CALLERS counts.
    let me = p.pid();
    let after = Proc::of(p.get(PCB_TURN)).at(PCB_SIZE);
    // Clamped to the table's slots, as numbers, before they become
    // addresses: call only ever stores a slot's number, but a wrong one
    // must cost time, never send the walk past the table, or (a number
    // whose product with PCB_SIZE wraps) between two records' starts.
    let last = NPROC as i32 - 1;
    let lo = load_small_at(p.0, PCB_CALL_LO).max(0).min(last);
    let hi = load_small_at(p.0, PCB_CALL_HI).max(0).min(last);
    let lo = Proc::of(lo as Word).0;
    let hi = Proc::of(hi as Word).at(PCB_SIZE);
    let mut c = next_caller(after, lo, hi, me);
    if c.is_null() && callers_in(lo, hi, me) < load_small_at(p.0, PCB_CALLERS) {
        // None to take there, and not every caller counted is one
        // passed over there (halted): the slots were kept wrong. The lap
        // of the whole table, which serves the caller anyway, so a
        // mistake in them costs time, never a call. When every caller
        // counted is halted in them, there is nothing to take anywhere,
        // and no lap.
        let (base, end) = Proc::bounds();
        c = next_caller(after, base, end, me);
    }
    if c.is_null() {
        p.set(PCB_STATE, ST_RECEIVE);
        return SCHEDULE;
    }
    let c = Proc(c);
    p.set(PCB_TURN, c.pid());
    p.set(PCB_CALLERS, p.get(PCB_CALLERS) - 1);
    c.set(PCB_STATE, ST_REPLY);
    p.set(PCB_A1, c.get(PCB_A2));
    p.set(PCB_A2, c.get(PCB_A3));
    p.set(PCB_A3, c.get(PCB_A4));
    p.set(PCB_A4, c.get(PCB_A5));
    p.set(PCB_A5, c.space().pid()); // its process: a thread's differs
    done(p, c.pid())
}

/// receive's notices, in order: a held caller's caught signal or stop,
/// then an interrupt's, then its alarm's, then a closed handle's, then a
/// notification's, then an ending's. The caller's result if there is
/// one, else NONE.
fn take_notice(p: Proc) -> i32 {
    // A held caller's first: it is about a call the server holds now,
    // and checked as it is given, so it costs the others nothing, while
    // any other could have the server answer that call otherwise (the
    // console's interrupt, a stopped reader handed what was typed after
    // Ctrl-Z).
    if load_small_at(p.0, PCB_INTRS) != 0 {
        let c = interrupted_caller(p);
        if c != NONE {
            return notice(p, NOTE_INTR, c as Word);
        }
        p.set(PCB_INTRS, 0); // none left
    }
    let src = first_set(p.at(PCB_IRQS), NSRC as i32);
    if src != NONE {
        return notice(p, NOTE_IRQ, src as Word + 1);
    }
    if p.get(PCB_RANG) != 0 {
        p.set(PCB_RANG, 0);
        return notice(p, NOTE_ALARM, 0);
    }
    // The flags below are counted (PCB_NFLAGS): with none set there is
    // nothing to walk, which is what most receives after a notice find.
    if p.get(PCB_NFLAGS) == 0 {
        return NONE;
    }
    let h = first_flag(p.at(PCB_CLOSED), NHANDLE as i32);
    if h != NONE {
        return flagged(p, NOTE_CLOSED, h);
    }
    let pid = first_flag(p.at(PCB_SIGNALS), NPROC as i32);
    if pid != NONE {
        return flagged(p, NOTE_SIGNAL, pid);
    }
    let pid = first_flag(p.at(PCB_NOTES), NPROC as i32);
    if pid != NONE {
        return flagged(p, NOTE_ENDED, pid);
    }
    // Counted but none set: the count was kept wrong. Mend it, so that a
    // mistake costs walks, never a notice.
    p.set(PCB_NFLAGS, 0);
    NONE
}

/// receive's result for a counted flag first_flag took (and cleared).
fn flagged(p: Proc, what: Word, of: i32) -> i32 {
    p.set(PCB_NFLAGS, p.get(PCB_NFLAGS) - 1);
    notice(p, what, of as Word)
}

/// The first caller marked for server `p` (PCB_INTR, signal.rs,
/// mark_held) that is still held by `p` and should be answered now
/// (signal::should_answer: a signal its mask lets in waits, or its
/// process is stopped), or NONE. Each mark for `p` it passes is cleared,
/// so a mark names a call at most once, and a mark whose call was
/// answered, whose signal was taken, or whose stop was undone, since
/// names nobody.
fn interrupted_caller(p: Proc) -> i32 {
    let me = p.pid() as i32;
    for c in Proc::table() {
        if load_small_at(c.0, PCB_INTR) != 0 && load_small_at(c.0, PCB_PEER) == me {
            c.set(PCB_INTR, 0);
            if c.is(ST_REPLY) && signal::should_answer(c) {
                return c.pid() as i32;
            }
        }
    }
    NONE
}

/// No flag set (first_set, first_flag).
const NONE: i32 = -1;

/// The first record calling process `me` among those from `start` up
/// to `end`, taken in the order of a lap of the table that starts at
/// `after` and wraps: from `after` (or `start`, if later) up to `end`,
/// then from `start` up to `after`. Null for none.
fn next_caller(after: *mut u8, start: *mut u8, end: *mut u8, me: Word) -> *mut u8 {
    let c = first_caller(after.max(start), end, me);
    if !c.is_null() {
        return c;
    }
    first_caller(start, after.min(end), me)
}

/// The first record from `at` up to `end` calling process `me` whose
/// process is not halted (stopped or held), or null. A halted caller's
/// call stays queued, whole, until it goes on: taken now, it could be
/// handed what comes for whoever runs next (console input typed after
/// Ctrl-Z). unpark wakes the server when it does. The test is here, so
/// that the bounded walk and receive's fallback lap both make it.
///
/// The caller's own PCB_SIGNOTE filters first, one small load, and only a
/// caller with its note set is asked about its process: while a process
/// is halted, each of its threads waiting in a call has its note set.
/// stop() and jobs.tst's join set the note as they halt it; renote keeps it set
/// while halted, so neither a thread that clears it in sigmask or
/// sigreturn on another hart before it parks nor a thread started then
/// (inherit_thread) is without one; rk_signal clears it only for the
/// thread resuming, after its own halted test, or for an ending process,
/// whose queued threads thread::end has already taken out of their calls;
/// and unpark recomputes it only once the process may go on. Checking
/// halted alone cost the benchmark 0.69% of its steps with no process
/// stopped (docs/decisions/2026-12-03-receive-takes-no-queued-call-of-a-stopped-process.md).
#[inline(always)]
fn first_caller(mut at: *mut u8, end: *mut u8, me: Word) -> *mut u8 {
    while at < end {
        let c = Proc(at);
        if c.is(ST_CALL)
            && c.get(PCB_PEER) == me
            && (load_small_at(c.0, PCB_SIGNOTE) == 0 || !signal::halted(c.space()))
        {
            return at;
        }
        at = at.wrapping_offset(PCB_SIZE as isize);
    }
    core::ptr::null_mut()
}

/// How many records from `at` up to `end` call process `me`. receive
/// asks once its walk of the calling slots found no caller to take
/// there, so each one counted is halted (first_caller passed it over);
/// when they are every caller PCB_CALLERS counts, it sleeps without the
/// lap of the table. Counted then, under the kernel lock, rather than
/// kept as a second count through every stop, continue, kill and end.
/// It trusts that PCB_CALLERS never counts fewer callers than wait,
/// which holds because call is the only way into ST_CALL and every way
/// out goes through receive or Proc::ready. Never inlined: inlined,
/// receive's frame grew, and a rouse with no caller at all cost 342
/// steps more (4,793 against 4,451, tests/test_ipc.py's
/// idle_receive_steps).
#[inline(never)]
fn callers_in(mut at: *mut u8, end: *mut u8, me: Word) -> i32 {
    let mut n = 0;
    while at < end {
        let c = Proc(at);
        if c.is(ST_CALL) && c.get(PCB_PEER) == me {
            n += 1;
        }
        at = at.wrapping_offset(PCB_SIZE as isize);
    }
    n
}

/// Which of the `n` flag trytes at `at` is the first set, cleared; NONE.
#[inline(always)]
fn first_set(at: *mut u8, n: i32) -> i32 {
    let mut k = 0;
    while k < n {
        let t = at.wrapping_offset(k as isize);
        if trytes::get(t) != 0 {
            trytes::put(t, 0);
            return k;
        }
        k += 1;
    }
    NONE
}

/// first_set for `n` flags, a multiple of 3, from `at`, where `at + 1`
/// is a word's first tryte, so that a word at a time tells whether any
/// of its three is (include/layout.s asserts both). Each flag is 0 or 1,
/// so a word of them fits an i32.
#[inline(always)]
fn first_flag(at: *mut u8, n: i32) -> i32 {
    let mut w = at;
    let end = at.wrapping_offset(n as isize);
    while w < end {
        if load_small_at(w, 1) != 0 {
            let k = (w as isize - at as isize) as i32;
            return k + first_set(w, 3);
        }
        w = w.wrapping_offset(3);
    }
    NONE
}

/// receive's result for a notice: what it is, and of which.
fn notice(p: Proc, what: Word, of: Word) -> i32 {
    p.set(PCB_A1, what);
    p.set(PCB_A2, of);
    done(p, FROM_KERNEL)
}

/// reply(pid, w1, w2, w3, w4): the caller's call returns them. What the
/// server reserved for the call and did not fill is free again.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_reply(p: *mut u8) -> i32 {
    let p = Proc(p);
    let Some(c) = client_of(p, p.get(PCB_A1)) else {
        return done(p, E_NOPROC);
    };
    desc::release(p, c);
    c.set(PCB_A0, p.get(PCB_A2));
    c.set(PCB_A1, p.get(PCB_A3));
    c.set(PCB_A2, p.get(PCB_A4));
    c.set(PCB_A3, p.get(PCB_A5));
    c.ready();
    done(p, 0)
}

/// pass(pid, to, x, y): the call of `pid`, which the caller holds, goes
/// to server `to` as if `pid` had called it there, with the words
/// PASSED, the caller's process, x and y. PASSED is below every IO_
/// operation, so neither a call nor a descriptor sends it, and `to` knows
/// the call came through the passer, and which one. The passer's
/// reservations for the call are freed, as a reply frees them. When it
/// fails the passer still holds the call, to answer itself (#297).
///
/// The caller's a1..a5 become the passed call's, as a descriptor call's
/// are rewritten (desc.rs, io): its a4 and a5 come back as x and y.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_pass(p: *mut u8) -> i32 {
    let p = Proc(p);
    let Some(c) = client_of(p, p.get(PCB_A1)) else {
        return done(p, E_NOPROC);
    };
    let to = p.get(PCB_A2);
    let Some(q) = Proc::alive(to) else {
        return done(p, E_NOPROC);
    };
    if q == p || q == c {
        return done(p, E_SELF);
    }
    desc::release(p, c);
    c.set(PCB_A1, to);
    c.set(PCB_A2, PASSED);
    c.set(PCB_A3, p.space().pid());
    c.set(PCB_A4, p.get(PCB_A3));
    c.set(PCB_A5, p.get(PCB_A4));
    call(c);
    // Queued now, as a call is: a caught signal that waits cuts it
    // short, as it would have one made just now (rk_syscall). Nothing
    // of it has happened at `to` yet.
    if load_small_at(c.0, PCB_SIGNOTE) != 0 {
        signal::interrupt_sleeper(c);
    }
    done(p, 0)
}

const _: () = assert!(PASSED < IO_FIRST);

/// copyin(pid, from, to, n): from the caller's memory to the server's.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_copyin(p: *mut u8) -> i32 {
    let p = Proc(p);
    let r = client_of(p, p.get(PCB_A1)).map_or(E_NOPROC, |c| {
        copy_mem(c, p.get(PCB_A2), p, p.get(PCB_A3), p.get(PCB_A4))
    });
    done(p, r)
}

/// copyout(pid, from, to, n): from the server's memory to the caller's.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_copyout(p: *mut u8) -> i32 {
    let p = Proc(p);
    let r = client_of(p, p.get(PCB_A1)).map_or(E_NOPROC, |c| {
        copy_mem(p, p.get(PCB_A2), c, p.get(PCB_A3), p.get(PCB_A4))
    });
    done(p, r)
}

/// notify(pid): mark the caller in process pid's PCB_SIGNALS and wake it
/// if it sleeps in receive. Nothing waits: a process may notify a server
/// it also calls, and the server may notify a process that is calling
/// it.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_notify(p: *mut u8) -> i32 {
    let p = Proc(p);
    let r = match Proc::alive(p.get(PCB_A1)) {
        None => E_NOPROC,
        Some(q) if q == p => E_SELF,
        Some(q) => {
            q.flag_on(PCB_SIGNALS + p.pid());
            q.rouse();
            0
        }
    };
    done(p, r)
}

/// The result of the caller's system call is `r`, and it goes on.
fn done(p: Proc, r: Word) -> i32 {
    p.set(PCB_A0, r);
    RESUME
}

/// Process `pid`, if it is alive and waiting for `p`'s reply (ST_REPLY,
/// its PCB_PEER `p`); else none, which is E_NOPROC. Waiting for a reply
/// it is alive, and its PCB_PEER a process number (call set it).
#[inline(always)]
pub fn client_of(p: Proc, pid: Word) -> Option<Proc> {
    if pid < 0 || pid >= NPROC {
        return None;
    }
    let c = Proc::of(pid);
    (c.is(ST_REPLY) && Proc::of(c.get(PCB_PEER)) == p).then_some(c)
}

/// Process `pid`, in `p`, has ended (bury). Tell every process that
/// receives, and its parent, whether it has received yet or not (so init
/// hears of a server that ends before init first receives), and fail the
/// calls made to it, freeing what it reserved for those it held.
#[unsafe(no_mangle)]
pub extern "C" fn rk_ipc_ended(p: *mut u8, pid: i32) {
    let p = Proc(p);
    let pid = pid as Word;
    p.clear_alarm(); // nobody to ring for now
    let parent = p.get(PCB_PARENT);
    let parent = (parent >= 0).then(|| Proc::of(parent));
    for q in Proc::table() {
        if q == p || q.is(ST_EXITED) {
            continue;
        }
        if q.get(PCB_SERVES) != 0 || Some(q) == parent {
            q.flag_on(PCB_NOTES + pid);
            q.flag_off(PCB_SIGNALS + pid); // a notification from it is stale now
            q.rouse();
        }
        if (q.is(ST_CALL) || q.is(ST_REPLY)) && q.get(PCB_PEER) == pid {
            desc::release(p, q);
            q.set(PCB_A0, E_NOPROC); // its call fails
            q.ready();
        }
    }
}

/// Copy `n` trytes from `from` in process `src` to `to` in process
/// `dst`. It checks the whole of both ranges first, so it copies all or
/// nothing: 0, or E_FAULT.
pub fn copy_mem(src: Proc, from: Word, dst: Proc, to: Word, n: Word) -> Word {
    // Most copies are a few trytes, within a page on each side: one
    // look at each, then one copy.
    let (a, b) = (user_at(src, from), user_at(dst, to));
    if !a.is_null() && !b.is_null() && n >= 0 && n <= page_left(from).min(page_left(to)) {
        trytes::copy(a, b, n as usize);
        return 0;
    }
    if n < 0 || !each_chunk(src, from, dst, to, n, |_, _, _| ()) {
        return E_FAULT;
    }
    each_chunk(src, from, dst, to, n, |a, b, k| {
        trytes::copy(a, b, k as usize)
    });
    0
}

/// Call `f` with where each piece of the copy is in the kernel and its
/// length, a piece ending where either side's page does; false, having
/// stopped, at a tryte either process does not have.
fn each_chunk(
    src: Proc,
    mut from: Word,
    dst: Proc,
    mut to: Word,
    mut n: Word,
    mut f: impl FnMut(*mut u8, *mut u8, Word),
) -> bool {
    while n > 0 {
        let (a, b) = (user_at(src, from), user_at(dst, to));
        if a.is_null() || b.is_null() {
            return false;
        }
        let k = page_left(from).min(page_left(to)).min(n);
        f(a, b, k);
        from += k;
        to += k;
        n -= k;
    }
    true
}
