// What the kernel tells about itself, for system tools: its log (bin/dmesg),
// a summary of the machine and its use (bin/uname, bin/uptime, bin/free,
// bin/top) and each hart's use of its time. The kernel only reports; the
// tools format.

use harts;
use kdata;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_NOHART;
use layout::HARTINFO;
use layout::HART_MAX;
use layout::HI_IDLE;
use layout::HI_LOCK;
use layout::HI_STARTED;
use layout::HI_STARTEDH;
use layout::HI_TIME;
use layout::HI_TIMEH;
use layout::HI_USER;
use layout::LOG_SIZE;
use layout::NPROC;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::RELEASE_MAX;
use layout::SI_BOOTED;
use layout::SI_FREE;
use layout::SI_HARTS;
use layout::SI_LOAD1;
use layout::SI_LOAD15;
use layout::SI_LOAD5;
use layout::SI_NPROC;
use layout::SI_PAGES;
use layout::SI_PROCS;
use layout::SI_RELEASE;
use layout::SI_TICKS;
use layout::SI_TIME;
use layout::SI_TIMEH;
use layout::ST_EXITED;
use layout::SYSINFO;
use mem::page_left;
use mem::record;
use mem::user_at;
use proc::Proc;
use word::Time;
use word::copy;
use word::store;
use word::store_tryte;

// log(buffer, n, from): copy at most n code points of the log, from the
// from-th the kernel ever printed, to buffer: a0 = how many, a1 = where the
// next read starts. A reader that fell behind starts at the oldest the log
// still keeps; one ahead of the log gets 0. A buffer that runs off the end of
// its page gets as many as fit.
pub fn log(p: Proc) -> Word {
    let n = p.get(PCB_A2);
    if n < 0 {
        return E_INVAL;
    }
    let printed = kdata::log_pos(); // code points ever printed
    let oldest = builtin::max(printed - LOG_SIZE, 0);
    let next = builtin::min(builtin::max(p.get(PCB_A3), oldest), printed);
    let mut count = builtin::min(printed - next, n);
    if count > 0 {
        let buffer = user_at(p, p.get(PCB_A1));
        if buffer == 0 {
            return E_FAULT;
        }
        count = builtin::min(count, page_left(p.get(PCB_A1)));
        // The log is a ring of LOG_SIZE trytes: at most two runs.
        let start = next % LOG_SIZE;
        let first = builtin::min(count, LOG_SIZE - start);
        copy(buffer, kdata::log_base() + start, first);
        copy(buffer + first, kdata::log_base(), count - first);
    }
    p.set(PCB_A1, next + count);
    count
}

// info(buffer): the SI_ words at buffer: the clock, memory, the process table
// and harts, and the kernel's version.
pub fn info(p: Proc) -> Word {
    let b = match record(p, p.get(PCB_A1), SYSINFO) {
        Some(b) => b,
        None => return E_FAULT,
    };
    let now = Time::now();
    store(b.at(SI_TIME), now.low);
    store(b.at(SI_TIMEH), now.high);
    store(b.at(SI_TICKS), kdata::ticks());
    store(b.at(SI_PAGES), kdata::ram_pages());
    store(b.at(SI_FREE), kdata::free_count());
    store(b.at(SI_NPROC), NPROC);
    store(b.at(SI_PROCS), slots_in_use());
    store(b.at(SI_HARTS), harts::harts_present());
    store(b.at(SI_BOOTED), kdata::booted());
    store(b.at(SI_LOAD1), kdata::load_avg(0));
    store(b.at(SI_LOAD5), kdata::load_avg(1));
    store(b.at(SI_LOAD15), kdata::load_avg(2));
    // The version, 0-padded; the last is always the end.
    let mut ended = false;
    for i in 0..RELEASE_MAX + 1 {
        let c = if ended || i == RELEASE_MAX { 0 } else { kdata::version(i) };
        ended = c == 0;
        store_tryte(b.at(SI_RELEASE + i), c);
    }
    0
}

fn slots_in_use() -> Word {
    let mut n = 0;
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if q.state() != ST_EXITED {
            n += 1;
        }
        q = q.next();
    }
    n
}

// hartinfo(hart, buffer): the HI_ words of hart `hart` at buffer: when the
// kernel started it, and the ticks it has spent running processes, waiting
// for work and waiting for the kernel lock since. bin/top takes differences
// between two calls for each hart's share of user, kernel and idle time.
pub fn hartinfo(p: Proc) -> Word {
    let h = p.get(PCB_A1);
    if !harts::present(h) {
        return E_NOHART;
    }
    let b = match record(p, p.get(PCB_A2), HARTINFO) {
        Some(b) => b,
        None => return E_FAULT,
    };
    let k = h + HART_MAX;
    let started = kdata::hart_started(k);
    store(b.at(HI_STARTED), started.low);
    store(b.at(HI_STARTEDH), started.high);
    // Counted so far, and the stretch it is in now, if any: a hart adds a
    // stretch of user mode or of waiting only once it ends. The clock
    // first, then the words a hart writes without the lock (hart_left,
    // hart_woke), each taken as the stretch's end only if it is no later
    // than the clock: one written after it means the stretch was still
    // open then. So a reading neither passes HI_TIME nor shows less than
    // an earlier one (tests/test_proc_times.py).
    let now = Time::now();
    store(b.at(HI_TIME), now.low);
    store(b.at(HI_TIMEH), now.high);
    // A hart in user mode: up to now, or to when it trapped, if it has
    // since and waits for the lock to count it (kernel/trap.s).
    let ran = kdata::hart_ran(k);
    let left = kdata::hart_left(k);
    let ended = if left - ran > 0 && now.low - left >= 0 { left } else { now.low };
    store(b.at(HI_USER), kdata::hart_user(k) + since(ran, ended));
    // An idle hart that woke and now waits for the lock (this hart holds
    // it) was idle only until its wfi ended: the rest is HI_LOCK's, once
    // it has the lock.
    let woke = kdata::hart_woke(k);
    let until = if woke != 0 && now.low - woke >= 0 { woke } else { now.low };
    store(b.at(HI_IDLE), kdata::hart_idle(k) + since(kdata::hart_waits(k), until));
    // A wait for the lock counts once it ends: this hart holds the lock, so
    // only another may be waiting, and its stretch shows at its next call.
    store(b.at(HI_LOCK), kdata::hart_lock(k));
    0
}

// The ticks from low word `then` to `now`, or 0 if `then` is 0, no time. A
// stretch may straddle +H27, where the low word wraps, and the subtraction
// wraps with it.
fn since(then: Word, now: Word) -> Word {
    if then == 0 { 0 } else { builtin::max(now - then, 0) }
}
