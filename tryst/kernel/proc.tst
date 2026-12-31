// A process record, the PCB_ words kernel/*.s keeps for each slot of the
// process table (include/layout.s), by its address.

use globals;
use kdata;
use lock;
use layout::LOCK_PROC;
use layout::NHANDLE;
use layout::NPROC;
use layout::NSRC;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A5;
use layout::PCB_ALARM;
use layout::PCB_ALARMH;
use layout::PCB_CALLERS;
use layout::PCB_CALLING;
use layout::PCB_CALL_HI;
use layout::PCB_CALL_LO;
use layout::PCB_CLOSED;
use layout::PCB_FULL;
use layout::PCB_GONE;
use layout::PCB_HELD;
use layout::PCB_INTR;
use layout::PCB_INTRS;
use layout::PCB_IRQS;
use layout::PCB_KILLED;
use layout::PCB_LOCK;
use layout::PCB_MAIL;
use layout::PCB_NAME;
use layout::PCB_NFLAGS;
use layout::PCB_NOTES;
use layout::PCB_PEER;
use layout::PCB_PENDING;
use layout::PCB_PINNED;
use layout::PCB_RANG;
use layout::PCB_RESV;
use layout::PCB_RETRY;
use layout::PCB_SERVES;
use layout::PCB_SIGALRM;
use layout::PCB_SIGNOTE;
use layout::PCB_SINCE;
use layout::PCB_SIZE;
use layout::PCB_SPACE;
use layout::PCB_STATE;
use layout::PCB_STOP;
use layout::PCB_TURN;
use layout::PCB_NOTE_NEXT;
use layout::PROC_NAME;
use layout::ST_CALL;
use layout::ST_EXITED;
use layout::ST_LOADING;
use layout::ST_READY;
use layout::ST_RECEIVE;
use layout::ST_RUNNING;
use layout::ST_ZOMBIE;
use sched;
use word::Time;
use word::load;
use word::load_tryte;
use word::store;
use word::store_tryte;

// The PCB_T word that counts the ticks a slot spends in state `st`, one of
// ST_LOADING to ST_RUNNING: kernel/data.s's state_word, one load, since
// enter asks on every change of state.
pub fn time_word(st: Word) -> Word {
    // SAFETY: st is a state, so a word of the 16 in kernel/data.s, which never
    // changes; a raw load, as the array's bounds check would cost every change.
    load(unsafe { builtin::addr(globals::state_word) as Word } + 3 * (st - ST_LOADING))
}

// PROC, the process tree's and its lifecycle's lock: what ends a process, buries
// it and sends it signals (design section 2). The first in the order, so taken
// only with nothing else held.
pub fn lock_proc() {
    lock::take(kdata::proc_lk(), LOCK_PROC);
}

pub fn unlock_proc() {
    lock::give(kdata::proc_lk(), LOCK_PROC);
}

pub fn proc_held() -> bool {
    lock::held(kdata::proc_lk())
}

// Whether `w` is a process number, a slot's: what a register or user memory
// holds may be any word.
pub fn is_pid(w: Word) -> bool {
    w >= 0 && w < NPROC
}

// Whether the record's word or tryte at `f` is one P[x] owns (design 3.3):
// what waits on its sleep and what others tell it, and its name.
fn p_owns(f: Word) -> bool {
    (f >= PCB_A0 && f <= PCB_A5)
        || f == PCB_MAIL
        || f == PCB_FULL
        || f == PCB_PEER
        || f == PCB_KILLED
        || (f >= PCB_IRQS && f < PCB_IRQS + NSRC)
        || f == PCB_RETRY
        || f == PCB_PENDING
        || f == PCB_CALLERS
        || f == PCB_SERVES
        || f == PCB_CALL_LO
        || f == PCB_CALL_HI
        || f == PCB_INTRS
        || f == PCB_RESV
        || f == PCB_NFLAGS
        || f == PCB_TURN
        || f == PCB_NOTE_NEXT
        || f == PCB_ALARM
        || f == PCB_ALARMH
        || f == PCB_SIGALRM
        || f == PCB_SIGNOTE
        || f == PCB_PINNED
        || f == PCB_GONE
        || (f >= PCB_CLOSED && f < PCB_CLOSED + NHANDLE)
        || (f >= PCB_NAME && f < PCB_NAME + PROC_NAME)
        || (f >= PCB_RANG && f < PCB_NOTES + NPROC)
        || (f >= PCB_CALLING && f < PCB_CALLING + NPROC)
}

// A process's record.
#[derive(Copy, Clone, Eq)]
pub struct Proc {
    at: Word, // its address, in the process table
}

extern fn kptake(at: Word);
extern fn kpgive(at: Word);
extern fn ptry(lock: Word) -> Word;
extern fn kfold(at: Word);

impl Proc {
    // The record at address `at`, which kernel/*.s hands over.
    pub fn at(at: Word) -> Proc {
        debug_assert(at >= kdata::procs_at() && at < Proc::end());
        debug_assert((at - kdata::procs_at()) % PCB_SIZE == 0);
        Proc { at: at }
    }

    // Process `pid`'s record. A number from a register or user memory is
    // checked first: one outside 0..NPROC would name other memory.
    pub fn of(pid: Word) -> Proc {
        debug_assert(is_pid(pid));
        Proc { at: kdata::procs_at() + pid * PCB_SIZE }
    }

    // Process `pid`'s record if there is one and it is alive, for any word.
    pub fn alive(pid: Word) -> Option[Proc] {
        if Proc::lives(pid) { Some(Proc::of(pid)) } else { None }
    }

    // Whether `pid`, any word, is the number of one that is alive and not being
    // buried. An Option goes through memory, some 30 steps: a call as short as
    // send asks this instead.
    pub fn lives(pid: Word) -> bool {
        is_pid(pid) && Proc::of(pid).reachable()
    }

    // Alive, and not marked gone: a call, a send or a notice may still reach it.
    // Tested under its lock, as bury marks it (design 5.6, 8.3), it stays so
    // until that lock goes.
    pub fn reachable(self) -> bool {
        self.is_alive() && self.get(PCB_GONE) == 0
    }

    // Neither a free slot nor ended.
    pub fn is_alive(self) -> bool {
        self.state() != ST_EXITED && self.state() != ST_ZOMBIE
    }

    // The address just past the process table. To walk the table, from
    // Proc::of(0) on: `while p.addr() < end { ...; p = p.next(); }`.
    pub fn end() -> Word {
        kdata::procs_at() + NPROC * PCB_SIZE
    }

    pub fn next(self) -> Proc {
        Proc { at: self.at + PCB_SIZE }
    }

    // P[x], the record's lock (kernel/lock.s, ptake; design section 3.3):
    // taken in rising order, lowest process first, at most four at once, and
    // with checks a take below the last P this hart took while it holds one
    // is a panic. try_lock takes it only if it is free, in any order, and
    // says whether it did.
    pub fn lock(self) {
        // SAFETY: kernel/lock.s's: it writes the record's lock word and this
        // hart's lock_held, lock_plast and lock_owed, no Tryst value.
        unsafe { kptake(self.at) }
    }

    pub fn unlock(self) {
        // SAFETY: as lock's.
        unsafe { kpgive(self.at) }
    }

    pub fn try_lock(self) -> bool {
        // SAFETY: as lock's.
        let took = unsafe { ptry(self.at + PCB_LOCK) };
        took != 0
    }

    // Take it and `o`'s, lowest first, and give both; `o` is another record.
    pub fn lock_with(self, o: Proc) {
        debug_assert(self != o);
        if self.at < o.at {
            self.lock();
            o.lock();
        } else {
            o.lock();
            self.lock();
        }
    }

    pub fn unlock_with(self, o: Proc) {
        self.unlock();
        o.unlock();
    }

    // Take its lock and, while it is in `state` (ST_CALL, its call queued at
    // the server; ST_REPLY, its call held there), its peer's too, lowest first:
    // what a ready out of ST_CALL needs, as it unmarks the server's set, and
    // mark_held, as it marks the server (design 6). A peer below it is tried,
    // and when another hart holds it both are taken in order and the state
    // tested again, as receive does. The peer taken, or itself for none: give
    // both with unlock_peer.
    pub fn lock_peer(self, state: Word) -> Proc {
        self.lock();
        loop {
            if self.state() != state {
                return self;
            }
            let s = Proc::of(self.get(PCB_PEER));
            if s.addr() > self.addr() {
                s.lock();
                return s;
            }
            if s.try_lock() {
                return s;
            }
            self.unlock();
            self.lock_with(s);
            if self.state() == state && self.get(PCB_PEER) == s.pid() {
                return s;
            }
            s.unlock();
        }
    }

    // Whether it waits in `state` for `what` (its saved a1), a thread of
    // process number `space`: what a walk looks for (futex wake, join,
    // wait), first without the record's lock and again with it.
    pub fn waits_in(self, state: Word, space: Word, what: Word) -> bool {
        self.state() == state && self.get(PCB_SPACE) == space && self.get(PCB_A1) == what
    }

    // Enter `st` under its own lock alone.
    pub fn enter_alone(self, st: Word) {
        self.lock();
        self.enter(st);
        self.unlock();
    }

    pub fn unlock_peer(self, s: Proc) {
        if s != self {
            s.unlock();
        }
        self.unlock();
    }

    // Whether this hart holds it.
    pub fn held(self) -> bool {
        lock::held(self.at + PCB_LOCK)
    }

    pub fn addr(self) -> Word {
        self.at
    }

    // The process's number.
    pub fn pid(self) -> Word {
        (self.at - kdata::procs_at()) / PCB_SIZE
    }

    // The process whose address space, descriptors and children it has:
    // itself, or for a thread the process that started it.
    pub fn space(self) -> Proc {
        Proc::of(self.get(PCB_SPACE))
    }

    // Whether it is a thread: a slot running in another's space.
    pub fn is_thread(self) -> bool {
        self.space() != self
    }

    // Whether the process may not run now: stopped, or held since it started.
    pub fn halted(self) -> bool {
        self.get(PCB_STOP) != 0 || self.get(PCB_HELD) != 0
    }

    // The record's PCB_ word at `field`.
    pub fn get(self, field: Word) -> Word {
        load(self.at + field)
    }

    pub fn set(self, field: Word, w: Word) {
        debug_assert(self.may_write(field));
        store(self.at + field, w)
    }

    // Set the record's tryte at `off`, such as one of PCB_IRQS.
    pub fn set_tryte(self, off: Word, c: Word) {
        debug_assert(self.may_write(off));
        store_tryte(self.at + off, c)
    }

    // Whether this hart may write the record's word or tryte at `f` now: the
    // fields P[x] owns (design 3.3) only holding it, and PCB_INTR, which is
    // about the call it makes, holding its server's. Two need none: a record
    // in ST_EXITED, which nothing reaches until its first state change (claim
    // clears it under its lock), and the saved a0..a5 and PCB_RETRY of one
    // running, which are its hart's: others write them only while it sleeps.
    // ponytail: "running" is not "running here", so a waker that wrote a
    // thread another hart runs would pass. PCB_HART cannot say: a retried
    // call (trap.s, retry) runs on the resuming hart before resume stores it.
    // Ask a per-hart word for the thread it runs, if one comes (design 5.5).
    fn may_write(self, f: Word) -> bool {
        // Cheapest first: every write, so every step here costs a checked run.
        if f == PCB_INTR {
            let q = self.get(PCB_PEER);
            return self.state() == ST_EXITED || (is_pid(q) && Proc::of(q).held());
        }
        if self.held() || !p_owns(f) {
            return true;
        }
        let st = self.state();
        st == ST_EXITED || (st == ST_RUNNING && ((f >= PCB_A0 && f <= PCB_A5) || f == PCB_RETRY))
    }

    // The calling set, in server q's record (design sections 3.3, 8.3): tryte
    // c is 1 while process c waits in ST_CALL for q, with PCB_CALLERS their
    // count and PCB_CALL_LO and _HI slots that take them all in, which only
    // narrow where receive looks. These three are their only writers, so
    // receive finds its callers in its own record, never reading theirs.
    pub fn mark_calling(self, c: Word) {
        debug_assert(!self.calling(c));
        let n = self.get(PCB_CALLERS);
        debug_assert(n >= 0);
        if n == 0 || c < self.get(PCB_CALL_LO) {
            self.set(PCB_CALL_LO, c);
        }
        if n == 0 || c > self.get(PCB_CALL_HI) {
            self.set(PCB_CALL_HI, c);
        }
        self.set(PCB_CALLERS, n + 1);
        self.set_tryte(PCB_CALLING + c, 1);
    }

    pub fn unmark_calling(self, c: Word) {
        debug_assert(self.calling(c) && self.get(PCB_CALLERS) > 0);
        self.set_tryte(PCB_CALLING + c, 0);
        self.set(PCB_CALLERS, self.get(PCB_CALLERS) - 1);
    }

    pub fn calling(self, c: Word) -> bool {
        debug_assert(is_pid(c));
        load_tryte(self.at + PCB_CALLING + c) != 0
    }

    pub fn state(self) -> Word {
        self.get(PCB_STATE)
    }

    // Put it in state `st`, adding the ticks since it entered the one it
    // leaves to that state's PCB_T word. Every change of PCB_STATE comes
    // here, so the PCB_T words hold every tick of its life;
    // tests/test_proc_times.py checks no other store of it is left. A
    // record claim has just cleared (PCB_SINCE 0) has nothing to count yet.
    // The low word of the clock: a difference is right for a stretch up to
    // some 44 days; a longer wait (a server idle in receive) comes out wrong
    // by 3^27, negative even, as hartinfo's idle does. On every change of
    // state, so kept short.
    pub fn enter(self, st: Word) {
        debug_assert(self.held()); // its state is P[x]'s (#234, design 4)
        // Out of a call only once its server's set no longer has it: take and
        // ready, the only ways out, unmark it first.
        debug_assert(
            self.state() != ST_CALL || !Proc::of(self.get(PCB_PEER)).calling(self.pid()),
        );
        // SAFETY: kernel/lock.s's: if self runs on this hart, the hart's
        // lock waits so far go to its PCB_TLOCK, in the hart's window.
        unsafe { kfold(self.addr()) };
        let now = Time::now_low();
        let since = self.get(PCB_SINCE);
        self.set(PCB_SINCE, now);
        if since != 0 {
            let w = time_word(self.state());
            self.set(w, self.get(w) + (now - since));
        }
        self.set(PCB_STATE, st);
    }

    // The time a sleeper waits for, in its saved a1 and a2.
    pub fn until(self) -> Time {
        Time { high: self.get(PCB_A2), low: self.get(PCB_A1) }
    }

    // When its alarm goes off, if has_alarm.
    pub fn alarm(self) -> Time {
        Time { high: self.get(PCB_ALARMH), low: self.get(PCB_ALARM) }
    }

    // No alarm is both words 0, never a time it waits for: every time at or
    // below 1 has come once the kernel runs, and set_alarm keeps 0 as 1.
    pub fn has_alarm(self) -> bool {
        self.get(PCB_ALARM) != 0 || self.get(PCB_ALARMH) != 0
    }

    pub fn set_alarm(self, at: Time) {
        self.set(PCB_ALARMH, at.high);
        self.set(PCB_ALARM, if at.high == 0 && at.low == 0 { 1 } else { at.low });
    }

    pub fn clear_alarm(self) {
        self.set(PCB_ALARMH, 0);
        self.set(PCB_ALARM, 0);
    }

    // Make it ready. A hart is rung for it, if one waits, only as the lock
    // goes (harts::wake_one, from resume): the hart that made it ready most
    // often runs it itself, as the caller it blocks does a server.
    pub fn ready(self) {
        if self.state() == ST_CALL {
            // Its call is off (its server ended, it was interrupted, or its
            // handle closed): the server's set is P[server]'s, held with this
            // one (lock_peer).
            debug_assert(Proc::of(self.get(PCB_PEER)).held());
            Proc::of(self.get(PCB_PEER)).unmark_calling(self.pid());
        }
        self.enter(ST_READY);
        sched::enqueue(self);
    }

    // Set the PCB_CLOSED, PCB_SIGNALS or PCB_NOTES flag at `off`, counting it
    // in PCB_NFLAGS if it was not set.
    pub fn flag_on(self, off: Word) {
        if load_tryte(self.at + off) == 0 {
            self.set_tryte(off, 1);
            self.set(PCB_NFLAGS, self.get(PCB_NFLAGS) + 1);
        }
    }

    // Clear such a flag, counting it off if it was set.
    pub fn flag_off(self, off: Word) {
        if load_tryte(self.at + off) != 0 {
            self.set_tryte(off, 0);
            debug_assert(self.get(PCB_NFLAGS) > 0);
            self.set(PCB_NFLAGS, self.get(PCB_NFLAGS) - 1);
        }
    }

    // A notice waits for it (an interrupt, its alarm, a closed handle, a
    // notification, an ending): note that receive should look, and wake it if it
    // sleeps in receive.
    pub fn rouse(self) {
        self.set(PCB_PENDING, 1);
        self.retry_if(ST_RECEIVE);
    }

    // Wake it if it sleeps in `state`, to run its system call again.
    pub fn retry_if(self, state: Word) {
        debug_assert(self.held());
        if self.state() == state {
            self.set(PCB_RETRY, 1);
            self.ready();
        }
    }
}
