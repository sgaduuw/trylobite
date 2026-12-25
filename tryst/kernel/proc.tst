// A process record, the PCB_ words kernel/*.s keeps for each slot of the
// process table (include/layout.s), by its address.

use harts;
use kdata;
use layout::NPROC;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_ALARM;
use layout::PCB_ALARMH;
use layout::PCB_CALLERS;
use layout::PCB_HELD;
use layout::PCB_NFLAGS;
use layout::PCB_PEER;
use layout::PCB_PENDING;
use layout::PCB_RETRY;
use layout::PCB_SINCE;
use layout::PCB_SIZE;
use layout::PCB_SPACE;
use layout::PCB_STATE;
use layout::PCB_STOP;
use layout::PCB_TCALL;
use layout::PCB_TFUTEX;
use layout::PCB_TIDLE;
use layout::PCB_TOTHER;
use layout::PCB_TREADY;
use layout::PCB_TRUN;
use layout::ST_CALL;
use layout::ST_EXITED;
use layout::ST_FUTEX;
use layout::ST_JOIN;
use layout::ST_LOOKUP;
use layout::ST_READY;
use layout::ST_RECEIVE;
use layout::ST_RECV;
use layout::ST_REPLY;
use layout::ST_RUNNING;
use layout::ST_ZOMBIE;
use sched;
use word::Time;
use word::load;
use word::load_tryte;
use word::store;
use word::store_tryte;

// The PCB_T word that counts the ticks a slot spends in state `st`.
pub fn time_word(st: Word) -> Word {
    if st == ST_RUNNING {
        PCB_TRUN
    } else if st == ST_READY {
        PCB_TREADY
    } else if st == ST_RECEIVE || st == ST_RECV || st == ST_LOOKUP {
        PCB_TIDLE
    } else if st == ST_CALL || st == ST_REPLY {
        PCB_TCALL
    } else if st == ST_FUTEX || st == ST_JOIN {
        PCB_TFUTEX
    } else {
        PCB_TOTHER
    }
}

// Whether `w` is a process number, a slot's: what a register or user memory
// holds may be any word.
pub fn is_pid(w: Word) -> bool {
    w >= 0 && w < NPROC
}

// A process's record.
#[derive(Copy, Clone, Eq)]
pub struct Proc {
    at: Word, // its address, in the process table
}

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

    // Whether `pid`, any word, is the number of one that is alive. An Option goes
    // through memory, some 30 steps: a call as short as send asks this instead.
    pub fn lives(pid: Word) -> bool {
        is_pid(pid) && Proc::of(pid).is_alive()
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
        store(self.at + field, w)
    }

    // Set the record's tryte at `off`, such as one of PCB_IRQS.
    pub fn set_tryte(self, off: Word, c: Word) {
        store_tryte(self.at + off, c)
    }

    pub fn state(self) -> Word {
        self.get(PCB_STATE)
    }

    // Put it in state `st`, counting the ticks it spent in the one it
    // leaves (account). Every change of PCB_STATE comes here, the Rust's
    // through k$account, so the PCB_T words hold every tick of its life;
    // tests/test_proc_times.py checks no other store of it is left.
    pub fn enter(self, st: Word) {
        self.account();
        self.set(PCB_STATE, st);
    }

    // Add the ticks since it entered its present state to that state's
    // PCB_T word, and start counting again from now. A record claim has
    // just cleared (PCB_SINCE 0) has nothing to count yet.
    pub fn account(self) {
        let now = Time::now().low;
        let since = self.get(PCB_SINCE);
        self.set(PCB_SINCE, now);
        if since != 0 {
            let w = time_word(self.state());
            self.set(w, self.get(w) + (now - since));
        }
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

    // Make it ready and ring a hart for it.
    pub fn ready(self) {
        if self.state() == ST_CALL {
            // Its call is off (its server ended): the server counts one caller
            // fewer.
            let q = Proc::of(self.get(PCB_PEER));
            debug_assert(q.get(PCB_CALLERS) > 0);
            q.set(PCB_CALLERS, q.get(PCB_CALLERS) - 1);
        }
        self.enter(ST_READY);
        sched::enqueue(self);
        harts::wake_one();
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
        if self.state() == state {
            self.set(PCB_RETRY, 1);
            self.ready();
        }
    }
}
