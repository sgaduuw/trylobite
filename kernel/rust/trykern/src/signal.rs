//! Signals (docs/kernel.md, Signals): POSIX's, kept small. The kernel
//! keeps, for each process, the signals sent and not yet taken
//! (PCB_SIGPEND), which it catches and which it ignores, and one entry
//! point for every caught signal (PCB_SIGENTRY); which handler runs for
//! which signal is the program's business (trystd's signal table). Each
//! thread has its own mask of blocked signals (PCB_SIGMASK).
//!
//! Sending (`post`) marks the signal pending and sets PCB_SIGNOTE in
//! every thread that does not block it; resume looks at that one word on
//! its way back to user mode, and calls `rk_signal`, which takes one
//! signal and acts on it: ends the process, or pushes a frame of the
//! thread's registers onto its stack and runs the entry, which returns
//! through sigreturn. A signal whose action is to end the process ends
//! it at once if any thread lets it in, as kill always has.
//!
//! Stop signals (SIGSTOP, and by default SIGTSTP, SIGTTIN and SIGTTOU)
//! stop the process rather than end it (docs/kernel.md, Job control):
//! PCB_STOP says so, its parent hears (waitpid with WAIT_UNTRACED, and
//! SIGCHLD), and each of its threads parks as ST_STOPPED the next time
//! it would go back to user mode, which rk_signal sees to, as the note
//! is set for each. A thread blocked in a call stays blocked, and parks
//! when the call ends; for a call a server holds, the server is told
//! (`mark_held`), as for a caught signal, and ends it as it stands, and a
//! call still queued is not taken while the process is stopped or held
//! (`halted`, ipc.tst first_caller), so a stopped process keeps no call
//! that takes what comes for whoever runs next. SIGCONT, whatever its
//! action, sets the process going again: its parked threads are ready
//! once more, and the server of a call it queued is woken (`unpark`).
//!
//! A thread blocked in a system call when a caught signal comes is woken
//! with E_INTR, so its handler runs now rather than whenever the call
//! would have ended: any blocking state but ST_REPLY, where a server
//! holds its call and the reply is still to come. Such a call had not
//! happened yet, so calling again is always right, and trystd does.
//!
//! A held call is the server's to end, as part of it may have happened:
//! when no thread can take a caught signal now, the server holding the
//! call of each held thread that lets it in is told (`tell_server`), and
//! its receive gives NOTE_INTR naming that thread if the call is still
//! held and the signal still waits then (ipc.tst, take_notice). The
//! server answers E_INTR, or what the call has done, or goes on holding
//! it. A stop tells the server too (`stop`, `mark_held`); the console
//! server ends its foreground's reads only on these notices.
//!
//! A thread running or ready when the signal came takes it on its way
//! back to user mode, so post wakes and tells nobody for it; if that
//! thread blocks the signal or ends first, the others are woken or told
//! then (`given_up`), once, as post would have.
//!
//! One fault is a signal: a division by zero is SIGFPE, taken at once by
//! the thread that divided if its process catches it and the thread lets
//! it in (`fault`), and otherwise the fault it always was.

use crate::layout::*;
use crate::mem::user_at;
use crate::proc::Proc;
use crate::syscall::{RESUME, SCHEDULE};
use crate::{thread, tryst};
use crate::word::{Word, load, load_small_at, store};

/// The bit for signal `sig` in a set.
fn bit(sig: Word) -> i32 {
    1 << sig as i32
}

/// Every signal there is, SIGKILL and SIGSTOP excepted: what a mask
/// may hold.
const MASKABLE: i32 =
    ((1i64 << NSIG) - 2) as i32 & !(1 << SIGKILL as i32) & !(1 << SIGSTOP as i32);

/// The signals that stop a process by default.
const STOPS: i32 = (1 << SIGSTOP as i32)
    | (1 << SIGTSTP as i32)
    | (1 << SIGTTIN as i32)
    | (1 << SIGTTOU as i32);

/// Whether nothing can change what signal `sig` does: SIGKILL and SIGSTOP.
fn fixed(sig: Word) -> bool {
    sig == SIGKILL || sig == SIGSTOP
}

/// What a signal does to a process.
#[derive(PartialEq, Eq, Clone, Copy)]
enum Action {
    End,
    Ignore,
    Catch,
    Stop,
}

/// What signal `sig` does to process `sp` now.
fn action(sp: Proc, sig: Word) -> Action {
    let b = bit(sig);
    if sig == SIGKILL {
        Action::End
    } else if sig == SIGSTOP {
        Action::Stop
    } else if load_small_at(sp.0, PCB_SIGCATCH) & b != 0 {
        Action::Catch
    } else if load_small_at(sp.0, PCB_SIGIGN) & b != 0 || sig == SIGCHLD || sig == SIGCONT {
        Action::Ignore
    } else if STOPS & b != 0 {
        Action::Stop
    } else {
        Action::End
    }
}

fn set_of(p: Proc, field: Word) -> i32 {
    load_small_at(p.0, field)
}

/// Each thread of process `sp`, the process first; most have none, and
/// then there is no walk.
fn each_thread(sp: Proc, mut f: impl FnMut(Proc)) {
    f(sp);
    if sp.get(PCB_THREADS) == 0 {
        return;
    }
    let me = sp.pid();
    for q in Proc::table() {
        if q != sp && !q.is(ST_EXITED) && !q.is(ST_ZOMBIE) && q.get(PCB_SPACE) == me {
            f(q);
        }
    }
}

/// Send signal `sig` (1 to NSIG - 1) to process `sp`: 0 if it ends,
/// KILL_STOPPED if it stops, KILL_CAUGHT if it goes on (caught,
/// ignored, or blocked by every thread for now).
pub fn post(sp: Proc, sig: Word) -> Word {
    if sp.get(PCB_ENDING) != 0 {
        return 0; // ending already
    }
    let b = bit(sig);
    // A stop and a continue each undo the other, waiting or done.
    if sig == SIGCONT {
        sp.set(PCB_SIGPEND, (set_of(sp, PCB_SIGPEND) & !STOPS) as Word);
        cont(sp);
    } else if STOPS & b != 0 {
        sp.set(PCB_SIGPEND, (set_of(sp, PCB_SIGPEND) & !bit(SIGCONT)) as Word);
    }
    act_on(sp, sig)
}

/// post for the Tryst part (signal.tst): 0, KILL_CAUGHT or KILL_STOPPED.
#[unsafe(no_mangle)]
pub extern "C" fn rk_post(p: *mut u8, sig: i32) -> i32 {
    post(Proc(p), sig as Word) as i32
}

/// post's work once a stop and a continue have undone each other: end or
/// stop process `sp` if a thread lets signal `sig` in and that is what it
/// does, else leave it waiting, and see that a thread that lets it in
/// takes it soon. post's result.
fn act_on(sp: Proc, sig: Word) -> Word {
    let b = bit(sig);
    let act = action(sp, sig);
    if act == Action::Ignore {
        return KILL_CAUGHT;
    }
    let mut open = false; // whether any thread lets it in
    each_thread(sp, |t| open |= fixed(sig) || set_of(t, PCB_SIGMASK) & b == 0);
    if act == Action::End && open {
        thread::end(sp, WAIT_KILLED, sig);
        return 0;
    }
    if act == Action::Stop && open {
        stop(sp, sig);
        return KILL_STOPPED;
    }
    sp.set(PCB_SIGPEND, (set_of(sp, PCB_SIGPEND) | b) as Word);
    if !open {
        return KILL_CAUGHT; // it waits for a thread to unblock it
    }
    // Every thread that lets it in looks at resume; if none of them is
    // running or ready, wake one that waits.
    let mut busy = false;
    each_thread(sp, |t| {
        if set_of(t, PCB_SIGMASK) & b == 0 {
            t.set(PCB_SIGNOTE, 1);
            busy |= t.is(ST_READY) || t.is(ST_RUNNING);
        }
    });
    if !busy {
        let mut woken = false;
        each_thread(sp, |t| {
            if !woken && set_of(t, PCB_SIGMASK) & b == 0 && interruptible(t) {
                t.set(PCB_A0, E_INTR);
                t.set(PCB_RETRY, 0);
                t.ready();
                woken = true;
            }
        });
        if !woken && act == Action::Catch {
            tell_server(sp, b);
        }
    }
    KILL_CAUGHT
}

/// Thread `t` has given up the signals in `gone`: it blocks them now
/// (sigmask, sigreturn), or it is ending alone (thread_exit). One of them
/// still waiting was sent while `t` ran in user mode, since `t` takes
/// every signal it lets in each time it goes back there; so post found
/// `t` busy, and woke no sleeper and told no server for it. Each is acted
/// on again (`act_on`), now that `t` does not let it in: a sleeper is
/// woken, or each held thread's server told, once, as post would have.
/// Without this, a sibling held in a server keeps its call and its
/// handler waits for that call to end by itself, which for a read of the
/// console or an empty pipe may be never.
fn given_up(t: Proc, gone: i32) {
    let sp = t.space();
    let mut left = set_of(sp, PCB_SIGPEND) & gone;
    let mut sig = 1;
    while left != 0 && sp.get(PCB_ENDING) == 0 {
        if left & bit(sig) != 0 {
            left &= !bit(sig);
            act_on(sp, sig); // it waits still, or ends or stops the process
        }
        sig += 1;
    }
}

/// Thread `t` ends alone (thread_exit): it takes no signal from now on,
/// so those it let in are given up (`given_up`).
pub fn thread_ends(t: Proc) {
    let gone = !set_of(t, PCB_SIGMASK) & MASKABLE;
    t.set(PCB_SIGMASK, MASKABLE as Word);
    given_up(t, gone);
}

/// No thread of process `sp` can take caught signal bit `b` now: tell
/// the server holding the call of each thread that lets it in and waits
/// for a reply (ST_REPLY). Each such thread is marked (PCB_INTR) and its
/// server roused (PCB_INTRS), and that server's receive gives NOTE_INTR
/// naming the thread if the call is still held and the signal still
/// waits then (ipc.tst, take_notice). Every one is told, not the first
/// alone, since a server that ignores the notice would otherwise keep
/// the handler waiting behind a call another server would have answered;
/// once one thread takes the signal, the other notices name nobody. Two
/// servers that answer before the handler runs may both answer E_INTR,
/// which is true of each call: nothing of it happened. The server decides
/// what the call did; the kernel never cuts it short, since part of it
/// may have happened.
fn tell_server(sp: Proc, b: i32) {
    each_thread(sp, |t| {
        if set_of(t, PCB_SIGMASK) & b == 0 {
            mark_held(t);
        }
    });
}

/// If thread `t` waits for a server's reply (ST_REPLY), mark it
/// (PCB_INTR) and its server (PCB_INTRS), and rouse the server, whose
/// receive then names it in a NOTE_INTR if it should still be answered
/// (`should_answer`). Each mark names the call at most once.
fn mark_held(t: Proc) {
    if t.is(ST_REPLY) {
        t.set(PCB_INTR, 1);
        let s = Proc::of(t.get(PCB_PEER));
        s.set(PCB_INTRS, 1);
        s.rouse();
    }
}

/// Whether held thread `t`'s server should answer its call now
/// (ipc.tst, take_notice): a signal it lets in waits, which its handler
/// is to take, or its process is stopped, and a stopped process must not
/// keep a call that takes what comes for whoever runs next. A SIGCONT
/// before the server looks makes a stop's mark name nobody.
pub fn should_answer(t: Proc) -> bool {
    waits_for(t) || t.space().get(PCB_STOP) != 0
}

/// ... for the Tryst (signal.tst): 1 or 0.
#[unsafe(no_mangle)]
pub extern "C" fn rk_should_answer(t: *mut u8) -> i32 {
    if should_answer(Proc(t)) { 1 } else { 0 }
}

/// Whether thread `t` waits in a system call a signal may cut short:
/// any but a call a server holds (ST_REPLY), and not an ending, nor a
/// stopped thread, which takes its signals once it goes on, nor a
/// process whose image is still coming (ST_LOADING), which takes them
/// once it starts.
fn interruptible(t: Proc) -> bool {
    let s = t.state();
    s < 0 && ![ST_REPLY, ST_ZOMBIE, ST_DYING, ST_STOPPED, ST_LOADING].iter().any(|&x| t.is(x))
}

/// Stop process `sp` by signal `sig`: each thread parks on its way to
/// user mode (rk_signal), and its parent hears of it. The server holding
/// each held thread's call is told (`mark_held`), as for a caught signal.
fn stop(sp: Proc, sig: Word) {
    if sp.get(PCB_STOP) != 0 {
        return; // stopped already
    }
    sp.set(PCB_STOP, sig);
    sp.set(PCB_STOPWAIT, 1);
    each_thread(sp, |t| {
        t.set(PCB_SIGNOTE, 1);
        mark_held(t); // its server ends the call; it parks as it leaves
    });
    tryst::stopped(sp);
}

/// Whether process `sp` may not run now: stopped (PCB_STOP) or held
/// (PCB_HELD, started stopped). Its threads park on their way to user
/// mode (rk_signal), and receive takes no call they have queued
/// (ipc.tst, first_caller) until it goes on (unpark).
#[inline(always)]
pub fn halted(sp: Proc) -> bool {
    // Small words both (a signal, or 0 or 1), read as such: receive asks
    // this of each caller it finds.
    load_small_at(sp.0, PCB_STOP) != 0 || load_small_at(sp.0, PCB_HELD) != 0
}

/// Set stopped process `sp` going again: each thread parked is ready,
/// and each takes the signals waiting for it as it goes.
fn cont(sp: Proc) {
    if !halted(sp) {
        return;
    }
    sp.set(PCB_STOP, 0);
    sp.set(PCB_HELD, 0);
    sp.set(PCB_STOPWAIT, 0); // a stop gone before anyone heard of it
    rk_unpark(sp.0);
}

/// Process `sp` may go on (no longer stopped or held): each thread
/// parked is ready, and each takes the signals waiting for it as it
/// goes. One still stopped stays parked. A thread with a call queued
/// wakes its server, which receive passed over while the process was
/// halted and may be asleep with nothing else to take.
#[unsafe(no_mangle)]
pub extern "C" fn rk_unpark(sp: *mut u8) {
    let sp = Proc(sp);
    if halted(sp) {
        return;
    }
    each_thread(sp, |t| {
        if t.is(ST_STOPPED) {
            t.ready();
        } else if t.is(ST_CALL) {
            Proc::of(t.get(PCB_PEER)).retry_if(ST_RECEIVE);
        }
        renote(t);
    });
}

/// Thread `t` has just gone to sleep in a system call with PCB_SIGNOTE
/// set (rk_syscall): if a signal it lets in waits, and the sleep is one
/// a signal may cut short, wake it with E_INTR, so it takes the signal
/// rather than sleeping on with it. What its call does next: SCHEDULE
/// still, as it is no longer running either way.
pub fn interrupt_sleeper(t: Proc) -> i32 {
    if waits_for(t) && interruptible(t) {
        t.set(PCB_A0, E_INTR);
        t.set(PCB_RETRY, 0);
        t.ready();
    }
    SCHEDULE
}

/// ... for the Tryst (signal.tst), of a thread whose call is passed on.
#[unsafe(no_mangle)]
pub extern "C" fn rk_interrupt_sleeper(t: *mut u8) {
    interrupt_sleeper(Proc(t));
}

/// Whether a signal thread `t` lets in is pending for its process.
pub fn waits_for(t: Proc) -> bool {
    (set_of(t.space(), PCB_SIGPEND) & !set_of(t, PCB_SIGMASK)) != 0
}

/// Recompute whether thread `t` may have a signal to take, or must
/// park: while its process is stopped or held the note stays set, so
/// that resume parks it (rk_signal) rather than letting it run on. A
/// thread in user mode on another hart when the stop came may reach
/// here first, in sigmask or sigreturn, or start a thread (inherit_thread).
fn renote(t: Proc) {
    t.set(PCB_SIGNOTE, (halted(t.space()) || waits_for(t)) as Word);
}

/// Thread `p` is about to run and its PCB_SIGNOTE is set (resume in
/// kernel/trap.s): take one signal it does not block and act on it, or
/// clear the note if there is none. resume then looks again, so each
/// signal waiting gets its turn, a frame on the one before. 1 when the
/// thread parks instead, its process stopped: another runs (pick), and
/// the note stays, so that it looks again when it goes on.
#[unsafe(no_mangle)]
pub extern "C" fn rk_signal(p: *mut u8) -> i32 {
    let t = Proc(p);
    let sp = t.space();
    if sp.get(PCB_ENDING) != 0 {
        t.set(PCB_SIGNOTE, 0);
        return 0;
    }
    if halted(sp) {
        t.set(PCB_STATE, ST_STOPPED);
        return 1;
    }
    let open = set_of(sp, PCB_SIGPEND) & !set_of(t, PCB_SIGMASK);
    if open == 0 {
        t.set(PCB_SIGNOTE, 0);
        return 0;
    }
    let mut sig = 1;
    while open & bit(sig) == 0 {
        sig += 1;
    }
    sp.set(PCB_SIGPEND, (set_of(sp, PCB_SIGPEND) & !bit(sig)) as Word);
    match action(sp, sig) {
        Action::Ignore => {}
        Action::End => thread::end(sp, WAIT_KILLED, sig),
        Action::Stop => {
            // One blocked until now: it stops the process here.
            stop(sp, sig);
            t.set(PCB_STATE, ST_STOPPED);
            return 1;
        }
        Action::Catch => {
            if !deliver(t, sp, sig, (0, 0)) {
                // Nowhere to put the frame: as a fault would, it ends.
                thread::end(sp, WAIT_KILLED, sig);
            }
        }
    }
    0
}

/// A fault that is a signal: thread `t` divided by zero (SIGFPE,
/// kernel/trap.s on_fault, mm.rs rk_fault). If its process catches the
/// signal and `t` does not block it, `t` takes it now, synchronously:
/// its frame goes on first, and the frame's pc is the faulting `div`,
/// so a handler that returns runs it again and it traps again, as POSIX
/// has it; the handler moves the frame's pc on, or ends the process. A
/// signal waiting that `t` lets in is taken in resume as ever, a frame
/// on this one, so its handler runs before SIGFPE's starts.
/// true if it did. Otherwise (its default, ignored, blocked, the process
/// ending, or no room for the frame) false, and the process ends as a
/// fault, as it did before there was SIGFPE.
pub fn fault(t: Proc, sig: Word) -> bool {
    let sp = t.space();
    sp.get(PCB_ENDING) == 0
        && action(sp, sig) == Action::Catch
        && set_of(t, PCB_SIGMASK) & bit(sig) == 0
        && deliver(t, sp, sig, crate::word::trap())
}

/// Push thread `t`'s registers, pc and mask, the signal and the trap
/// behind it (`trap`: its cause and tval for a fault, 0 and 0 for a
/// signal sent) onto its stack as a SIGFRAME, block `sig` while its handler runs, and start
/// the process's entry with a0 = sig, a1 = the frame and sp just below
/// it. A server woken to run receive again (PCB_RETRY) gets E_INTR from
/// it instead. false if the stack is not the process's memory.
fn deliver(t: Proc, sp: Proc, sig: Word, trap: (Word, Word)) -> bool {
    if t.get(PCB_RETRY) != 0 {
        t.set(PCB_RETRY, 0);
        t.set(PCB_A0, E_INTR);
    }
    let top = t.get(PCB_SP);
    let frame = top - top.rem_euclid(3) - SIGFRAME;
    let mask = t.get(PCB_SIGMASK);
    for k in 0..SIGFRAME / 3 {
        let off = 3 * k;
        let w = if off < SF_PC {
            t.get(off)
        } else if off == SF_PC {
            t.get(PCB_PC)
        } else if off == SF_MASK {
            mask
        } else if off == SF_SIG {
            sig
        } else if off == SF_CAUSE {
            trap.0
        } else {
            trap.1
        };
        let at = user_at(t, frame + off);
        if at.is_null() {
            return false;
        }
        store(at, w);
    }
    t.set(PCB_SIGMASK, (mask as i32 | (bit(sig) & MASKABLE)) as Word);
    t.set(PCB_PC, sp.get(PCB_SIGENTRY));
    t.set(PCB_SP, frame);
    t.set(PCB_A0, sig);
    t.set(PCB_A1, frame);
    t.set(3, 0); // ra: the entry never returns, it calls sigreturn
    renote(t);
    true
}

/// sigreturn(frame): the thread goes back to where the frame says,
/// with its registers and mask; the thread's own tp
/// and gp come back too, as everything else does. Its call returns
/// nothing of its own: a0 is the frame's.
pub fn sys_sigreturn(t: Proc) -> i32 {
    let frame = t.get(PCB_A1);
    if frame % 3 != 0 {
        t.set(PCB_A0, E_FAULT); // words must be aligned
        return RESUME;
    }
    for k in 0..SIGFRAME / 3 {
        if user_at(t, frame + 3 * k).is_null() {
            t.set(PCB_A0, E_FAULT);
            return RESUME;
        }
    }
    let w = |off: Word| load(user_at(t, frame + off));
    for k in 0..SF_PC / 3 {
        if k != 13 {
            t.set(3 * k, w(3 * k)); // every register (word 13 is no register)
        }
    }
    t.set(PCB_PC, w(SF_PC));
    let mask = w(SF_MASK);
    let mask = if (0..1 << NSIG).contains(&mask) { mask as i32 & MASKABLE } else { 0 };
    let old = set_of(t, PCB_SIGMASK);
    t.set(PCB_SIGMASK, mask as Word);
    given_up(t, mask & !old);
    renote(t);
    RESUME
}

/// sigaction(sig, action, entry).
pub fn sys_sigaction(p: Proc) -> i32 {
    let (sig, how, entry) = (p.get(PCB_A1), p.get(PCB_A2), p.get(PCB_A3));
    if sig <= 0 || sig >= NSIG || !(SIG_DFL..=SIG_CATCH).contains(&how) {
        return done(p, E_INVAL);
    }
    if fixed(sig) && how != SIG_DFL {
        return done(p, E_INVAL);
    }
    let sp = p.space();
    let b = bit(sig);
    let (catch, ign) = (set_of(sp, PCB_SIGCATCH), set_of(sp, PCB_SIGIGN));
    let was = if catch & b != 0 {
        SIG_CATCH
    } else if ign & b != 0 {
        SIG_IGN
    } else {
        SIG_DFL
    };
    let (mut catch, mut ign) = (catch & !b, ign & !b);
    if how == SIG_CATCH {
        catch |= b;
        sp.set(PCB_SIGENTRY, entry);
    } else if how == SIG_IGN {
        ign |= b;
    }
    sp.set(PCB_SIGCATCH, catch as Word);
    sp.set(PCB_SIGIGN, ign as Word);
    if action(sp, sig) == Action::Ignore {
        // One waiting goes: it would only be thrown away.
        sp.set(PCB_SIGPEND, (set_of(sp, PCB_SIGPEND) & !b) as Word);
    }
    done(p, was)
}

/// sigmask(how, set): the calling thread's blocked set.
pub fn sys_sigmask(p: Proc) -> i32 {
    let (how, set) = (p.get(PCB_A1), p.get(PCB_A2));
    if !(0..1 << NSIG).contains(&set) {
        return done(p, E_INVAL);
    }
    let set = set as i32 & MASKABLE;
    let old = set_of(p, PCB_SIGMASK);
    let new = match how {
        SIG_BLOCK => old | set,
        SIG_UNBLOCK => old & !set,
        SIG_SETMASK => set,
        _ => return done(p, E_INVAL),
    };
    p.set(PCB_SIGMASK, new as Word);
    given_up(p, new & !old);
    renote(p); // one it now lets in is taken before it runs on
    done(p, old as Word)
}

/// A new process `c` of parent `parent` (spawn): as across fork and
/// exec, it keeps what its parent ignores and blocks; what the parent
/// caught is its default again, since the handlers are not there. It
/// joins the group the parent chose for its children (jobs.tst), and
/// runs as its parent's user (cred.rs).
pub fn inherit(c: Proc, parent: Word) {
    if !(0..NPROC).contains(&parent) {
        c.set(PCB_PGRP, c.pid()); // init, or an orphan: a group of its own
        return;
    }
    let par = Proc::of(parent);
    crate::cred::inherit(c, par); // and its user and groups
    tryst::join_group(c, par.space());
    c.set(PCB_SIGIGN, par.space().get(PCB_SIGIGN));
    c.set(PCB_SIGMASK, par.get(PCB_SIGMASK));
}

/// A new thread `t`, started by thread `p`: it starts with p's mask.
pub fn inherit_thread(t: Proc, p: Proc) {
    t.set(PCB_SIGMASK, p.get(PCB_SIGMASK));
    renote(t);
}

/// The caller's result is `r`, and it goes on.
fn done(p: Proc, r: Word) -> i32 {
    p.set(PCB_A0, r);
    RESUME
}
