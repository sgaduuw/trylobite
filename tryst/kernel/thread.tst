// Threads (docs/kernel.md, Threads): more than one slot of the process table
// running in one address space. A thread has a record of its own, so its
// registers, state, messages, alarm and name are its own, and every call that
// blocks blocks it alone; what it shares with its process it reaches through
// PCB_SPACE (Proc::space): memory (mem::user_at, window, brk), descriptors
// (desc.tst), children (spawn, wait, kill) and the end.
//
// The process's first slot owns the pages and stays until the last of its threads
// has gone. exit, a fault or a kill in any thread ends the whole process (end):
// every thread is killed, and goes the next time the kernel would run it, as a
// killed process does; the process waits as ST_DYING until the last has, so no
// hart is still running in its address space when its pages go back
// (wait::release). A thread that calls thread_exit goes alone, and stays as
// ST_ZOMBIE until another thread of its process joins it (or the process ends).
//
// futex is the one way for threads to wait for each other besides join: atomics
// make the lock, and a thread that finds it taken sleeps on its word until the
// holder wakes it. F, the process's futex lock (PCB_FLOCK), makes the test and the
// sleep one step against a wake, which takes it too, so a wake that comes after the
// holder's store cannot be missed: the store is made before the waker's call, so
// before its give of F, and a waiter that takes F after sees it.

use console::putn;
use console::puts;
use ipc;
use kdata;
use layout::E_AGAIN;
use layout::E_BUSY;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_NOCHILD;
use layout::E_NOSLOT;
use layout::FUTEX_WAIT;
use layout::FUTEX_WAIT_WORD;
use layout::FUTEX_WAKE;
use layout::JOIN_POLL;
use layout::JOIN_WAIT;
use layout::LOCK_F;
use layout::NO_PARENT;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_A4;
use layout::PCB_CALLERS;
use layout::PCB_CODE;
use layout::PCB_ENDING;
use layout::PCB_FLOCK;
use layout::PCB_GONE;
use layout::PCB_GP;
use layout::PCB_HOW;
use layout::PCB_KILLED;
use layout::PCB_NAME;
use layout::PCB_PARENT;
use layout::PCB_PC;
use layout::PCB_PINNED;
use layout::PCB_PTBR;
use layout::PCB_SP;
use layout::PCB_SPACE;
use layout::PCB_TEXIT;
use layout::PCB_THREADS;
use layout::PCB_TP;
use layout::PROC_NAME;
use layout::ST_CALL;
use layout::ST_DYING;
use layout::ST_EXITED;
use layout::ST_FUTEX;
use layout::ST_JOIN;
use layout::ST_ZOMBIE;
use layout::WAIT_KILLED;
use lock;
use mem::lookup;
use names;
use proc::Proc;
use proc::is_pid;
use proc::lock_proc;
use proc::proc_held;
use proc::unlock_proc;
use signal;
use space::ptbr;
use spawn::claim;
use spawn::free_slot;
use word::copy;
use word::load;
use word::load_tryte;

// The one after `t` of process `own` and its threads that have not ended, in a
// ring: the process itself, its threads in the table's order, and the process
// again. Most have none, and then there is no walk. To visit each:
// `let mut t = own; loop { ...; t = after(t, own); if t == own { break; } }`.
pub fn after(t: Proc, own: Proc) -> Proc {
    if own.get(PCB_THREADS) == 0 {
        return own;
    }
    let me = own.pid();
    let end = Proc::end();
    let mut q = if t == own { Proc::of(0) } else { t.next() };
    while q.addr() < end {
        if q.get(PCB_SPACE) == me && q != own && q.is_alive() {
            return q;
        }
        q = q.next();
    }
    own
}

// thread(entry, stack, arg, tp): start a thread of the caller's process. It runs
// from entry with sp = stack, a0 = arg and tp = tp (the thread's own data, say),
// and the caller's gp, in a slot of its own; its number, or E_NOSLOT. Under PROC:
// the slot, and THREADS, which bury counts down.
pub fn start(p: Proc) -> Word {
    lock::hold_ticks(kdata::start_hold()); // an end's window, in tests
    lock_proc();
    let r = starts(p);
    unlock_proc();
    r
}

fn starts(p: Proc) -> Word {
    let own = p.space();
    // Without K (C4b) an end may have come since ktrap's look at PCB_KILLED:
    // it marked each thread killed, this one too, which goes at resume, and a
    // thread started now would run on unkilled and the process never end.
    if own.get(PCB_ENDING) != 0 {
        lock::count(kdata::start_refused()); // for tests: it came this way
        return E_NOSLOT;
    }
    let t = match free_slot() {
        Some(t) => t,
        None => return E_NOSLOT,
    };
    claim(t, own);
    t.set(PCB_PTBR, ptbr(t, own));
    t.set(PCB_PARENT, NO_PARENT); // the process's children are its own
    own.lock(); // the name is P's (design 3.3), and without K (C4b) a rename
    copy(t.addr() + PCB_NAME, own.addr() + PCB_NAME, PROC_NAME); // may run
    own.unlock();
    t.set(PCB_PC, p.get(PCB_A1));
    t.set(PCB_SP, p.get(PCB_A2));
    t.set(PCB_A0, p.get(PCB_A3));
    t.set(PCB_TP, p.get(PCB_A4));
    t.set(PCB_GP, p.get(PCB_GP));
    signal::inherit_mask(t, p);
    own.set(PCB_THREADS, own.get(PCB_THREADS) + 1);
    t.lock();
    t.ready(); // a hart waiting for work can run it
    t.unlock();
    t.pid()
}

// thread_exit(code): end the calling thread alone; its code waits in its saved a1
// for join. A process's first thread cannot, and false: it owns the pages, and
// ends with exit.
pub fn exit(p: Proc) -> bool {
    if !p.is_thread() {
        return false;
    }
    lock_proc();
    signal::thread_ends(p); // its mask, and what it gave up posted again
    p.set(PCB_TEXIT, 1); // PROC's, which release reads
    unlock_proc();
    true
}

// join(tid, how): the code thread tid ended with, in a1, once it has; with
// JOIN_WAIT the caller sleeps until then (bury hands it over), with JOIN_POLL it
// gets E_BUSY. Only another thread of the caller's process can be joined, and only
// once. true if the caller blocks.
// The test and the sleep are one step under PROC against thread::bury, which hands
// the code over under it (design 5.1).
pub fn join(p: Proc) -> bool {
    lock_proc();
    let r = join_now(p, p.get(PCB_A1), p.get(PCB_A2));
    let sleeps = r == E_BUSY && p.get(PCB_A2) == JOIN_WAIT;
    if sleeps {
        signal::sleep_alone(p, ST_JOIN);
    } else {
        p.set(PCB_A0, r);
    }
    unlock_proc();
    sleeps
}

// join's result if thread `tid` has ended or cannot be joined, else E_BUSY.
fn join_now(p: Proc, tid: Word, how: Word) -> Word {
    debug_assert(proc_held());
    if how != JOIN_WAIT && how != JOIN_POLL || tid == p.pid() {
        return E_INVAL;
    }
    // A slot in its space that is not the process's own, ended or not.
    if !is_pid(tid) {
        return E_NOCHILD;
    }
    let t = Proc::of(tid);
    t.lock(); // its state, which bury sets under it
    let r = if t.state() == ST_EXITED || !t.is_thread() || t.space() != p.space() {
        E_NOCHILD
    } else if t.state() != ST_ZOMBIE {
        E_BUSY
    } else {
        p.set(PCB_A1, t.get(PCB_A1));
        t.enter(ST_EXITED); // the slot is free
        0
    };
    t.unlock();
    r
}

// futex(address, op, value): FUTEX_WAIT sleeps while the u32 at address is value,
// and FUTEX_WAIT_WORD while the aligned word there is; FUTEX_WAKE wakes at most
// value of the threads of the caller's process sleeping at address, whichever way
// they wait, and gives how many. true if the caller blocks.
pub fn futex(p: Proc) -> bool {
    let at = p.get(PCB_A1);
    let op = p.get(PCB_A2);
    let value = p.get(PCB_A3);
    let r = if op == FUTEX_WAIT || op == FUTEX_WAIT_WORD {
        // Grown first, with no lock held, as growing a stack takes pages: the test
        // under F then grows nothing. No page a process has goes before it ends
        // (brk never shrinks, a window stays), so what this finds is there then.
        let r = is(p, op, at, value, true);
        let r = if r == E_FAULT {
            r
        } else {
            let f = p.space();
            lock_f(f);
            let r = is(p, op, at, value, false);
            if r == 0 {
                lock::hold_ticks(kdata::futex_hold()); // the window, in tests
                signal::sleep_alone(p, ST_FUTEX); // FUTEX_WAKE makes it ready, with 0
            }
            unlock_f(f);
            r
        };
        if r == 0 {
            return true;
        }
        r
    } else if op == FUTEX_WAKE && value >= 0 {
        let f = p.space();
        lock_f(f);
        let r = wake(p.get(PCB_SPACE), at, value);
        unlock_f(f);
        r
    } else {
        E_INVAL
    };
    p.set(PCB_A0, r);
    false
}

// F of process `f`.
fn lock_f(f: Proc) {
    lock::take(f.addr() + PCB_FLOCK, LOCK_F);
}

fn unlock_f(f: Proc) {
    lock::give(f.addr() + PCB_FLOCK, LOCK_F);
}

// Whether the word `op` waits on at `at` is `value`, as u32_is and word_is say.
fn is(p: Proc, op: Word, at: Word, value: Word, grows: bool) -> Word {
    if op == FUTEX_WAIT { u32_is(p, at, value, grows) } else { word_is(p, at, value, grows) }
}

// Wake at most `most` of the threads of process number `me` that sleep at `at`:
// how many. Under the process's F, which each waiter's test and sleep hold.
fn wake(me: Word, at: Word, most: Word) -> Word {
    debug_assert(lock::held(Proc::of(me).addr() + PCB_FLOCK));
    let mut woken = 0;
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end && woken < most {
        // Looked at first without its lock, as most records are not, then again
        // with it.
        if q.waits_in(ST_FUTEX, me, at) {
            q.lock();
            if q.waits_in(ST_FUTEX, me, at) {
                q.set(PCB_A0, 0);
                q.ready();
                woken += 1;
            }
            q.unlock();
        }
        q = q.next();
    }
    woken
}

const U32_MAX: Word = 4294967295;

// 0 if the u32 at user address `at` of `p` is `value` (taken as a u32), E_AGAIN if
// not, E_FAULT if any of it is not there: four trytes as Rust keeps one, low byte
// first, each 0 to 255. Each is looked up alone, as a u32 may straddle two pages.
// A stack page not there yet is grown only if `grows` (mem::lookup).
fn u32_is(p: Proc, at: Word, value: Word, grows: bool) -> Word {
    let mut v = 0;
    let mut k = 3;
    while k >= 0 {
        let t = lookup(p, at + k, grows);
        if t == 0 {
            return E_FAULT;
        }
        v = v * 256 + builtin::band(load_tryte(t), 255);
        k -= 1;
    }
    if v == builtin::band(value, U32_MAX) { 0 } else { E_AGAIN }
}

// The same of the word at `at`, as Tryst's AtomicWord keeps one: whole, so that a
// lock's word needs no u32 view. E_FAULT too if `at` is not a word's address; an
// aligned word never crosses a page.
fn word_is(p: Proc, at: Word, value: Word, grows: bool) -> Word {
    let t = if at % 3 == 0 { lookup(p, at, grows) } else { 0 };
    if t == 0 {
        E_FAULT
    } else if load(t) == value {
        0
    } else {
        E_AGAIN
    }
}

// End process `own`, as `how` and `code` say (its saved a0 and a1 once it is
// buried, for its parent's wait), unless it is ending already: mark it and each of
// its threads killed, so each goes the next time the kernel would run it
// (on_kill), and make those that wait ready for that.
pub fn end(own: Proc, how: Word, code: Word) {
    debug_assert(proc_held()); // its fields are PROC's, KILLED with each P
    if own.get(PCB_ENDING) != 0 {
        return;
    }
    own.set(PCB_ENDING, 1);
    own.set(PCB_HOW, how);
    own.set(PCB_CODE, code);
    let mut t = own;
    loop {
        // What has ended is not in the ring, or was ending already.
        debug_assert(t.is_alive() && t.state() != ST_DYING);
        let s = t.lock_peer(ST_CALL); // its server's too, which ready unmarks
        t.set(PCB_KILLED, 1);
        if t.state() < 0 && t.get(PCB_PINNED) == 0 {
            t.ready(); // nothing else would wake it; a pinned one, its server's
        } // copy (ipc.tst, copy_call), once its pages are done with
        t.unlock_peer(s);
        t = after(t, own);
        if t == own {
            return;
        }
    }
}

// The process or thread `p` was found killed (kernel/trap.s, on_kill), and ends as
// `end` said. Its process says so once, when a kill ended it rather than an exit or a
// fault in a thread.
pub fn on_kill(p: Proc) {
    p.lock(); // end sets it under the lock, the thread running or not
    p.set(PCB_KILLED, 0);
    p.unlock();
    let own = p.space();
    debug_assert(own.get(PCB_ENDING) != 0); // only end marks one killed
    if p == own {
        say_killed(own);
    }
}

// If a kill ended process `own`, say so: once, from its own record's end, which
// comes by on_kill, or by release if it was exiting or faulting as the kill came
// (wait.tst, releases).
pub fn say_killed(own: Proc) {
    if own.get(PCB_HOW) == WAIT_KILLED {
        puts("trylobite: process ");
        putn(own.pid());
        puts(" killed\n");
    }
}

// Thread `t` has ended (wait::release). Servers and names hear of it, as of
// a process; its descriptors are the process's, and stay, and it drives no device
// (devices.tst). Its code goes to a thread waiting in join for it, else it stays as
// ST_ZOMBIE for one; when the process is ending, nobody will join, and the slot is
// free at once.
pub fn bury(t: Proc) {
    debug_assert(proc_held()); // the process's THREADS (wait::release)
    let own = t.space();
    let tid = t.pid();
    t.lock(); // as wait.tst's bury: gone first, so no call reaches it now
    t.set(PCB_GONE, 1);
    t.clear_alarm(); // nobody to ring for now
    t.unlock();
    ipc::ended(t);
    debug_assert(t.get(PCB_CALLERS) == 0); // each call to it has failed
    names::ended(tid);
    debug_assert(own.get(PCB_THREADS) > 0);
    own.set(PCB_THREADS, own.get(PCB_THREADS) - 1);
    if own.get(PCB_ENDING) != 0 {
        t.enter_alone(ST_EXITED);
        return;
    }
    let mut taken = false;
    let me = own.pid();
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        // As wake does: without its lock first, then again with it.
        if q.waits_in(ST_JOIN, me, tid) {
            q.lock();
            if q.waits_in(ST_JOIN, me, tid) {
                if taken {
                    q.set(PCB_A0, E_NOCHILD); // another join had it
                } else {
                    q.set(PCB_A0, 0);
                    q.set(PCB_A1, t.get(PCB_A1));
                    taken = true;
                }
                q.ready();
            }
            q.unlock();
        }
        q = q.next();
    }
    t.enter_alone(if taken { ST_EXITED } else { ST_ZOMBIE });
}
