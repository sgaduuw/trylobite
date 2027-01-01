// Server names: a server registers a name, with the version of the protocol it
// speaks, once it is ready for calls; a client looks the name up to find the
// server's process number, and can sleep until it is there. So no server
// needs a fixed process number, and a client that starts before its server
// waits instead of failing.
//
// The kernel keeps the names, not a server: a naming server would need a
// fixed number itself, take one of the NPROC slots, and cost every lookup a
// call and a reply. The kernel also sees every process end (wait.tst, bury),
// so a name goes the moment its server does, with no notice to pass on: a
// name that is there belongs to a live process.
//
// The records are `names` in kernel/data.s, NSRV of SRV trytes. One is free
// while its SRV_VERSION is 0. Names are compared whole, zero-padded to
// SRV_NAME_MAX + 1 trytes, under NAMES. A name is copied in from the caller
// before NAMES is taken, to keep the hold short: a copy may grow the stack.

use kdata;
use layout::E_EXIST;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_NAMETOOLONG;
use layout::E_NOENT;
use layout::E_NOPROC;
use layout::E_NOSPC;
use layout::LOCK_NAMES;
use layout::LOOKUP_WAIT;
use layout::LOOKUP_WHILE;
use layout::NSRV;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::SRV;
use layout::SRV_NAME;
use layout::SRV_NAME_MAX;
use layout::SRV_PID;
use layout::SRV_VERSION;
use layout::ST_LOOKUP;
use lock;
use mem::page_left;
use mem::user_at;
use proc::Proc;
use signal;
use word::load;
use word::load_tryte;
use word::store;
use word::store_tryte;

const KEY: Word = SRV_NAME_MAX + 1;

fn lock() {
    lock::take(kdata::names_lk(), LOCK_NAMES);
}

fn unlock() {
    lock::give(kdata::names_lk(), LOCK_NAMES);
}

// Record `i`'s address.
fn record(i: Word) -> Word {
    kdata::names_at() + i * SRV
}

// register(name, version).
pub fn register(p: Proc) -> Word {
    let version = p.get(PCB_A2);
    if version <= 0 {
        return E_INVAL;
    }
    let mut key: [Tryte; KEY] = [0; KEY];
    let bad = key_in(p, p.get(PCB_A1), inout key);
    if bad != 0 {
        return bad;
    }
    // ponytail: no gone test, though design 5.6 lists one: the caller is
    // running this, so nobody is burying it.
    lock();
    let r = put(p, key, version);
    unlock();
    r
}

// register's work, under NAMES.
fn put(p: Proc, key: [Tryte; KEY], version: Word) -> Word {
    let r = match find(key) {
        Some(r) => {
            if load(r + SRV_PID) != p.pid() {
                return E_EXIST;
            }
            r // its own name: a new version
        }
        None => match free() {
            Some(r) => {
                for k in 0..KEY {
                    store_tryte(r + SRV_NAME + k, key[k] as Word);
                }
                store(r + SRV_PID, p.pid());
                r
            }
            None => return E_NOSPC,
        },
    };
    store(r + SRV_VERSION, version);
    wake_lookups();
    0
}

// lookup(name, how, pid): whether it sleeps. Sleeping in it, a process is
// woken by every register and every process that ends, and runs it again
// (PCB_RETRY), so it changes nothing before it finds the name. With
// LOOKUP_WHILE it stops waiting once process pid has ended, or if it never
// was: init waits so for a server it has just started, which may end before
// it registers.
pub fn lookup(p: Proc) -> bool {
    let mut key: [Tryte; KEY] = [0; KEY];
    let bad = key_in(p, p.get(PCB_A1), inout key);
    if bad != 0 {
        p.set(PCB_A0, bad);
        return false;
    }
    // The test and the sleep in one hold, as register wakes under it.
    lock();
    let sleeps = match found(p, key) {
        Some(r) => {
            p.set(PCB_A0, r);
            false
        }
        None => {
            lock::hold_ticks(kdata::lookup_hold()); // a register's window, in tests
            signal::sleep_alone(p, ST_LOOKUP);
            true
        }
    };
    unlock();
    sleeps
}

// lookup's result, or None to sleep, under NAMES.
fn found(p: Proc, key: [Tryte; KEY]) -> Option[Word] {
    debug_assert(lock::held(kdata::names_lk()));
    if let Some(r) = find(key) {
        p.set(PCB_A1, load(r + SRV_VERSION));
        return Some(load(r + SRV_PID));
    }
    let how = p.get(PCB_A2);
    if how == LOOKUP_WAIT {
        return None;
    }
    if how != LOOKUP_WHILE {
        return Some(E_NOENT);
    }
    // Is pid still there? Gone, a free slot or ended: no. Its gone mark is set
    // before its bury takes NAMES (names::ended), so either this sees the mark
    // or that wakes this.
    match Proc::alive(p.get(PCB_A3)) {
        Some(_) => None,
        None => Some(E_NOPROC),
    }
}

// Copy the name at `at` in the caller's memory (its page, a block window or
// heap it has, on across pages) to `key`, all 0: 0, or E_FAULT if it leaves
// the caller's memory before its 0, E_NAMETOOLONG, or E_INVAL (empty).
fn key_in(p: Proc, at: Word, inout key: [Tryte; KEY]) -> Word {
    let mut n = 0; // trytes copied before the 0
    loop {
        let page = user_at(p, at + n);
        if page == 0 {
            return E_FAULT;
        }
        for k in 0..page_left(at + n) {
            let t = load_tryte(page + k);
            if t == 0 {
                return if n == 0 { E_INVAL } else { 0 };
            }
            if n == SRV_NAME_MAX {
                return E_NAMETOOLONG;
            }
            key[n] = t as Tryte;
            n += 1;
        }
    }
}

// The record named `key`.
fn find(key: [Tryte; KEY]) -> Option[Word] {
    for i in 0..NSRV {
        let r = record(i);
        if load(r + SRV_VERSION) != 0 && is_named(r, key) {
            return Some(r);
        }
    }
    None
}

fn is_named(r: Word, key: [Tryte; KEY]) -> bool {
    for k in 0..KEY {
        if load_tryte(r + SRV_NAME + k) != key[k] as Word {
            return false;
        }
    }
    true
}

// A free record.
fn free() -> Option[Word] {
    for i in 0..NSRV {
        if load(record(i) + SRV_VERSION) == 0 {
            return Some(record(i));
        }
    }
    None
}

// A name came or changed, or a process ended: every process asleep in lookup
// looks again.
fn wake_lookups() {
    debug_assert(lock::held(kdata::names_lk()));
    let mut q = Proc::of(0);
    let end = Proc::end();
    while q.addr() < end {
        if q.state() == ST_LOOKUP {
            // retry_if tests it again, under the lock.
            q.lock();
            q.retry_if(ST_LOOKUP);
            q.unlock();
        }
        q = q.next();
    }
}

// Process or thread `pid` has ended: its names go, and whoever waits in
// lookup looks again, as one may wait only while it lives.
pub fn ended(pid: Word) {
    lock();
    for i in 0..NSRV {
        if load(record(i) + SRV_PID) == pid {
            store(record(i) + SRV_VERSION, 0);
        }
    }
    wake_lookups();
    unlock();
}
