// Processes as system tools see them: what each is (proc, name), and waiting
// for the clock (sleep, alarm). The kernel keeps a name and a count of
// user-mode ticks in each record for this; the tools format.

use kdata;
use layout::ALARM_NOTICE;
use layout::ALARM_SIGNAL;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_NOPROC;
use layout::HART_MAX;
use layout::PAGES_PER_PROCESS;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_CPU;
use layout::PCB_HART;
use layout::PCB_MAPPED;
use layout::PCB_NAME;
use layout::PCB_PARENT;
use layout::PCB_RAN;
use layout::PCB_SIGALRM;
use layout::PCB_SIGCATCH;
use layout::PCB_SIGIGN;
use layout::PCB_SIGMASK;
use layout::PCB_SINCE;
use layout::PCB_TCALL;
use layout::PCB_TFUTEX;
use layout::PCB_TLOCK;
use layout::PCB_TIDLE;
use layout::PCB_TOTHER;
use layout::PCB_TREADY;
use layout::PCB_TRUN;
use layout::PI_CALL;
use layout::PI_CPU;
use layout::PI_FUTEX;
use layout::PI_IDLE;
use layout::PI_LOCK;
use layout::PI_NAME;
use layout::PI_OTHER;
use layout::PI_PAGES;
use layout::PI_PARENT;
use layout::PI_READY;
use layout::PI_SIGCATCH;
use layout::PI_SIGIGN;
use layout::PI_SIGMASK;
use layout::PI_STATE;
use layout::PI_SYS;
use layout::PI_TIME;
use layout::PROCINFO;
use layout::PROC_NAME;
use layout::PROC_NAME_MAX;
use layout::ST_DYING;
use layout::ST_EXITED;
use layout::ST_SLEEP;
use layout::ST_STOPPED;
use layout::ST_ZOMBIE;
use info::later;
use info::user_end;
use lock;
use mem::Span;
use mem::page_left;
use mem::record;
use mem::user_at;
use proc::Proc;
use proc::is_pid;
use proc::time_word;
use sched;
use signal;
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
    // q's state, its PCB_T words and its name are its lock's (Proc::enter
    // writes the first two together, and a call without K enters a state
    // under it alone, design 7, C1): taken for them, so the times it shows
    // never go back. Without K (C4a) the slot may have ended and been reaped
    // since the look above, so it is looked at again under its lock.
    lock::hold_ticks(kdata::proc_hold()); // the window, in tests
    q.lock();
    if q.state() == ST_EXITED {
        lock::count(kdata::proc_gone()); // for tests: it came this way
        q.unlock();
        return E_NOPROC;
    }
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
    times(q, b);
    for k in 0..PROC_NAME {
        store_tryte(b.at(PI_NAME + k), load_tryte(q.addr() + PCB_NAME + k));
    }
    // Signals: the slot's own mask, as a thread's is its own, and its
    // process's actions (consd's SIGTTIN decides by them). Read without the
    // PROC they are under (design 3.3), as are the parent and halted above:
    // a word each (halted two, read as one answer), and what consd decides
    // by them is old by the time this returns, with PROC or without. But
    // under q's lock, as the rest: without K (C4a) the slot could be reaped
    // and claimed after it, and its space be another tenant's.
    store(b.at(PI_SIGMASK), q.get(PCB_SIGMASK));
    store(b.at(PI_SIGIGN), q.space().get(PCB_SIGIGN));
    store(b.at(PI_SIGCATCH), q.space().get(PCB_SIGCATCH));
    q.unlock();
    0
}

// Where q's time went, into proc's buffer `b`: its PCB_T words, PCB_CPU of
// them in user mode, each with the stretch it is in now, up to PI_TIME.
// A stretch counts in the state the record holds, not the ST_STOPPED that
// info may show for a halted process: that is where enter will add it.
fn times(q: Proc, b: Span) {
    // Its hart writes PCB_CPU, PCB_RAN and PCB_TLOCK in its window, so they
    // are read between two looks at that hart's sequence count, and again
    // if a window overlapped or the thread moved to another hart meanwhile
    // (design section 5.5). One under way is its hart's, and ends where
    // hartinfo would end it (info.tst, user_end).
    let mut now = Time::now_low();
    let mut cpu = 0;
    let mut waited = 0;
    loop {
        let k = q.get(PCB_HART) + HART_MAX;
        let s = lock::read_begin(k);
        now = Time::now_low();
        let ran = q.get(PCB_RAN); // not 0 from resume until ktrap counts it
        let mut open = 0;
        if ran != 0 {
            let end = user_end(k, ran, now);
            now = later(now, end); // as hartinfo's: never past its own time
            open = end - ran;
        }
        cpu = q.get(PCB_CPU) + open;
        waited = q.get(PCB_TLOCK);
        // The hart again, between two fences (read_same's): resume stores
        // it only inside its window, so a look that sees it moved back to
        // this hart sees that window's count (the review of a98b1a4).
        let same = lock::read_same(k, s);
        let here = q.get(PCB_HART) + HART_MAX == k;
        if same && here && lock::read_same(k, s) {
            break;
        }
    }
    store(b.at(PI_TIME), now);
    store(b.at(PI_CPU), cpu);
    store(b.at(PI_SYS), so_far(q, PCB_TRUN, now) - cpu);
    store(b.at(PI_READY), so_far(q, PCB_TREADY, now));
    store(b.at(PI_IDLE), so_far(q, PCB_TIDLE, now));
    store(b.at(PI_CALL), so_far(q, PCB_TCALL, now));
    store(b.at(PI_FUTEX), so_far(q, PCB_TFUTEX, now));
    store(b.at(PI_OTHER), so_far(q, PCB_TOTHER, now));
    // A wait ktrap is in now is not here yet: it counts as kernel time
    // until it ends, so neither word can show less than it did.
    store(b.at(PI_LOCK), waited);
}

// q's PCB_T word `w`, with the stretch it is in now if that is w's state.
fn so_far(q: Proc, w: Word, now: Word) -> Word {
    let since = q.get(PCB_SINCE);
    let open = since != 0 && time_word(q.state()) == w;
    if open {
        lock::hold(kdata::info_hold()); // a window, in tests: the stretch read, not w
    }
    q.get(w) + if open { now - since } else { 0 }
}

// name(string): name the caller after the string at a1.
pub fn name(p: Proc) -> Word {
    let at = user_at(p, p.get(PCB_A1));
    if at == 0 {
        return E_FAULT;
    }
    p.lock(); // procinfo reads it from other harts
    set_name(p, at, page_left(p.get(PCB_A1)));
    p.unlock();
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
    lock::hold_ticks(kdata::sleep_hold()); // a kill's window, in tests
    p.lock();
    p.enter(ST_SLEEP); // its saved a1 and a2 keep the time
    sched::sleeps_until(p, p.until()); // SCHED, after P (design 6)
    signal::interrupt_sleeper(p);
    p.unlock();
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
    let cancel = p.until() < (Time { high: 0, low: 0 });
    p.lock(); // wake_sleepers tests and clears it under the lock
    p.set(PCB_SIGALRM, how); // P's, with the time: wake_sleepers reads it under P
    if cancel {
        p.clear_alarm();
    } else {
        p.set_alarm(p.until());
    }
    let at = p.alarm();
    p.unlock();
    if !cancel {
        sched::sleeps_until(p, at);
    }
    0
}
