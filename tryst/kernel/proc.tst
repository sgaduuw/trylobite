// A process record, the PCB_ words kernel/*.s keeps for each slot of the
// process table (include/layout.s), by its address.

use kdata;
use layout::NPROC;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_ALARM;
use layout::PCB_ALARMH;
use layout::PCB_CALLERS;
use layout::PCB_PEER;
use layout::PCB_PENDING;
use layout::PCB_RETRY;
use layout::PCB_SIZE;
use layout::PCB_SPACE;
use layout::PCB_STATE;
use layout::ST_CALL;
use layout::ST_READY;
use layout::ST_RECEIVE;
use sched;
use word::Time;
use word::load;
use word::store;

extern fn rk_wake_one();

// A process's record.
#[derive(Copy, Clone, Eq)]
pub struct Proc {
    at: Word, // its address, in the process table
}

impl Proc {
    // The record at address `at`, which kernel/*.s and the Rust hand over.
    pub fn at(at: Word) -> Proc {
        debug_assert(at >= kdata::procs_at() && at < Proc::end());
        debug_assert((at - kdata::procs_at()) % PCB_SIZE == 0);
        Proc { at: at }
    }

    // Process `pid`'s record. A number from a register or user memory is
    // checked first: one outside 0..NPROC would name other memory.
    pub fn of(pid: Word) -> Proc {
        debug_assert(pid >= 0 && pid < NPROC);
        Proc { at: kdata::procs_at() + pid * PCB_SIZE }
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

    // The record's PCB_ word at `field`.
    pub fn get(self, field: Word) -> Word {
        load(self.at + field)
    }

    pub fn set(self, field: Word, w: Word) {
        store(self.at + field, w)
    }

    pub fn state(self) -> Word {
        self.get(PCB_STATE)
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
    // below 1 has come once the kernel runs, and the Rust's set_alarm keeps
    // 0 as 1.
    pub fn has_alarm(self) -> bool {
        self.get(PCB_ALARM) != 0 || self.get(PCB_ALARMH) != 0
    }

    pub fn clear_alarm(self) {
        self.set(PCB_ALARMH, 0);
        self.set(PCB_ALARM, 0);
    }

    // Make it ready and ring a hart for it.
    pub fn ready(self) {
        if self.state() == ST_CALL {
            // Its call is off (killed, or the server ended): the server
            // counts one caller fewer.
            let q = Proc::of(self.get(PCB_PEER));
            q.set(PCB_CALLERS, q.get(PCB_CALLERS) - 1);
        }
        self.set(PCB_STATE, ST_READY);
        sched::enqueue(self);
        // SAFETY: the Rust's wake_one (harts.rs), under the kernel lock.
        unsafe { rk_wake_one() }
    }

    // A notice waits for it (its alarm): note that receive should look,
    // and wake it if it sleeps in receive, to run that call again.
    pub fn rouse(self) {
        self.set(PCB_PENDING, 1);
        if self.state() == ST_RECEIVE {
            self.set(PCB_RETRY, 1);
            self.ready();
        }
    }
}
