// Signals (docs/kernel.md, Signals): POSIX's, kept small. The kernel keeps, for
// each process, the signals sent and not yet taken (PCB_SIGPEND), which it
// catches and which it ignores, and one entry point for every caught signal
// (PCB_SIGENTRY); which handler runs for which signal is the program's business
// (trystd's signal table). Each thread has its own mask of blocked signals
// (PCB_SIGMASK). A set is a binary number, signal s its bit 2^s.
//
// Sending (post) marks the signal pending and sets PCB_SIGNOTE in every thread
// that does not block it; resume looks at that one word on its way back to user
// mode, and calls `take`, which takes one signal and acts on it: ends the
// process, or pushes a frame of the thread's registers onto its stack and runs
// the entry, which returns through sigreturn. A signal whose action is to end the
// process ends it at once if any thread lets it in, as kill always has.
//
// Stop signals (SIGSTOP, and by default SIGTSTP, SIGTTIN and SIGTTOU) stop the
// process rather than end it (docs/kernel.md, Job control): PCB_STOP says so, its
// parent hears (waitpid with WAIT_UNTRACED, and SIGCHLD), and each of its threads
// parks as ST_STOPPED the next time it would go back to user mode, which `take`
// sees to, as the note is set for each. A thread blocked in a call stays blocked,
// and parks when the call ends; for a call a server holds, the server is told
// (mark_held), as for a caught signal, and ends it as it stands, and a call still
// queued is not taken while the process is stopped or held (Proc::halted, ipc.tst
// first_caller), so a stopped process keeps no call that takes what comes for
// whoever runs next. SIGCONT, whatever its action, sets the process going again:
// its parked threads are ready once more, and the server of a call it queued is
// woken (unpark).
//
// A thread blocked in a system call when a caught signal comes is woken with
// E_INTR, so its handler runs now rather than whenever the call would have ended:
// any blocking state but ST_REPLY, where a server holds its call and the reply is
// still to come. Such a call had not happened yet, so calling again is always
// right, and trystd does.
//
// A held call is the server's to end, as part of it may have happened: when no
// thread can take a caught signal now, the server holding the call of each held
// thread that lets it in is told (mark_held), and its receive gives NOTE_INTR
// naming that thread if the call is still held and the signal still waits then
// (ipc.tst, take_notice). The server answers E_INTR, or what the call has done, or
// goes on holding it. A stop tells the server too; the console server ends its
// foreground's reads only on these notices.
//
// A thread running or ready when the signal came takes it on its way back to user
// mode, so post wakes and tells nobody for it; if that thread blocks the signal or
// ends first, the others are woken or told then (given_up), once, as post would
// have.
//
// One fault is a signal: a division by zero is SIGFPE, taken at once by the thread
// that divided if its process catches it and the thread lets it in (fault), and
// otherwise the fault it always was.

use jobs;
use kdata;
use layout::E_FAULT;
use layout::E_INTR;
use layout::E_INVAL;
use layout::KILL_CAUGHT;
use layout::KILL_STOPPED;
use layout::NSIG;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_ENDING;
use layout::PCB_HELD;
use layout::PCB_INTR;
use layout::PCB_INTRS;
use layout::PCB_KILLED;
use layout::PCB_PC;
use layout::PCB_PINNED;
use layout::PCB_RETRY;
use layout::PCB_SIGCATCH;
use layout::PCB_SIGENTRY;
use layout::PCB_SIGIGN;
use layout::PCB_SIGMASK;
use layout::PCB_SIGNOTE;
use layout::PCB_SIGPEND;
use layout::PCB_SP;
use layout::PCB_STOP;
use layout::PCB_STOPWAIT;
use layout::SF_CAUSE;
use layout::SF_MASK;
use layout::SF_PC;
use layout::SF_SIG;
use layout::SF_TVAL;
use layout::SIGCHLD;
use layout::SIGCONT;
use layout::SIGFPE;
use layout::SIGFRAME;
use layout::SIGKILL;
use layout::SIGSTOP;
use layout::SIGTSTP;
use layout::SIGTTIN;
use layout::SIGTTOU;
use layout::SIG_BLOCK;
use layout::SIG_CATCH;
use layout::SIG_DFL;
use layout::SIG_IGN;
use layout::SIG_SETMASK;
use layout::SIG_UNBLOCK;
use layout::ST_CALL;
use layout::ST_LOADING;
use layout::ST_READY;
use layout::ST_RECEIVE;
use layout::ST_REPLY;
use layout::ST_RUNNING;
use layout::ST_STOPPED;
use layout::WAIT_KILLED;
use lock;
use mem::record;
use proc::Proc;
use proc::lock_proc;
use proc::proc_held;
use proc::unlock_proc;
use thread;
use word::load;
use word::store;

// The trap this hart took last, ring 0's `stcause` and `stval` (detrytus
// isa.md 8.2).
const CSR_STCAUSE: Word = 2190;
const CSR_STVAL: Word = 2191;

// Where a record keeps the registers ra, word 1 of them, and r0, word 13.
const PCB_RA: Word = 3;
const PCB_ZERO: Word = 39;

// The bit for signal `sig` in a set.
fn bit(sig: Word) -> Word {
    builtin::bsh(1, sig)
}

// Whether signal `sig` is in `set`.
fn has(set: Word, sig: Word) -> bool {
    builtin::band(set, bit(sig)) != 0
}

// `set` without the signals in `gone`.
fn less(set: Word, gone: Word) -> Word {
    set - builtin::band(set, gone)
}

// Whether `w`, any word, is a set of signals.
fn is_set(w: Word) -> bool {
    w >= 0 && w < bit(NSIG)
}

// What of `set` a mask may hold: SIGKILL and SIGSTOP cannot be blocked, and
// there is no signal 0.
fn maskable(set: Word) -> Word {
    less(set, bit(SIGKILL) + bit(SIGSTOP) + 1)
}

// The signals that stop a process by default.
fn stops() -> Word {
    bit(SIGSTOP) + bit(SIGTSTP) + bit(SIGTTIN) + bit(SIGTTOU)
}

// What a signal does to a process.
#[derive(Copy, Clone, Eq)]
enum Action {
    End,
    Ignore,
    Catch,
    Stop,
}

// What signal `sig` does to process `q` now. Its default for SIGKILL and SIGSTOP,
// always: sigaction refuses to change them.
fn action(q: Proc, sig: Word) -> Action {
    if has(q.get(PCB_SIGCATCH), sig) {
        Action::Catch
    } else if has(q.get(PCB_SIGIGN), sig) || sig == SIGCHLD || sig == SIGCONT {
        Action::Ignore
    } else if has(stops(), sig) {
        Action::Stop
    } else {
        Action::End
    }
}

// Whether thread `t` blocks signal `sig`.
fn blocks(t: Proc, sig: Word) -> bool {
    has(t.get(PCB_SIGMASK), sig)
}

// Take the signals in `gone` off those waiting for process `q`.
fn forget(q: Proc, gone: Word) {
    debug_assert(proc_held()); // the signal fields are PROC's (design 3.3)
    q.set(PCB_SIGPEND, less(q.get(PCB_SIGPEND), gone));
}

// Send signal `sig` (1 to NSIG - 1) to process `q`: 0 if it ends,
// KILL_STOPPED if it stops, KILL_CAUGHT if it goes on (caught, ignored, or
// blocked by every thread for now). It takes PROC: post_held is for a caller
// holding it (bury, jobs, kill, the shutdown, given_up), as a second take would
// panic.
pub fn post(q: Proc, sig: Word) -> Word {
    lock_proc();
    let r = post_held(q, sig);
    unlock_proc();
    r
}

pub fn post_held(q: Proc, sig: Word) -> Word {
    debug_assert(proc_held());
    // Once init is gone a thread may have its slot, which its children still name
    // as their parent: SIGCHLD to it is ignored, as a thread's record catches none.
    debug_assert(sig > 0 && sig < NSIG && (!q.is_thread() || sig == SIGCHLD));
    if q.get(PCB_ENDING) != 0 {
        return 0; // ending already
    }
    // A stop and a continue each undo the other, waiting or done.
    if sig == SIGCONT {
        forget(q, stops());
        cont(q);
    } else if has(stops(), sig) {
        forget(q, bit(SIGCONT));
    }
    let act = action(q, sig);
    if act == Action::Ignore {
        return KILL_CAUGHT;
    }
    if act != Action::Catch && any_lets_in(q, sig) {
        if act == Action::End {
            thread::end(q, WAIT_KILLED, sig);
            return 0;
        }
        stop(q, sig);
        return KILL_STOPPED;
    }
    q.set(PCB_SIGPEND, builtin::bor(q.get(PCB_SIGPEND), bit(sig)));
    // It is caught, or every thread blocks it, and then what follows finds none.
    // Every thread that lets it in looks at resume; if none of them is running or
    // ready, wake one that waits.
    let mut busy = false;
    let mut t = q;
    loop {
        if !blocks(t, sig) {
            // Note and state in one hold of t's lock (interrupt_sleeper).
            t.lock();
            t.set(PCB_SIGNOTE, 1);
            if t.state() == ST_READY || t.state() == ST_RUNNING {
                busy = true;
            }
            t.unlock();
        }
        t = thread::after(t, q);
        if t == q {
            break;
        }
    }
    if !busy && !wake_one(q, sig) {
        tell_servers(q, sig);
    }
    KILL_CAUGHT
}

// Whether a thread of process `q` lets signal `sig` in.
fn any_lets_in(q: Proc, sig: Word) -> bool {
    let mut t = q;
    loop {
        if !blocks(t, sig) {
            return true;
        }
        t = thread::after(t, q);
        if t == q {
            return false;
        }
    }
}

// Wake the first thread of process `q` that lets signal `sig` in and waits in a
// call it may cut short, if there is one: whether there was.
fn wake_one(q: Proc, sig: Word) -> bool {
    let mut t = q;
    loop {
        if !blocks(t, sig) {
            let s = t.lock_peer(ST_CALL);
            if interruptible(t) {
                interrupt(t);
                t.unlock_peer(s);
                return true;
            }
            t.unlock_peer(s);
        }
        t = thread::after(t, q);
        if t == q {
            return false;
        }
    }
}

// Thread `t` has given up the signals in `gone`: it blocks them now (sigmask,
// sigreturn), or it is ending alone (thread_exit). One of them still waiting was
// sent while `t` ran in user mode, since `t` takes every signal it lets in each
// time it goes back there; so post found `t` busy, and woke no sleeper and told no
// server for it. Each is sent again, now that `t` does not let it in:
// a sleeper is woken, or each held thread's server told, once, as post would have.
// Without this, a sibling held in a server keeps its call and its handler waits
// for that call to end by itself, which for a read of the console or an empty pipe
// may be never.
fn given_up(t: Proc, gone: Word) {
    let q = t.space();
    let left = builtin::band(q.get(PCB_SIGPEND), gone);
    if left == 0 {
        return; // as nearly always
    }
    for sig in 1..NSIG {
        if has(left, sig) {
            post_held(q, sig); // it waits still, or ends or stops the process
        }
    }
}

// Thread `t` ends alone (thread_exit): it takes no signal from now on, so those
// it let in are given up.
pub fn thread_ends(t: Proc) {
    set_mask(t, bit(NSIG) - 1);
}

// Thread `t` blocks what a mask may hold of `set` from now on, and gives up what
// it did not block before.
fn set_mask(t: Proc, set: Word) {
    debug_assert(proc_held());
    let old = t.get(PCB_SIGMASK);
    let new = maskable(set);
    t.set(PCB_SIGMASK, new);
    given_up(t, less(new, old));
}

// No thread of process `q` can take caught signal `sig` now: tell the server
// holding the call of each thread that lets it in and waits for a reply. Every one
// is told, not the first alone, since a server that ignores the notice would
// otherwise keep the handler waiting behind a call another server would have
// answered; once one thread takes the signal, the other notices name nobody. Two
// servers that answer before the handler runs may both answer E_INTR, which is
// true of each call: nothing of it happened. The server decides what the call did;
// the kernel never cuts it short, since part of it may have happened.
fn tell_servers(q: Proc, sig: Word) {
    let mut t = q;
    loop {
        if !blocks(t, sig) {
            mark_held(t);
        }
        t = thread::after(t, q);
        if t == q {
            return;
        }
    }
}

// If thread `t` waits for a server's reply (ST_REPLY), mark it (PCB_INTR) and its
// server (PCB_INTRS), and rouse the server, whose receive then names it in a
// NOTE_INTR if it should still be answered (should_answer). Each mark names the
// call at most once.
fn mark_held(t: Proc) {
    let s = t.lock_peer(ST_REPLY); // the mark is P[server]'s, with the call
    if s != t {
        t.set(PCB_INTR, 1);
        s.set(PCB_INTRS, 1);
        s.rouse();
    }
    t.unlock_peer(s);
}

// Whether held thread `t`'s server should answer its call now (ipc.tst,
// take_notice): a signal it lets in waits, which its handler is to take, or its
// process is stopped, and a stopped process must not keep a call that takes what
// comes for whoever runs next. A SIGCONT before the server looks makes a stop's
// mark name nobody.
pub fn should_answer(t: Proc) -> bool {
    waits_for(t) || t.space().get(PCB_STOP) != 0
}

// Whether thread `t`, which has not ended, waits in a system call a signal may cut
// short: any but a call a server holds (ST_REPLY), and not a stopped thread, which
// takes its signals once it goes on, nor a process whose image is still coming
// (ST_LOADING), which takes them once it starts.
fn interruptible(t: Proc) -> bool {
    let s = t.state();
    s < 0 && s != ST_REPLY && s != ST_STOPPED && s != ST_LOADING
}

// Cut the call thread `t` waits in short: it gives E_INTR. The caller holds
// t's lock, and its server's if it is calling (Proc::lock_peer).
fn interrupt(t: Proc) {
    debug_assert(t.get(PCB_RETRY) == 0); // what sets it makes it ready
    t.set(PCB_A0, E_INTR);
    t.ready();
}

// Stop process `q` by signal `sig`: each thread parks on its way to user mode
// (take), and its parent hears of it. The server holding each held thread's call
// is told, as for a caught signal.
fn stop(q: Proc, sig: Word) {
    if q.get(PCB_STOP) != 0 {
        return; // stopped already
    }
    q.set(PCB_STOP, sig);
    q.set(PCB_STOPWAIT, 1);
    let mut t = q;
    loop {
        t.lock(); // as post sets it
        t.set(PCB_SIGNOTE, 1);
        t.unlock();
        mark_held(t); // its server ends the call; it parks as it leaves
        t = thread::after(t, q);
        if t == q {
            break;
        }
    }
    jobs::stopped(q);
}

// Set process `q` going again, if it is stopped or held. A stop nobody has heard of
// yet is gone too: waitpid looks at PCB_STOP first.
fn cont(q: Proc) {
    if !q.halted() {
        return;
    }
    q.set(PCB_STOP, 0);
    q.set(PCB_HELD, 0);
    unpark(q);
}

// Process `q` may go on (no longer stopped or held): each thread parked is ready,
// and each takes the signals waiting for it as it goes. One still stopped stays
// parked. A thread with a call queued wakes its server, which receive passed over
// while the process was halted and may be asleep with nothing else to take.
pub fn unpark(q: Proc) {
    if q.halted() {
        return;
    }
    let mut t = q;
    loop {
        let s = t.lock_peer(ST_CALL);
        if t.state() == ST_STOPPED {
            t.ready();
        } else if s != t {
            s.retry_if(ST_RECEIVE); // t's call is queued at s
        }
        t.unlock_peer(s);
        renote(t);
        t = thread::after(t, q);
        if t == q {
            return;
        }
    }
}

// Thread `t` has just gone to sleep in a system call, or been passed to another
// server (ipc.tst's pass), and the caller still holds t's lock, and its server's
// if it is calling: if its PCB_SIGNOTE is set and a signal it lets in waits, and
// the sleep is one a signal may cut short, wake it with E_INTR. post sets the
// note under t's lock and then, under it again, wakes a thread asleep
// (wake_one), so one of the two sees the other (design 5.2): after t's lock
// goes, its hart reads nothing of it.
// A thread its process's end marked killed while it ran in the kernel goes to sleep
// marked: end readies only one asleep, so it is readied here (every sleep a thread
// enters itself calls this; a stop's park, in take, tests ENDING under PROC
// first), under the same lock
// end marks it under, and resume ends it (kernel/trap.s), as end would have. A pinned
// one waits for its server's copy, as end leaves it.
pub fn interrupt_sleeper(t: Proc) {
    // A call that said it sleeps and left the thread running would lose it:
    // nothing queues it again.
    debug_assert(t.state() != ST_RUNNING);
    if t.get(PCB_KILLED) != 0 {
        lock::count(kdata::killed_sleeps()); // for tests: it came this way
        if t.get(PCB_PINNED) == 0 {
            t.ready();
        }
    } else if t.get(PCB_SIGNOTE) != 0 && waits_for(t) && interruptible(t) {
        interrupt(t);
    }
}

// Thread `t`, the caller, sleeps in `state` under its own lock alone (join, futex
// and lookup): interrupt_sleeper before the lock goes.
pub fn sleep_alone(t: Proc, state: Word) {
    t.lock();
    t.enter(state);
    interrupt_sleeper(t);
    t.unlock();
}

// The signals waiting for thread `t`: its process's that it lets in.
fn waiting(t: Proc) -> Word {
    less(t.space().get(PCB_SIGPEND), t.get(PCB_SIGMASK))
}

fn waits_for(t: Proc) -> bool {
    waiting(t) != 0
}

// Recompute whether thread `t` may have a signal to take, or must park: while its
// process is stopped or held the note stays set, so that resume parks it (take)
// rather than letting it run on. A thread in user mode on another hart when the
// stop came may reach here first, in sigmask or sigreturn, or start a thread
// (inherit_mask).
fn renote(t: Proc) {
    t.lock(); // the note is t's lock's, as post sets it (design 3.3)
    t.set(PCB_SIGNOTE, if t.space().halted() || waits_for(t) { 1 } else { 0 });
    t.unlock();
}

fn clear_note(t: Proc) {
    t.lock();
    t.set(PCB_SIGNOTE, 0);
    t.unlock();
}

// Thread `t` is about to run and its PCB_SIGNOTE is set: take one signal it does
// not block and act on it, or clear the note if there is none. resume then looks
// again, so each signal waiting gets its turn, a frame on the one before. true
// when the thread parks instead, its process stopped: the note stays, so that it
// looks again when it goes on.
pub fn take(t: Proc) -> bool {
    let q = t.space();
    if q.get(PCB_ENDING) != 0 {
        clear_note(t);
        return false;
    }
    if q.halted() {
        t.enter_alone(ST_STOPPED);
        return true;
    }
    let open = waiting(t);
    if open == 0 {
        clear_note(t);
        return false;
    }
    let mut sig = 1;
    while !has(open, sig) {
        sig += 1;
    }
    forget(q, bit(sig));
    match action(q, sig) {
        Action::Ignore => {}
        Action::End => thread::end(q, WAIT_KILLED, sig),
        Action::Stop => {
            // One blocked until now: it stops the process here.
            stop(q, sig);
            t.enter_alone(ST_STOPPED);
            return true;
        }
        Action::Catch => {
            if !deliver(t, sig, 0, 0) {
                // Nowhere to put the frame: as a fault would, it ends.
                thread::end(q, WAIT_KILLED, sig);
            }
        }
    }
    false
}

// A fault that is a signal: thread `t` divided by zero (SIGFPE,
// space::fault). If its process catches the signal and `t` does not block it, `t`
// takes it now, synchronously: its frame goes on first, and the frame's pc is the
// faulting `div`, so a handler that returns runs it again and it traps again, as
// POSIX has it; the handler moves the frame's pc on, or ends the process. A signal
// waiting that `t` lets in is taken in resume as ever, a frame on this one, so its
// handler runs before SIGFPE's starts. true if it did. Otherwise (its default,
// ignored, blocked, the process ending, or no room for the frame) false, and the
// process ends as a fault, as it did before there was SIGFPE.
pub fn fault(t: Proc) -> bool {
    lock_proc(); // ENDING, the actions and the mask the frame sets are PROC's
    let r = faults(t);
    unlock_proc();
    r
}

fn faults(t: Proc) -> bool {
    let q = t.space();
    if q.get(PCB_ENDING) != 0 || action(q, SIGFPE) != Action::Catch || blocks(t, SIGFPE) {
        return false;
    }
    // SAFETY: reading them changes nothing.
    let cause = unsafe { builtin::csrr(CSR_STCAUSE) };
    let tval = unsafe { builtin::csrr(CSR_STVAL) };
    deliver(t, SIGFPE, cause, tval)
}

// Push thread `t`'s registers, pc and mask, the signal and the trap behind it
// (its cause and tval for a fault, 0 and 0 for a signal sent) onto its stack as a
// SIGFRAME, block `sig` while its handler runs, and start the process's entry with
// a0 = sig, a1 = the frame and sp just below it. A server woken to run receive
// again (PCB_RETRY) gets E_INTR from it instead. false if the stack is not the
// process's memory.
fn deliver(t: Proc, sig: Word, cause: Word, tval: Word) -> bool {
    debug_assert(proc_held()); // the mask it sets
    if t.get(PCB_RETRY) != 0 {
        t.set(PCB_RETRY, 0);
        t.set(PCB_A0, E_INTR);
    }
    let top = t.get(PCB_SP);
    let frame = top - top % 3 - SIGFRAME; // no process has memory below 0
    let b = match record(t, frame, SIGFRAME) {
        Some(b) => b,
        None => return false,
    };
    let mut off = 0;
    while off < SF_PC {
        store(b.at(off), t.get(off));
        off += 3;
    }
    let mask = t.get(PCB_SIGMASK);
    store(b.at(SF_PC), t.get(PCB_PC));
    store(b.at(SF_MASK), mask);
    store(b.at(SF_SIG), sig);
    store(b.at(SF_CAUSE), cause);
    store(b.at(SF_TVAL), tval);
    t.set(PCB_SIGMASK, builtin::bor(mask, maskable(bit(sig))));
    t.set(PCB_PC, t.space().get(PCB_SIGENTRY));
    t.set(PCB_SP, frame);
    t.set(PCB_A0, sig);
    t.set(PCB_A1, frame);
    t.set(PCB_RA, 0); // the entry never returns, it calls sigreturn
    renote(t);
    true
}

// sigreturn(frame): the thread goes back to where the frame says, with its
// registers and mask; the thread's own tp and gp come back too, as everything else
// does. Its call returns nothing of its own: a0 is the frame's. Under PROC, as
// is sigmask: the mask, and what it gives up posted again, are one step.
pub fn sigreturn(t: Proc) {
    lock_proc();
    returns(t);
    unlock_proc();
}

fn returns(t: Proc) {
    let b = match record(t, t.get(PCB_A1), SIGFRAME) {
        Some(b) => b,
        None => {
            t.set(PCB_A0, E_FAULT);
            return;
        }
    };
    let mut off = 0;
    while off < SF_PC {
        t.set(off, load(b.at(off)));
        off += 3;
    }
    t.set(PCB_ZERO, 0); // r0's, which a next frame would show
    t.set(PCB_PC, load(b.at(SF_PC)));
    let mask = load(b.at(SF_MASK));
    set_mask(t, if is_set(mask) { mask } else { 0 });
    renote(t);
}

// sigaction(sig, action, entry). Under PROC, which the actions are.
pub fn sigaction(p: Proc) -> Word {
    lock_proc();
    let r = acts(p);
    unlock_proc();
    r
}

fn acts(p: Proc) -> Word {
    debug_assert(proc_held());
    let sig = p.get(PCB_A1);
    let how = p.get(PCB_A2);
    if sig <= 0 || sig >= NSIG || how < SIG_DFL || how > SIG_CATCH {
        return E_INVAL;
    }
    if (sig == SIGKILL || sig == SIGSTOP) && how != SIG_DFL {
        return E_INVAL; // nothing changes what these do
    }
    let q = p.space();
    let catch = q.get(PCB_SIGCATCH);
    let ign = q.get(PCB_SIGIGN);
    let b = bit(sig);
    q.set(PCB_SIGCATCH, less(catch, b) + if how == SIG_CATCH { b } else { 0 });
    q.set(PCB_SIGIGN, less(ign, b) + if how == SIG_IGN { b } else { 0 });
    if how == SIG_CATCH {
        q.set(PCB_SIGENTRY, p.get(PCB_A3));
    }
    if action(q, sig) == Action::Ignore {
        forget(q, b); // one waiting goes: it would only be thrown away
    }
    if has(catch, sig) {
        SIG_CATCH
    } else if has(ign, sig) {
        SIG_IGN
    } else {
        SIG_DFL
    }
}

// sigmask(how, set): the calling thread's blocked set. Under PROC, which the
// mask is: post reads every thread's.
pub fn sigmask(p: Proc) -> Word {
    lock_proc();
    let r = masks(p);
    unlock_proc();
    r
}

fn masks(p: Proc) -> Word {
    let how = p.get(PCB_A1);
    let set = p.get(PCB_A2);
    let old = p.get(PCB_SIGMASK);
    if !is_set(set) {
        return E_INVAL;
    }
    let new = if how == SIG_BLOCK {
        builtin::bor(old, set)
    } else if how == SIG_UNBLOCK {
        less(old, set)
    } else if how == SIG_SETMASK {
        set
    } else {
        return E_INVAL;
    };
    set_mask(p, new);
    renote(p); // one it now lets in is taken before it runs on
    old
}

// A new process `c` of process `par` (spawn): as across fork and exec, it keeps
// what its parent ignores and blocks (its first thread, whichever started it); what
// the parent caught is its default again, since the handlers are not there.
pub fn inherit(c: Proc, par: Proc) {
    debug_assert(proc_held()); // spawn's
    c.set(PCB_SIGIGN, par.get(PCB_SIGIGN));
    inherit_mask(c, par);
}

// A new thread or process `t`, started by thread `p`: it starts with p's mask.
pub fn inherit_mask(t: Proc, p: Proc) {
    debug_assert(proc_held()); // spawn's or thread start's
    t.set(PCB_SIGMASK, p.get(PCB_SIGMASK));
    renote(t);
}
