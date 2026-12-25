// Processes as system tools see them: what each is (proc, name), and waiting
// for the clock (sleep, alarm). The kernel keeps a name and a count of
// user-mode ticks in each record for this; the tools format.

use layout::ALARM_NOTICE;
use layout::ALARM_SIGNAL;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_NOPROC;
use layout::PAGES_PER_PROCESS;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_CPU;
use layout::PCB_MAPPED;
use layout::PCB_NAME;
use layout::PCB_PARENT;
use layout::PCB_SIGALRM;
use layout::PCB_SIGCATCH;
use layout::PCB_SIGIGN;
use layout::PCB_SIGMASK;
use layout::PCB_STATE;
use layout::PI_CPU;
use layout::PI_NAME;
use layout::PI_PAGES;
use layout::PI_PARENT;
use layout::PI_SIGCATCH;
use layout::PI_SIGIGN;
use layout::PI_SIGMASK;
use layout::PI_STATE;
use layout::PROCINFO;
use layout::PROC_NAME;
use layout::PROC_NAME_MAX;
use layout::ST_DYING;
use layout::ST_EXITED;
use layout::ST_SLEEP;
use layout::ST_STOPPED;
use layout::ST_ZOMBIE;
use mem::page_left;
use mem::record;
use mem::user_at;
use proc::Proc;
use proc::is_pid;
use sched;
use word::Time;
use word::load_tryte;
use word::store;
use word::store_tryte;

// proc(pid, buffer): the PI_ words of process or thread pid at buffer.
pub fn info(p: Proc) -> Word {
    let pid = p.get(PCB_A1);
    if !is_pid(pid) || Proc::of(pid).state() == ST_EXITED {
        return E_NOPROC; // out of range, or a free slot
    }
    let q = Proc::of(pid);
    let b = match record(p, p.get(PCB_A2), PROCINFO) {
        Some(b) => b,
        None => return E_FAULT,
    };
    let mut state = q.state();
    if state != ST_ZOMBIE && state != ST_DYING && q.space().halted() {
        state = ST_STOPPED; // whatever its threads are doing, it is stopped
    }
    store(b.at(PI_STATE), state);
    store(b.at(PI_PARENT), q.get(PCB_PARENT));
    let pages = if state == ST_ZOMBIE {
        0 // none once it has ended
    } else {
        // Its tables, and every page of its own they map: its image's, its
        // stack's, its windows' and its heap's (a thread's record has none).
        PAGES_PER_PROCESS - 1 + builtin::max(q.get(PCB_MAPPED), 1)
    };
    store(b.at(PI_PAGES), pages);
    store(b.at(PI_CPU), q.get(PCB_CPU));
    for k in 0..PROC_NAME {
        store_tryte(b.at(PI_NAME + k), load_tryte(q.addr() + PCB_NAME + k));
    }
    // Signals: the slot's own mask, as a thread's is its own, and its
    // process's actions (consd's SIGTTIN decides by them).
    store(b.at(PI_SIGMASK), q.get(PCB_SIGMASK));
    store(b.at(PI_SIGIGN), q.space().get(PCB_SIGIGN));
    store(b.at(PI_SIGCATCH), q.space().get(PCB_SIGCATCH));
    0
}

// name(string): name the caller after the string at a1.
pub fn name(p: Proc) -> Word {
    let at = user_at(p, p.get(PCB_A1));
    if at == 0 {
        return E_FAULT;
    }
    set_name(p, at, page_left(p.get(PCB_A1)));
    0
}

// Name `p` after the string at `at`, in at most `left` trytes: its part after
// the last /, PROC_NAME_MAX code points of it at most, 0-padded.
pub fn set_name(p: Proc, at: Word, left: Word) {
    let mut start = 0; // where the name starts so far
    let mut end = 0;
    while end < left {
        let t = load_tryte(at + end);
        if t == 0 {
            break;
        }
        end += 1;
        if t == '/' {
            start = end; // it starts after the /
        }
    }
    let n = builtin::min(end - start, PROC_NAME_MAX);
    for k in 0..PROC_NAME {
        p.set_tryte(PCB_NAME + k, if k < n { load_tryte(at + start + k) } else { 0 });
    }
}

// sleep(low, high): wait until the clock reaches the time in a1 and a2, its
// low and high words. sched's wake_sleepers, which pick runs while anyone
// sleeps, makes it ready again; a hart with nothing to run sets its timer for
// the earliest (idle, kernel/sched.s). Whether it sleeps.
pub fn sleep(p: Proc) -> bool {
    p.set(PCB_A0, 0); // what it returns, now or once woken
    if Time::now() >= p.until() {
        return false; // that time has come
    }
    p.set(PCB_STATE, ST_SLEEP); // its saved a1 and a2 keep the time
    sched::sleeps_until(p, p.until());
    true
}

// alarm(low, high, how): set the caller's alarm for the time in a1 and a2, as
// sleep's, or cancel it with a time below 0 (NO_ALARM); it gives a notice, or
// with ALARM_SIGNAL sends its process SIGALRM. It waits with the sleepers:
// wake_sleepers rings it.
pub fn alarm(p: Proc) -> Word {
    let how = p.get(PCB_A3);
    if how != ALARM_NOTICE && how != ALARM_SIGNAL {
        return E_INVAL;
    }
    p.set(PCB_SIGALRM, how);
    if p.until() < (Time { high: 0, low: 0 }) {
        p.clear_alarm();
    } else {
        p.set_alarm(p.until());
        sched::sleeps_until(p, p.alarm());
    }
    0
}
