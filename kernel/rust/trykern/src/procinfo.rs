//! Processes as system tools see them: what each is (proc, name), and
//! waiting for the clock (sleep, alarm). The kernel keeps a name and a
//! count of user-mode ticks in each record for this; the tools format.

use crate::layout::*;
use crate::mem::uva;
use crate::proc::Proc;
use crate::trytes;
use crate::word::{Time, Word, store_at};

/// proc(pid, buffer): the PI_ words of process or thread pid at buffer.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_proc(p: *mut u8) {
    let p = Proc(p);
    let r = proc_info(p);
    p.set(PCB_A0, r);
}

fn proc_info(p: Proc) -> Word {
    let pid = p.get(PCB_A1);
    if !(0..NPROC).contains(&pid) || Proc::of(pid).is(ST_EXITED) {
        return E_NOPROC; // out of range, or a free slot
    }
    let q = Proc::of(pid);
    let at = p.get(PCB_A2);
    if at % 3 != 0 {
        return E_FAULT; // words must be aligned
    }
    let Some((first, left)) = uva(p, at + PI_STATE - 1) else {
        return E_FAULT;
    };
    if left < PROCINFO {
        return E_FAULT; // not all in one page
    }
    // The buffer, as its words see it.
    let b = first.wrapping_offset((1 - PI_STATE) as isize);
    let mut state = q.get(PCB_STATE);
    let ended = [ST_ZOMBIE, ST_DYING].contains(&state);
    if !ended && crate::signal::halted(q.space()) {
        state = ST_STOPPED; // whatever its threads are doing, it is stopped
    }
    store_at(b, PI_STATE, state);
    store_at(b, PI_PARENT, q.get(PCB_PARENT));
    let pages = if state == ST_ZOMBIE {
        0 // none once it has ended
    } else {
        // Its tables, and every page of its own they map: its image's,
        // its stack's, its windows' and its heap's (a thread's record
        // has none).
        PAGES_PER_PROCESS - 1 + q.get(PCB_MAPPED).max(1)
    };
    store_at(b, PI_PAGES, pages);
    store_at(b, PI_CPU, q.get(PCB_CPU));
    trytes::copy(
        q.at(PCB_NAME),
        b.wrapping_offset(PI_NAME as isize),
        PROC_NAME as usize,
    );
    // Signals: the slot's own mask, as a thread's is its own, and its
    // process's actions (consd's SIGTTIN decides by them).
    store_at(b, PI_SIGMASK, q.get(PCB_SIGMASK));
    store_at(b, PI_SIGIGN, q.space().get(PCB_SIGIGN));
    store_at(b, PI_SIGCATCH, q.space().get(PCB_SIGCATCH));
    0
}

/// name(string): name the caller after the string at a1.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_name(p: *mut u8) {
    let p = Proc(p);
    let r = match uva(p, p.get(PCB_A1)) {
        Some((at, left)) => {
            name(p, at, left);
            0
        }
        None => E_FAULT,
    };
    p.set(PCB_A0, r);
}

/// The string's part after its last /, PROC_NAME_MAX code points of it
/// at most, 0-padded.
pub fn name(p: Proc, at: *mut u8, left: Word) {
    let mut start = 0; // where the name starts so far
    let mut end = 0;
    while end < left {
        let t = trytes::get(at.wrapping_offset(end as isize));
        if t == 0 {
            break;
        }
        end += 1;
        if t == b'/' {
            start = end; // it starts after the /
        }
    }
    let n = (end - start).min(PROC_NAME_MAX);
    let to = p.at(PCB_NAME);
    for k in 0..PROC_NAME {
        let t = if k < n {
            trytes::get(at.wrapping_offset((start + k) as isize))
        } else {
            0
        };
        trytes::put(to.wrapping_offset(k as isize), t);
    }
}

/// sleep(low, high): wait until the clock reaches the time in a1 and a2,
/// its low and high words (word.rs, Time). wake_sleepers
/// (sched.rs), which pick runs while anyone sleeps, makes it ready
/// again; a hart with nothing to run sets its timer for the earliest
/// (idle, kernel/sched.s). 1: it sleeps, and the stub schedules.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_sleep(p: *mut u8) -> i32 {
    let p = Proc(p);
    p.set(PCB_A0, 0); // what it returns, now or once woken
    let until = p.time(PCB_A1, PCB_A2);
    if Time::now() >= until {
        return 0; // that time has come
    }
    p.set(PCB_STATE, ST_SLEEP); // its saved a1 and a2 keep the time
    crate::sched::sleeps_until(p, until);
    1
}

/// alarm(low, high, how): set the caller's alarm for the time in a1 and
/// a2, as sleep's, or cancel it with a time below 0 (NO_ALARM); it gives
/// a notice, or with ALARM_SIGNAL sends its process SIGALRM. It waits
/// with the sleepers: wake_sleepers rings it.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_alarm(p: *mut u8) {
    let p = Proc(p);
    let how = p.get(PCB_A3);
    if how != ALARM_NOTICE && how != ALARM_SIGNAL {
        p.set(PCB_A0, E_INVAL);
        return;
    }
    p.set(PCB_SIGALRM, how);
    let until = p.time(PCB_A1, PCB_A2);
    p.set_alarm((until >= Time { high: 0, low: 0 }).then_some(until));
    if let Some(at) = p.alarm() {
        crate::sched::sleeps_until(p, at);
    }
    p.set(PCB_A0, 0);
}
