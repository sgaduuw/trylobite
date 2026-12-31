// Round-robin scheduling: which process a hart runs next, the sleepers and
// alarms the clock wakes, and what to do when nobody is ready. kernel/sched.s
// keeps what touches the hart itself: leaving, idling with wfi and the lock,
// and halting. SCHED guards the run queue, the sleepers' list, sleepers and
// next_wake, and the load averages (kernel/data.s), taken at every writer as
// if the kernel lock were gone (#234, design phase B).

use down;
use kdata;
use lock;
use layout::ALARM_SIGNAL;
use layout::DOWN_WAIT;
use layout::LOAD_EXP1;
use layout::LOAD_EXP15;
use layout::LOAD_EXP5;
use layout::LOAD_ONE;
use layout::LOAD_PERIOD;
use layout::NPROC;
use layout::PCB_LISTED;
use layout::PCB_QUEUED;
use layout::PCB_RANG;
use layout::PCB_SIGALRM;
use layout::SIGALRM;
use layout::ST_CALL;
use layout::ST_FUTEX;
use layout::ST_JOIN;
use layout::ST_LOOKUP;
use layout::ST_READY;
use layout::ST_RECEIVE;
use layout::ST_RECV;
use layout::ST_REPLY;
use layout::ST_RUNNING;
use layout::ST_SLEEP;
use layout::ST_STOPPED;
use layout::ST_ZOMBIE;
use proc::Proc;
use proc::lock_proc;
use proc::unlock_proc;
use signal;
use word::Time;
use word::load;
use word::store;

extern fn ksched_take();
extern fn ksched_give();
extern fn kfold(at: Word);

// Take and give SCHED (kernel/lock.s, which builds in the lock and its rank:
// a call of lock::take would be one call more on every path that takes it).
pub fn take() {
    // SAFETY: kernel/lock.s's: it writes the lock word and this hart's
    // lock_held and lock_owed, no Tryst value.
    unsafe { ksched_take() }
}

pub fn give() {
    // SAFETY: as take's.
    unsafe { ksched_give() }
}

// pick (lib.tst): the oldest on the run queue that is still ready. One that
// stopped or ended since it joined is passed over: it joins again when ready.
// It is popped under SCHED and tested after, as the state is not SCHED's
// (design section 6). With the queue empty it returns 0 still holding SCHED:
// stuck's verdict and idle's insert (kernel/sched.s) are the same hold as the
// empty test, so a thread made ready meanwhile is either seen or rings this
// hart (design 5.1).
pub fn pick() -> Word {
    due();
    take();
    loop {
        let n = kdata::nrun();
        if n == 0 {
            return 0;
        }
        let head = kdata::run_head();
        let q = Proc::of(load(kdata::run_at() + 3 * head));
        kdata::set_run_head((head + 1) % NPROC);
        kdata::set_nrun(n - 1);
        q.set(PCB_QUEUED, 0);
        give();
        q.lock(); // its state is P[q]'s, taken after SCHED as it comes before it
        // SAFETY: kernel/lock.s's: what this hart waited since its last
        // fold, the wait for q's record with it, is the hart's, not q's,
        // which is not in the kernel (PI_LOCK, kfold).
        unsafe { kfold(0) };
        if q.state() == ST_READY {
            q.enter(ST_RUNNING);
            q.unlock();
            return q.addr();
        }
        q.unlock();
        take();
    }
}

// Wake the sleepers, and sample the load, once their times have come. The
// looks here take no lock: what they find is tested again under SCHED.
fn due() {
    let now = Time::now();
    if kdata::sleepers() != 0 && now >= kdata::next_wake() {
        wake_sleepers();
    }
    if now >= kdata::next_load() {
        sample_load(now);
    }
}

// Put `p`, which is ready, at the back of the run queue, unless it is on it
// still (it stopped or blocked since it joined, and is ready again before
// its turn came).
pub fn enqueue(p: Proc) {
    take();
    if p.get(PCB_QUEUED) == 0 {
        let n = kdata::nrun();
        debug_assert(n < NPROC);
        store(kdata::run_at() + 3 * ((kdata::run_head() + n) % NPROC), p.pid());
        kdata::set_nrun(n + 1);
        p.set(PCB_QUEUED, 1);
    }
    give();
}

// requeue (lib.tst): `p` goes behind those already ready.
pub fn requeue(p: Proc) {
    due(); // a sleeper whose time has come goes before it
    p.lock();
    p.enter(ST_READY);
    enqueue(p);
    p.unlock();
}

// Fold the processes ready or running into the load averages, once for each
// LOAD_PERIOD since the last sample (Unix's calc_load, in LOAD_ONE parts). A
// busy hart picks every quantum, so periods with no pick at all were ones
// every hart idled through, with nothing to run: they count as 0, and only
// the last as what is runnable now.
fn sample_load(now: Time) {
    let mut runnable = 0; // a count: the states are read without their locks
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if q.state() == ST_READY || q.state() == ST_RUNNING {
            runnable += LOAD_ONE;
        }
        q = q.next();
    }
    take(); // next_load read again in the hold: another hart may have sampled
    let mut due = kdata::next_load();
    while due <= now {
        if kdata::load_avg(0) == 0 && kdata::load_avg(1) == 0 && kdata::load_avg(2) == 0 {
            // Averages of 0 stay 0 through a period with no load, and every
            // period before the last has none: pass those by in strides of
            // 3^12, 3^9, 3^6 and 3^3 periods. One at a time they cost some
            // 1,400 steps each, under the kernel lock, and a machine idle
            // for days has hundreds of thousands.
            let mut k = 531441;
            while k > 1 {
                while due.plus(k * LOAD_PERIOD) <= now {
                    due = due.plus(k * LOAD_PERIOD);
                }
                k = k / 27;
            }
        }
        due = due.plus(LOAD_PERIOD);
        let n = if due > now { runnable } else { 0 };
        fold(0, LOAD_EXP1, n);
        fold(1, LOAD_EXP5, n);
        fold(2, LOAD_EXP15, n);
    }
    kdata::set_next_load(due);
    give();
}

// Move load average `k`, which keeps `keep` of itself at each sample, towards
// a load of `n`: floor((old * keep + n * (LOAD_ONE - keep) + up) / LOAD_ONE),
// as calc_load has it, where up, LOAD_ONE - 1 while it climbs, lets it reach a
// steady load rather than stop short of it.
fn fold(k: Word, keep: Word, n: Word) {
    let old = kdata::load_avg(k);
    let d = (n - old) * (LOAD_ONE - keep);
    let step = if d > 0 { (d + LOAD_ONE - 1) / LOAD_ONE } else { -((LOAD_ONE - 1 - d) / LOAD_ONE) };
    kdata::set_load_avg(k, old + step);
}

// Make ready each sleeper whose time has come, and ring each alarm whose
// time has come (its receive gives NOTE_ALARM, or its process gets SIGALRM);
// sleepers becomes whether any still sleep or have an alarm set, and
// next_wake the earliest time one waits for.
//
// Collect, then act (design section 6): under SCHED it finds one whose time
// has come, and acts on it with SCHED given, since readying takes SCHED and,
// once B4 and B6 land, ringing and readying take P[q] and PROC, which come
// before it. Then it looks again from the start, as the list may have
// changed. One at a time needs no room for what it collects; the price is a
// scan more for each due, and most often one is.
fn wake_sleepers() {
    loop {
        take();
        let a = next_due(Time::now());
        give();
        if a == 0 {
            break;
        }
        let q = Proc::at(a);
        let now = Time::now();
        q.lock(); // what it found is tested again under it
        if q.has_alarm() && q.alarm() <= now {
            q.clear_alarm(); // it rings
            if q.get(PCB_SIGALRM) == ALARM_SIGNAL {
                // Posting takes PROC, which comes before q's lock, so q goes
                // first, and between the two its process may end and its slot
                // take a new tenant, which must not get the signal (design 6).
                // claim gives a slot a new epoch under PROC: the same epoch
                // under PROC is the same tenant.
                let s = q.space();
                let epoch = epoch_of(s);
                q.unlock();
                lock::hold_ticks(kdata::alarm_hold()); // the window, in tests
                lock_proc();
                if epoch_of(s) == epoch {
                    signal::post_held(s, SIGALRM);
                } else {
                    lock::count(kdata::stale_alarms()); // for tests
                }
                unlock_proc();
                q.lock();
            } else {
                q.set(PCB_RANG, 1);
                q.rouse();
            }
        }
        if q.state() == ST_SLEEP && q.until() <= now {
            q.ready(); // an idle hart can run it
        }
        q.unlock();
    }
    if kdata::down() != 0 {
        // With the list as it is to be: it may set the next stage's time. A
        // look without PROC, which down::due takes and looks again under.
        let up = kdata::down_end() <= Time::now();
        if up {
            // The window, in tests: only for one that found it up, as one
            // held from before would step it late, alone.
            lock::hold_ticks(kdata::down_hold());
        }
        down::due(up);
    }
}

// The epoch of slot `s` (spawn.tst, claim, under PROC).
fn epoch_of(s: Proc) -> Word {
    load(kdata::epochs_at() + 3 * s.pid())
}

// Under SCHED: the record of one on the sleepers' list whose time has come at
// `now`, or 0. Only the list is walked, not the table: those that no longer
// sleep or wait for an alarm leave it, the last taking their place. Finding
// none, sleepers and next_wake say when the earliest left waits for; finding
// one, they wait for the pass that finds none.
fn next_due(now: Time) -> Word {
    let mut any = false;
    let mut first = now;
    let list = kdata::sleep_at();
    let mut n = kdata::nsleep();
    let mut i = 0;
    while i < n {
        let at = list + 3 * i;
        let q = Proc::of(load(at));
        let alarm = q.has_alarm();
        let sleeps = q.state() == ST_SLEEP;
        if alarm && q.alarm() <= now || sleeps && q.until() <= now {
            kdata::set_nsleep(n);
            return q.addr();
        }
        if alarm {
            first = sooner(first, q.alarm(), any);
            any = true;
        }
        if sleeps {
            first = sooner(first, q.until(), any);
            any = true;
        }
        if alarm || sleeps {
            i += 1;
        } else {
            n -= 1;
            store(at, load(list + 3 * n));
            q.set(PCB_LISTED, 0);
        }
    }
    kdata::set_nsleep(n);
    kdata::set_sleepers(if any { 1 } else { 0 });
    if any {
        kdata::set_next_wake(first);
    }
    0
}

// The earlier of `first`, which counts only if `any`, and `at`.
fn sooner(first: Time, at: Time, any: bool) -> Time {
    if !any || at < first { at } else { first }
}

// Process `p` now sleeps or has an alarm, until `at`: it joins the sleepers'
// list if not on it, and next_wake keeps the earliest time any waits for.
pub fn sleeps_until(p: Proc, at: Time) {
    take();
    if p.get(PCB_LISTED) == 0 {
        let n = kdata::nsleep();
        debug_assert(n < NPROC);
        store(kdata::sleep_at() + 3 * n, p.pid());
        kdata::set_nsleep(n + 1);
        p.set(PCB_LISTED, 1);
    }
    wake_at(at);
    give();
}

// Have the clock call wake_sleepers at `at`, or before. Under SCHED.
fn wake_at(at: Time) {
    kdata::set_next_wake(sooner(kdata::next_wake(), at, kdata::sleepers() != 0));
    kdata::set_sleepers(1);
}

// A stage of the shutdown begins, which has DOWN_WAIT ticks (down.tst).
pub fn down_waits() {
    let end = Time::now().plus(DOWN_WAIT);
    kdata::set_down_end(end);
    wakes_at(end);
}

// Have the clock call wake_sleepers at `at`, or before (down.tst).
pub fn wakes_at(at: Time) {
    take();
    wake_at(at);
    give();
}

// Take record `s` off the run queue and the sleepers' list if it is on them.
pub fn unlist(s: Proc) {
    take();
    let me = s.pid();
    if s.get(PCB_QUEUED) != 0 {
        // Its entry goes, and those behind it close up.
        let ring = kdata::run_at();
        let head = kdata::run_head();
        let n = kdata::nrun();
        let mut k = 0;
        while k < n && load(ring + 3 * ((head + k) % NPROC)) != me {
            k += 1;
        }
        if k < n {
            while k < n - 1 {
                let next = load(ring + 3 * ((head + k + 1) % NPROC));
                store(ring + 3 * ((head + k) % NPROC), next);
                k += 1;
            }
            kdata::set_nrun(n - 1);
        }
        s.set(PCB_QUEUED, 0);
    }
    if s.get(PCB_LISTED) != 0 {
        // The last takes its place.
        let list = kdata::sleep_at();
        let n = kdata::nsleep();
        let mut i = 0;
        while i < n && load(list + 3 * i) != me {
            i += 1;
        }
        if i < n {
            store(list + 3 * i, load(list + 3 * (n - 1)));
            kdata::set_nsleep(n - 1);
        }
        s.set(PCB_LISTED, 0);
    }
    give();
}

// stuck (lib.tst), holding the SCHED pick held on to. It decides only when
// every other hart waits for work (design 5.4): one awake gets here itself
// before it waits, and decides then, so this one waits for work instead. A
// hart is awake from when it joins (harts.tst) until it goes, while not on the
// idle list, both counted under SCHED; a record's state could not say so once a call runs without the
// kernel lock, as a caller asleep in ST_CALL can be on a hart still in the
// kernel. A hart that goes rings one that waits (harts.tst, leaves), so it
// decides again.
pub fn stuck() -> Word {
    debug_assert(lock::held(kdata::sched_lk()));
    if kdata::nup() - kdata::nidle() > 1 {
        return 0; // another hart is awake: it decides
    }
    if kdata::down() != 0 {
        // Shutting down: idle may power off, under PROC, which comes before
        // SCHED (design 5.4), and tests down again under it. Another hart may
        // queue one while SCHED is given, and finding this one not yet on
        // the idle list it rings nobody: so the queue is tested again once
        // SCHED is back, and pick runs what it finds.
        give();
        lock_proc();
        take();
        down::idle(); // it may power off
        unlock_proc();
        if kdata::nrun() != 0 {
            give();
            return -1;
        }
        return 0; // the clock goes on with it
    }
    // A process running on another hart can still send or spawn, and an armed
    // device can still wake its driver: wait for work. A device is worth
    // waiting for only while some process waits on something (a call, a
    // child, a name, a message): servers all asleep in receive have nobody
    // left to serve, so a network server listening for frames does not keep
    // the machine on by itself.
    if kdata::irq_armed() != 0 && any_waits() {
        return 0;
    }
    // sleepers only says one may sleep: one killed asleep, or with an alarm
    // set, leaves it set until next_wake passes, which can be many minutes
    // off (ntpd sleeps 1,024 s). Ask the records, so that a machine whose last
    // sleeper was killed powers off now rather than then.
    if kdata::sleepers() != 0 {
        if any_sleeps() {
            return 0; // the clock will wake a sleeper
        }
        kdata::set_sleepers(0);
    }
    // With every other hart waiting for work, someone still waiting means
    // nobody will wake them; a server asleep in receive is not stuck: it has
    // nobody left to serve.
    let mut stuck = 1;
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        let s = q.state();
        if s == ST_RECV
            || s == ST_CALL
            || s == ST_REPLY
            || s == ST_LOOKUP
            || s == ST_FUTEX
            || s == ST_JOIN
            || s == ST_STOPPED
        {
            stuck = 2;
        }
        q = q.next();
    }
    stuck
}

// Whether a process waits on something other than a caller.
fn any_waits() -> bool {
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        let s = q.state();
        if s < 0 && s != ST_RECEIVE && s != ST_ZOMBIE {
            return true;
        }
        q = q.next();
    }
    false
}

// Whether one on the sleepers' list does sleep, or has an alarm set.
fn any_sleeps() -> bool {
    let list = kdata::sleep_at();
    let n = kdata::nsleep();
    let mut i = 0;
    while i < n {
        let q = Proc::of(load(list + 3 * i));
        if q.state() == ST_SLEEP || q.has_alarm() {
            return true;
        }
        i += 1;
    }
    false
}
