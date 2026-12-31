// Harts: starting the others at boot and as they are plugged in, waking one
// that waits for work, and asking one to go when the platform says.
//
// Hot-plug events reach hart 0, the controller's event hart, which can never
// be removed. An added hart in the middle nine is started. A hart asked to go
// is marked leaving; at its next scheduling point (pick) it puts its process
// back, gives the lock up and stops itself (hart_leave in kernel/harts.s),
// and the platform removes it. Hart h's entry in a per-hart table
// (idle_harts, leaving) is h + HART_MAX.

use console;
use kdata;
use layout::HART_MAX;
use layout::HC_CONTROL;
use layout::HC_EVENT;
use layout::HC_SEND;
use layout::HC_START_ARG;
use layout::HC_START_PC;
use layout::HC_STATE;
use layout::NHART;
use layout::V_HART;
use layout::V_HARTS;
use lock;
use sched;
use word::Time;
use word::load;
use word::store;

// Hart `h`'s slot at the hart controller.
fn slot(h: Word) -> Word {
    V_HARTS + 27 * h
}

// Whether hart `h` is one of the middle nine, which the kernel runs on.
fn in_middle(h: Word) -> bool {
    h >= -HART_MAX && h <= HART_MAX
}

// Whether hart `h` is one of the middle nine and present.
pub fn present(h: Word) -> bool {
    in_middle(h) && load(slot(h) + HC_STATE) >= 0
}

// How many of the middle nine harts are present.
pub fn harts_present() -> Word {
    let mut n = 0;
    for h in -HART_MAX..HART_MAX + 1 {
        if present(h) {
            n += 1;
        }
    }
    n
}

// Start hart `h` if it is in the middle nine, present and stopped. It enters
// the firmware like hart 0, with a0 = ksecondary, and waits for the kernel
// lock there. Whether it was started.
fn start(h: Word) -> bool {
    if !in_middle(h) || load(slot(h) + HC_STATE) != 0 {
        return false; // not the kernel's, absent, or running already
    }
    store(slot(h) + HC_START_PC, kdata::boot());
    store(slot(h) + HC_START_ARG, kdata::ksecondary());
    // A fresh start: not leaving, whatever an earlier life of the hart was
    // asked, and its use of time counts from now (hartinfo).
    sched::take();
    kdata::set_leaving(h + HART_MAX, 0);
    sched::give();
    lock::open(h + HART_MAX); // its window: it is stopped, so ours alone
    kdata::start_times(h + HART_MAX, Time::now());
    lock::close(h + HART_MAX);
    store(slot(h) + HC_CONTROL, 1);
    true
}

// Start every other hart of the middle nine that is present (boot).
pub fn start_all() {
    for h in -HART_MAX..HART_MAX + 1 {
        start(h); // hart 0 is running: left alone
    }
}

// Take every queued hot-plug event and act on it. Only hart 0 receives them.
// An event is 3 x the hart + its kind in the lowest trit: -1 removed, else
// added.
pub fn events() {
    loop {
        let event = load(V_HART + HC_EVENT);
        if event == 0 {
            return;
        }
        let kind = builtin::tex(event, 0, 1);
        let h = (event - kind) / 3;
        if kind < 0 {
            ask_to_leave(h);
        } else if start(h) {
            // Outside the middle nine, or started already, it says nothing.
            console::puts("trylobite: hart ");
            console::putn(h);
            console::puts(" joined\n");
        }
    }
}

// Mark hart `h` leaving, and wake it if it waits for work, so it gets to pick
// and stops. A hart outside the middle nine was never started, and the
// platform removes a stopped hart by itself.
fn ask_to_leave(h: Word) {
    if !in_middle(h) {
        return;
    }
    sched::take();
    kdata::set_leaving(h + HART_MAX, 1);
    if kdata::idle_harts(h + HART_MAX) != 0 {
        ring(h + HART_MAX);
    }
    sched::give();
}

// This hart now serves the kernel (kernel/entry.s, ksecondary, holding K):
// awake from here, for stuck (design 5.4). It counts itself, once it runs,
// rather than start counting it: the platform removes a stopped hart at once
// when asked, so one asked to go between start's look and its start never
// runs, and never leaves to count itself off again.
pub fn joins() {
    sched::take();
    kdata::set_nup(kdata::nup() + 1);
    sched::give();
}

// The hart of entry `k` goes (kernel/harts.s, hart_leave): it is no longer
// awake, and one hart that waits for work is rung whatever the queue holds.
// That hart may have found this one awake in stuck and waited for it
// (design 5.4): rung, it decides again, and a machine that should power off
// does. It also runs what this one put back, as wake_one would.
pub fn leaves(k: Word) {
    sched::take();
    kdata::set_leaving(k, 0);
    kdata::set_nup(kdata::nup() - 1);
    let mut i = 0;
    while i < NHART && kdata::idle_harts(i) == 0 {
        i += 1;
    }
    if i < NHART {
        ring(i);
    }
    sched::give();
}

// As this hart returns to a process (resume): if a process is still
// queued, nobody here runs it, so ring one hart that waits for work, if any
// (an entry pick will pass over, its process stopped since, rings one in
// vain: that hart finds the queue empty and waits again).
// Ringing when a process became ready would wake a hart that most often
// finds nothing, since the hart that made it ready runs it next, and would
// make it wait for the lock that hart holds (#234). The one rung does the
// same as it resumes, so a queue of several wakes one hart after another.
//
// The first look takes no lock, so most resumes take none. It sees what it
// must (REASONED, design 5.1): what this hart queued it queued under SCHED,
// and a hart that went idle before that did so in a hold of its own, with
// the empty test, so it is on the list by then; one that went idle after
// found the queue full.
pub fn wake_one() {
    if kdata::nidle() == 0 || kdata::nrun() == 0 {
        return; // most often: every hart is busy, or nothing waits
    }
    sched::take();
    let mut k = 0;
    while k < NHART && kdata::idle_harts(k) == 0 {
        k += 1;
    }
    if k < NHART && kdata::nrun() != 0 {
        ring(k);
    }
    sched::give();
}

// Ring the doorbell of the hart of entry `k`, which waits for work, and take
// it off the waiting list so the next wake-up goes to another. Under SCHED.
fn ring(k: Word) {
    kdata::set_idle_harts(k, 0);
    kdata::set_nidle(kdata::nidle() - 1);
    store(slot(k - HART_MAX) + HC_SEND, 1);
}
