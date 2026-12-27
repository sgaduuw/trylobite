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
use layout::LOCK_C;
use layout::LOCK_CLOCK;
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
use lock;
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
    // Found before C, which is the last lock: user_at may grow a stack.
    let buffer = if n > 0 { user_at(p, p.get(PCB_A1)) } else { 0 };
    lock::take(kdata::con_lk(), LOCK_C); // the log, as kernel/console.s writes it
    let printed = kdata::log_pos(); // code points ever printed
    let oldest = builtin::max(printed - LOG_SIZE, 0);
    let next = builtin::min(builtin::max(p.get(PCB_A3), oldest), printed);
    let mut count = builtin::min(printed - next, n);
    if count > 0 && buffer != 0 {
        count = builtin::min(count, page_left(p.get(PCB_A1)));
        // The log is a ring of LOG_SIZE trytes: at most two runs.
        let start = next % LOG_SIZE;
        let first = builtin::min(count, LOG_SIZE - start);
        copy(buffer, kdata::log_base() + start, first);
        copy(buffer + first, kdata::log_base(), count - first);
    }
    lock::give(kdata::con_lk(), LOCK_C);
    if count > 0 && buffer == 0 {
        return E_FAULT;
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
    lock::take(kdata::clock_lk(), LOCK_CLOCK);
    let booted = kdata::booted();
    lock::give(kdata::clock_lk(), LOCK_CLOCK);
    store(b.at(SI_BOOTED), booted);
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
    // Its counters at one moment: read between two looks at its sequence
    // count, and again if one of its windows overlapped (design 5.5).
    let mut started = kdata::hart_started(k);
    let mut now = Time::now();
    let mut user = 0;
    let mut idle = 0;
    let mut waited = 0;
    loop {
        let s = lock::read_begin(k);
        started = kdata::hart_started(k);
        // Counted so far, and the stretch it is in now, if any: a hart adds
        // a stretch of user mode or of waiting only once it ends.
        now = Time::now();
        // An end may pass this look's clock, where another look raised a
        // floor from a later one: the look then shows that end as its time,
        // so it never counts past the time it shows (the review of a98b1a4).
        let mut last = now.low;
        let ran = kdata::hart_ran(k);
        let mut running = 0;
        if ran != 0 {
            let end = user_end(k, ran, now.low);
            last = later(last, end);
            running = end - ran;
        }
        user = kdata::hart_user(k) + running;
        let waits = kdata::hart_waits(k);
        let mut dozing = 0;
        if waits != 0 {
            let end = idle_end(k, now.low);
            last = later(last, end);
            dozing = end - waits;
        }
        idle = kdata::hart_idle(k) + dozing;
        now = now.plus(last - now.low);
        // A wait for a lock counts once it ends, and shows at the next call.
        waited = kdata::hart_lock(k);
        if lock::read_same(k, s) {
            break;
        }
    }
    store(b.at(HI_STARTED), started.low);
    store(b.at(HI_STARTEDH), started.high);
    store(b.at(HI_TIME), now.low);
    store(b.at(HI_TIMEH), now.high);
    store(b.at(HI_USER), user);
    store(b.at(HI_IDLE), idle);
    store(b.at(HI_LOCK), waited);
    0
}

// Where a look at `now`, in a read of hart k's words, ends hart k's stretch
// of user mode, begun at `ran` (not 0): when it trapped (hart_left), if that
// is after `ran` and no later than `now`, and never before the floor
// hart_seen, which ktrap counts the stretch at least as far as. A word
// written after the look's clock means the stretch was still open then.
// One the look finds still open it ends at the later of `now` and the
// floor: it raises the floor to `now` first and then looks again, as ktrap stores hart_left before it
// reads the floor, so either ktrap sees the floor or this sees the trap
// (design section 5.5). So no look shows less than an earlier look (kernel/
// trap.s, tests/test_proc_times.py). A process's stretch is its hart's
// while it runs.
pub fn user_end(k: Word, ran: Word, now: Word) -> Word {
    let left = kdata::hart_left(k);
    if left - ran > 0 && now - left >= 0 {
        return later(left, kdata::hart_seen(k));
    }
    let floor = lock::raise(kdata::hart_seen_at(k), now);
    let again = kdata::hart_left(k);
    if again - ran > 0 && now - again >= 0 { later(again, floor) } else { floor }
}

// The same for hart k's idle under way: when its wfi ended (hart_woke), if
// it has and that is no later than `now`; kernel/sched.s's idle stores
// hart_woke before it reads the floor hart_dozed.
fn idle_end(k: Word, now: Word) -> Word {
    let woke = kdata::hart_woke(k);
    if woke != 0 && now - woke >= 0 {
        return later(woke, kdata::hart_dozed(k));
    }
    let floor = lock::raise(kdata::hart_dozed_at(k), now);
    let again = kdata::hart_woke(k);
    if again != 0 && now - again >= 0 { later(again, floor) } else { floor }
}

// The later of two of the clock's low words, right across the wrap.
pub fn later(a: Word, b: Word) -> Word {
    if b - a > 0 { b } else { a }
}
