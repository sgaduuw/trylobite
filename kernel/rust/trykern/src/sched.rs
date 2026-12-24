//! Round-robin scheduling, under the kernel lock: which process a hart
//! runs next, the sleepers and alarms the clock wakes, and what to do
//! when nobody is ready. kernel/sched.s keeps what touches the hart
//! itself: leaving, idling with wfi and the lock, and halting.

use crate::kdata::{self, read, write};
use crate::layout::*;
use crate::proc::Proc;
use crate::word::{Time, Word, load, store};

/// pick: the next ready process after `cur`, any record: `cur`'s turn
/// last, made ST_RUNNING; or null when none is ready (rk_stuck says
/// what then).
#[unsafe(no_mangle)]
pub extern "C" fn rk_pick(cur: *mut u8) -> *mut u8 {
    due();
    let _ = cur; // its turn is last: rk_requeue put it at the back
    // The oldest on the run queue that is still ready: one that stopped
    // or ended since it joined is passed over (it joins again when ready).
    let ring = kdata::run_base();
    loop {
        let n = read::nrun() as i32;
        if n == 0 {
            write::nready(0);
            return core::ptr::null_mut();
        }
        let head = read::run_head() as i32;
        let q = Proc::of(load(words(ring, head)));
        write::run_head(((head + 1) % NPROC as i32) as Word);
        write::nrun((n - 1) as Word);
        q.set(PCB_QUEUED, 0);
        if q.is(ST_READY) {
            write::nready((read::nready() - 1).max(0));
            q.set(PCB_STATE, ST_RUNNING);
            return q.0;
        }
    }
}

/// Wake the sleepers, and sample the load, once their times have come.
#[inline(always)]
fn due() {
    let now = Time::now();
    if read::sleepers() != 0 && now >= next_wake() {
        wake_sleepers();
    }
    if now >= next_load() {
        sample_load(now);
    }
}

/// The earliest time a sleeper or an alarm waits for, while sleepers
/// says one may.
#[inline(always)]
fn next_wake() -> Time {
    Time { high: read::next_wakeh(), low: read::next_wake() }
}

/// When the next sample of the load is due.
#[inline(always)]
fn next_load() -> Time {
    Time { high: read::next_loadh(), low: read::next_load() }
}

/// Process `p` is ready: put it at the back of the run queue, unless it
/// is on it still (it stopped or blocked since it joined, and is ready
/// again before its turn came).
pub fn enqueue(p: Proc) {
    if p.get(PCB_QUEUED) != 0 {
        return;
    }
    let n = read::nrun() as i32;
    let at = (read::run_head() as i32 + n) % NPROC as i32;
    store(words(kdata::run_base(), at), p.pid());
    write::nrun((n + 1) as Word);
    p.set(PCB_QUEUED, 1);
}

/// requeue: process `p`, which ran until preempted or yielded, is ready
/// again, behind those already ready (schedule, kernel/sched.s).
#[unsafe(no_mangle)]
pub extern "C" fn rk_requeue(p: *mut u8) {
    due(); // a sleeper whose time has come goes before it
    let p = Proc(p);
    p.set(PCB_STATE, ST_READY);
    write::nready(read::nready() + 1);
    enqueue(p);
}

/// Fold the processes ready or running into the load averages, once
/// for each LOAD_PERIOD since the last sample (Unix's calc_load, in
/// LOAD_ONE parts). A busy hart picks every quantum, so periods with no
/// pick at all were ones every hart idled through, with nothing to run:
/// they count as 0, and only the last as what is runnable now. Rounding
/// up while an average climbs lets it reach a steady load rather than
/// stop short of it. The new average is the old moved (n - old) *
/// (LOAD_ONE - e) / LOAD_ONE, which fits an i32 (at most NPROC loads
/// times 1,574): a 64-bit division is a helper of thousands of steps,
/// taken with the kernel lock held.
#[cold]
fn sample_load(now: Time) {
    let one = LOAD_ONE as i32;
    let runnable = Proc::table()
        .filter(|q| q.is(ST_READY) || q.is(ST_RUNNING))
        .count() as i32
        * one;
    let mut due = next_load();
    let loads = kdata::load_avg_base();
    while due <= now {
        if (0..3).all(|k| load(loads.wrapping_offset(3 * k)) == 0) {
            // Averages of 0 stay 0 through a period with no load, and
            // every period before the last has none: pass those by in
            // strides of 3^12, 3^9, 3^6 and 3^3 periods. One at a time
            // they cost some 1,400 steps each, under the kernel lock,
            // and a machine idle for days has hundreds of thousands.
            for k in [531_441, 19_683, 729, 27] {
                while due.plus(k * LOAD_PERIOD) <= now {
                    due = due.plus(k * LOAD_PERIOD);
                }
            }
        }
        due = due.plus(LOAD_PERIOD);
        let n = if due > now { runnable } else { 0 };
        for (k, e) in [LOAD_EXP1, LOAD_EXP5, LOAD_EXP15].into_iter().enumerate() {
            let at = loads.wrapping_offset(3 * k as isize);
            let old = load(at) as i32;
            let d = (n - old) * (one - e as i32);
            // Up for a climb, down for a fall: floor((old * e + n * (one
            // - e) + up) / one), as calc_load has it.
            let step = if d > 0 { (d + one - 1) / one } else { -((one - 1 - d) / one) };
            store(at, (old + step) as Word);
        }
    }
    write::next_loadh(due.high);
    write::next_load(due.low);
}

/// Make ready each sleeper whose time has come, and ring each alarm
/// whose time has come (its receive gives NOTE_ALARM); sleepers becomes
/// whether any still sleep or have an alarm set, and next_wake the
/// earliest time one waits for.
///
/// Only the sleepers' list is walked, not the table: those that no
/// longer sleep or wait for an alarm leave it.
fn wake_sleepers() {
    let mut now = Time::now();
    let mut any = false;
    let list = kdata::sleep_base();
    let mut n = read::nsleep() as i32;
    let mut i = 0;
    while i < n {
        let at = words(list, i);
        let q = Proc::of(load(at));
        if let Some(alarm) = q.alarm() {
            if alarm <= now {
                q.set_alarm(None); // it rings
                if q.get(PCB_SIGALRM) == ALARM_SIGNAL {
                    crate::signal::post(q.space(), SIGALRM);
                } else {
                    q.set(PCB_RANG, 1);
                    q.rouse();
                }
                now = Time::now();
            } else {
                later(alarm, &mut any);
            }
        }
        if q.is(ST_SLEEP) {
            let until = q.time(PCB_A1, PCB_A2);
            if until <= now {
                q.ready(); // an idle hart can run it
            } else {
                later(until, &mut any);
            }
        }
        if q.is(ST_SLEEP) || q.alarm().is_some() {
            i += 1;
        } else {
            n -= 1; // it leaves: the last takes its place
            store(at, load(words(list, n)));
            q.set(PCB_LISTED, 0);
        }
    }
    write::nsleep(n as Word);
    write::sleepers(any as Word);
    crate::down::tick(now);
}

/// Word `k` of the words from `at`.
#[inline(always)]
fn words(at: *mut u8, k: i32) -> *mut u8 {
    at.wrapping_offset(3 * k as isize)
}

/// Process `p` now sleeps or has an alarm, until `at`: it joins the
/// sleepers' list if not on it, sleepers says one may wait, and
/// next_wake keeps the earliest time any waits for.
pub fn sleeps_until(p: Proc, at: Time) {
    if p.get(PCB_LISTED) == 0 {
        let n = read::nsleep();
        store(words(kdata::sleep_base(), n as i32), p.pid());
        write::nsleep(n + 1);
        p.set(PCB_LISTED, 1);
    }
    wake_at(at);
}

/// Have the clock call wake_sleepers at `at`, or before.
pub fn wake_at(at: Time) {
    let mut any = read::sleepers() != 0;
    later(at, &mut any);
    write::sleepers(1);
}

/// Take record `s` off the sleepers' list and the run queue if it is
/// on them: its slot is about to have a new tenant (mm::claim).
pub fn unlist(s: Proc) {
    if s.get(PCB_QUEUED) != 0 {
        // Its entry goes, and those behind it close up.
        let ring = kdata::run_base();
        let (head, n) = (read::run_head() as i32, read::nrun() as i32);
        let me = s.pid();
        let at = |k: i32| words(ring, (head + k) % NPROC as i32);
        if let Some(k) = (0..n).find(|&k| load(at(k)) == me) {
            for j in k..n - 1 {
                store(at(j), load(at(j + 1)));
            }
            write::nrun((n - 1) as Word);
        }
        s.set(PCB_QUEUED, 0);
    }
    if s.get(PCB_LISTED) == 0 {
        return;
    }
    let list = kdata::sleep_base();
    let n = read::nsleep() as i32;
    let me = s.pid();
    if let Some(i) = (0..n).find(|&i| load(words(list, i)) == me) {
        store(words(list, i), load(words(list, n - 1)));
        write::nsleep((n - 1) as Word);
    }
    s.set(PCB_LISTED, 0);
}

/// One still waits, until `at`: keep the earliest in next_wake.
fn later(at: Time, any: &mut bool) {
    if !*any || at < next_wake() {
        write::next_wakeh(at.high);
        write::next_wake(at.low);
    }
    *any = true;
}

/// Nobody is ready: 0 to wait for work (idle), 1 when every process has
/// ended, 2 when some wait and nothing can wake them (a deadlock).
#[unsafe(no_mangle)]
pub extern "C" fn rk_stuck() -> i32 {
    if crate::down::going() {
        crate::down::idle();
        return 0; // the clock goes on with it
    }
    // A process running on another hart can still send or spawn, and an
    // armed device can still wake its driver: wait for work. A device is
    // worth waiting for only while some process waits on something (a
    // call, a child, a name, a message): servers all asleep in receive
    // have nobody left to serve, so a network server listening for frames
    // does not keep the machine on by itself.
    if read::irq_armed() != 0 {
        let waits = Proc::table().any(|q| {
            let s = q.state();
            s < 0 && s != ST_RECEIVE as i32 && s != ST_ZOMBIE as i32
        });
        if waits {
            return 0;
        }
    }
    // sleepers only says one may sleep: one killed asleep, or with an
    // alarm set, leaves it set until next_wake passes, which can be many
    // minutes off (ntpd sleeps 1,024 s). Ask the table, so that a machine
    // whose last sleeper was killed powers off now rather than then.
    if read::sleepers() != 0 {
        let list = kdata::sleep_base();
        let n = read::nsleep() as i32;
        if (0..n).any(|i| {
            let q = Proc::of(load(words(list, i)));
            q.is(ST_SLEEP) || q.alarm().is_some()
        }) {
            return 0; // the clock will wake a sleeper
        }
        write::sleepers(0);
    }
    if Proc::table().any(|q| q.is(ST_RUNNING)) {
        return 0;
    }
    // Nothing runs anywhere. Someone still waiting means nobody will wake
    // them; a server asleep in receive is not stuck: it has nobody left
    // to serve.
    let stuck = Proc::table().any(|q| {
        let s = q.state();
        [ST_RECV, ST_CALL, ST_REPLY, ST_LOOKUP, ST_FUTEX, ST_JOIN, ST_STOPPED]
            .iter()
            .any(|&t| s == t as i32)
    });
    if stuck { 2 } else { 1 }
}
