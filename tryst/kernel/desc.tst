// Descriptors: a table in each process's record, turning read and write on a
// number into calls to the server behind it. The kernel keeps only the routing:
// which server, and the handle that server gave out. Only the server puts a
// descriptor into a table (give), so a handle cannot be forged; and since
// SYS_CALL refuses the IO_ operations, a server that gets one knows the kernel
// brought it from a descriptor it gave. The kernel tells the server when the
// last descriptor naming a handle goes, so the server never has to know who
// holds its handles.
//
// A server may also reserve a descriptor before the work it names, and fill it
// last (reserve, fill): a call whose work can fail, or cannot be undone, learns
// that the caller has no descriptor free before it starts, and hands it over
// only once it is done. A reserved descriptor names nothing, so nothing else can
// take, copy or overwrite it, and it is free again when the held call ends
// unfilled (release).
//
// A descriptor is DESC trytes of the record from PCB_DESCS, three words: the
// server plus 1, the handle, and its flags. Open, the server word is not 0.
// Free, the server and handle words are both 0. Reserved, the server word is 0,
// the handle word the reserving server plus 1 and the flags word the client
// thread whose call it holds: the server word stays 0, so every test for an open
// descriptor passes over it. Only Desc's functions know this.
//
// A process's descriptors are its D's (PCB_DLOCK, design 3.3): every write
// holds it, and so does io between finding the server and calling it. The
// counts of the descriptors naming each server's handles (PCB_REFS, PCB_NAMED)
// change from every process under its own D, so they are moved in one step
// (word::add); a live server's handle count crosses 0 only under the server's
// P, with its closed flag (put, unref); a dead one's forget counts it down.

use ipc;
use ipc::lock_client;
use layout::DESC;
use layout::E_BADF;
use layout::E_BUSY;
use layout::E_INVAL;
use layout::E_MFILE;
use layout::E_NOPROC;
use layout::FD_NOINHERIT;
use layout::IO_FIRST;
use layout::LOCK_D;
use layout::NDESC;
use layout::NHANDLE;
use layout::PCB_A0;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_A4;
use layout::PCB_A5;
use layout::PCB_CLOSED;
use layout::PCB_DESCS;
use layout::PCB_DLOCK;
use layout::PCB_GONE;
use layout::PCB_NAMED;
use layout::PCB_REFS;
use layout::PCB_RESV;
use layout::PCB_SIZE;
use layout::ST_EXITED;
use kdata;
use lock;
use proc::Proc;
use proc::is_pid;
use proc::proc_held;
use word::add;
use word::load;
use word::store;

// D[s]: the lock on process `s`'s descriptors, `s` a process, not a thread.
// A hart holds one at a time: forget takes and gives each in turn.
pub fn lock(s: Proc) {
    lock::take(s.addr() + PCB_DLOCK, LOCK_D);
}

pub fn unlock(s: Proc) {
    lock::give(s.addr() + PCB_DLOCK, LOCK_D);
}

fn held(s: Proc) -> bool {
    lock::held(s.addr() + PCB_DLOCK)
}

// Take the D of the process whose descriptors thread or process `c` has; that
// process. `c`'s PCB_SPACE is read before its lock is held, so it is read again
// under it: a record that changed hands in between is taken again. The D keeps
// that process's table, not `c`: once `c` ends, its slot may take a tenant of
// another process while the D is held, so what is found after `c`'s own lock
// is given is found through the process (give).
fn lock_of(c: Proc) -> Proc {
    loop {
        let s = c.space();
        lock(s);
        if c.space() == s {
            return s;
        }
        unlock(s);
    }
}

// Before a reply, a pass or a server's end frees what the server reserved for
// thread `pid`'s call (release): take D of its process first, as D comes before
// P, if `pid` is a number and its PCB_RESV, read before P, says there is
// anything. Only the thread holding the call reserves for it, and that thread,
// or its server's end, when no thread of it runs, is what frees, so the count
// cannot rise from 0 between. The process taken, by number, or -1 for none (an
// Option goes through memory, and reply is hot).
pub fn lock_reserved(pid: Word) -> Word {
    if !is_pid(pid) || Proc::of(pid).get(PCB_RESV) == 0 {
        return -1;
    }
    lock_of(Proc::of(pid)).pid()
}

// The D lock_reserved took, if any.
pub fn unlock_reserved(s: Word) {
    if s >= 0 {
        unlock(Proc::of(s));
    }
}

// A descriptor, by address.
#[derive(Copy, Clone, Eq)]
struct Desc {
    at: Word,
}

impl Desc {
    // Process `p`'s descriptor `fd`, which must be in range: for a thread, its
    // process's, as threads share them.
    fn of(p: Proc, fd: Word) -> Desc {
        debug_assert(fd >= 0 && fd < NDESC);
        Desc { at: p.space().addr() + PCB_DESCS + fd * DESC }
    }

    // The next one. To walk a process's, NDESC of them from Desc::of(p, 0).
    fn next(self) -> Desc {
        Desc { at: self.at + DESC }
    }

    // The server plus 1, or 0 when it names nothing.
    fn server(self) -> Word {
        load(self.at)
    }

    fn handle(self) -> Word {
        load(self.at + 3)
    }

    fn flags(self) -> Word {
        load(self.at + 6)
    }

    // The record it is in. Only checked builds ask, so a division is cheap
    // enough.
    fn record(self) -> Proc {
        Proc::of((self.at - Proc::of(0).addr()) / PCB_SIZE)
    }

    // Every write holds its process's D, but those into a free slot's record
    // (ST_EXITED): inherit's into the new child, under PROC, which keeps burial's
    // descriptor walk, the one other reader of that record, out until it is done.
    // A write into a free slot without PROC is a stray one, into a record whose
    // tenant has gone (give, before C4c1 found the table through the process).
    fn may_write(self) -> bool {
        let r = self.record();
        held(r) || (r.state() == ST_EXITED && proc_held())
    }

    fn set(self, server: Word, handle: Word, flags: Word) {
        debug_assert(self.may_write());
        store(self.at, server);
        store(self.at + 3, handle);
        store(self.at + 6, flags);
    }

    fn set_flags(self, flags: Word) {
        debug_assert(self.may_write());
        store(self.at + 6, flags);
    }

    // It names a server's handle.
    fn is_open(self) -> bool {
        self.server() != 0
    }

    // It names nothing and nobody has reserved it.
    fn is_free(self) -> bool {
        self.server() == 0 && self.handle() == 0
    }

    // Reserve it for the held call `k`.
    fn reserve(self, k: Held) {
        self.set(0, k.server, k.client);
    }

    // Whether it is reserved for the held call `k`.
    fn reserved_for(self, k: Held) -> bool {
        self.server() == 0 && self.handle() == k.server && self.flags() == k.client
    }

    fn clear(self) {
        self.set(0, 0, 0);
    }
}

// A call a server holds, as a reservation names it: the server's process plus 1
// and the client thread. The call is held by the thread that received it, but
// what it gives belongs to its process: a thread's end does not clear
// descriptors, a process's does (ended).
#[derive(Copy, Clone)]
struct Held {
    server: Word,
    client: Word,
}

impl Held {
    fn of(s: Proc, c: Proc) -> Held {
        Held { server: s.space().pid() + 1, client: c.pid() }
    }
}

// Process `p`'s descriptor `fd`, any word, if it is in range, naming something
// or not; None is E_BADF. What is read of it then is the D's, held.
fn in_range(p: Proc, fd: Word) -> Option[Desc] {
    debug_assert(held(p.space()));
    if fd >= 0 && fd < NDESC { Some(Desc::of(p, fd)) } else { None }
}

// The same, if it names something.
fn opened(p: Proc, fd: Word) -> Option[Desc] {
    match in_range(p, fd) {
        Some(d) => if d.is_open() { Some(d) } else { None },
        None => None,
    }
}

// iocall(fd, op, x, y): whether the caller blocks, as io.
pub fn iocall(p: Proc) -> bool {
    let op = p.get(PCB_A2);
    if op >= 0 || op < IO_FIRST {
        p.set(PCB_A0, E_INVAL);
        return false;
    }
    io(p, op, p.get(PCB_A3), p.get(PCB_A4))
}

// read(fd, buffer, n), write(fd, buffer, n) and iocall: call the server of the
// descriptor in the caller's a1 with the IO_ operation, the handle, and the two
// arguments. The call goes on as ipc::call, from the rewritten saved registers,
// so the caller sees what a call leaves. Whether it blocks.
// The call is made under the caller's D, so a close in another of its threads
// cannot come between: its server would get a call on a handle it was told had
// gone, which it may have given out again.
pub fn io(p: Proc, op: Word, x: Word, y: Word) -> bool {
    let s = p.space();
    lock(s);
    let blocks = match opened(p, p.get(PCB_A1)) {
        Some(d) => {
            p.set(PCB_A5, y);
            p.set(PCB_A4, x);
            p.set(PCB_A3, d.handle());
            p.set(PCB_A2, op);
            p.set(PCB_A1, d.server() - 1);
            ipc::call(p)
        }
        None => {
            p.set(PCB_A0, E_BADF);
            false
        }
    };
    unlock(s);
    blocks
}

// close(fd)
pub fn close(p: Proc) -> Word {
    let s = p.space();
    lock(s);
    let r = closes(p);
    unlock(s);
    r
}

fn closes(p: Proc) -> Word {
    let d = match opened(p, p.get(PCB_A1)) {
        Some(d) => d,
        None => return E_BADF,
    };
    let server = d.server();
    let handle = d.handle();
    d.clear();
    unref(p, server, handle);
    0
}

// dup2(fd, to): to becomes a copy of fd, which a child inherits whatever fd's
// flags; what to held is closed. A reserved `to` is E_BUSY, and stays as it is:
// it is the server's to fill.
pub fn dup2(p: Proc) -> Word {
    let s = p.space();
    lock(s);
    let r = dups(p);
    unlock(s);
    r
}

fn dups(p: Proc) -> Word {
    let old = match opened(p, p.get(PCB_A1)) {
        Some(d) => d,
        None => return E_BADF,
    };
    let to_fd = p.get(PCB_A2);
    let to = match in_range(p, to_fd) {
        Some(d) => d,
        None => return E_BADF,
    };
    if !to.is_open() && !to.is_free() {
        return E_BUSY;
    }
    if to != old {
        let server = to.server(); // what it held
        let handle = to.handle();
        to.set(old.server(), old.handle(), 0);
        named(old.server(), old.handle());
        if server != 0 {
            unref(p, server, handle);
        }
    }
    to_fd
}

// give(pid, handle): put the caller's handle in process pid's lowest free
// descriptor. Pid must be waiting for the caller's reply, so a server gives only
// to a process that asked it for something. Its result is the descriptor, or why
// not, as that of the next two.
pub fn give(p: Proc) -> Word {
    let handle = p.get(PCB_A2);
    if !is_handle(handle) {
        return E_INVAL;
    }
    let pid = p.get(PCB_A1);
    if !is_pid(pid) {
        return E_NOPROC;
    }
    let s = lock_of(Proc::of(pid));
    let r = if is_gone(s) { E_NOPROC } else { gives(p, s, pid, handle) };
    unlock(s);
    r
}

fn gives(p: Proc, s: Proc, pid: Word, handle: Word) -> Word {
    // Tested under its lock, as reserve's and fill's are: a client leaves p's
    // hold only under it. Given before put, which takes the server's P, maybe
    // below c's; the descriptors stay the D's, and are found through `s`, whose
    // D it is: without K, once c's lock is given, c may end and its slot go to
    // a thread of another process (lock_of).
    let c = match lock_client(p, pid) {
        Some(c) => c,
        None => return E_NOPROC,
    };
    c.unlock();
    lock::hold_ticks(kdata::give_hold()); // a kill's window, in tests
    let fd = free(s);
    if fd >= 0 {
        put(p, Desc::of(s, fd), handle);
    }
    fd
}

// Process `s`'s burial has begun (wait.tst, bury). unref tests it under s's P,
// which bury marks it under, so as to tell no burial of a closed handle; give
// and fill, of a client's process, under its D, as follows. Under K
// no client is in one, as a burial follows the end of every thread; but the
// client test is a moment's, and once K goes a client's process may be buried
// after it. A descriptor put then, after desc::ended cleared the table, would
// keep its count forever and go to the record's next tenant. bury marks the
// process gone before desc::ended takes this D, so a D held here either sees
// the mark or comes before that walk, which clears what was put.
fn is_gone(s: Proc) -> bool {
    s.get(PCB_GONE) != 0
}

// reserve(pid): reserve process pid's lowest free descriptor for the caller,
// which holds pid's call, to fill before it answers.
pub fn reserve(p: Proc) -> Word {
    let pid = p.get(PCB_A1);
    if !is_pid(pid) {
        return E_NOPROC;
    }
    let s = lock_of(Proc::of(pid));
    let r = reserves(p, pid);
    unlock(s);
    r
}

fn reserves(p: Proc, pid: Word) -> Word {
    // Held under the lock, as release counts it off under it (ipc.tst).
    let c = match lock_client(p, pid) {
        Some(c) => c,
        None => return E_NOPROC,
    };
    let fd = free(c);
    if fd >= 0 {
        Desc::of(c, fd).reserve(Held::of(p, c));
        c.set(PCB_RESV, c.get(PCB_RESV) + 1);
    }
    c.unlock();
    fd
}

// fill(pid, fd, handle): put the caller's handle in descriptor fd, which it
// reserved for pid's call and still holds. The reservation goes when the call
// ends (release), so once pid's process has ended this is E_NOPROC, and the
// server knows nobody has the handle.
pub fn fill(p: Proc) -> Word {
    let handle = p.get(PCB_A3);
    if !is_handle(handle) {
        return E_INVAL;
    }
    let pid = p.get(PCB_A1);
    if !is_pid(pid) {
        return E_NOPROC;
    }
    let s = lock_of(Proc::of(pid));
    let r = if is_gone(s) { E_NOPROC } else { fills(p, pid, handle) };
    unlock(s);
    r
}

fn fills(p: Proc, pid: Word, handle: Word) -> Word {
    let c = match lock_client(p, pid) {
        Some(c) => c,
        None => return E_NOPROC,
    };
    let fd = p.get(PCB_A2);
    let d = match in_range(c, fd) {
        Some(d) => d,
        None => {
            c.unlock();
            return E_BADF;
        }
    };
    if !d.reserved_for(Held::of(p, c)) {
        c.unlock();
        return E_BADF;
    }
    debug_assert(c.get(PCB_RESV) > 0);
    c.set(PCB_RESV, c.get(PCB_RESV) - 1);
    c.unlock();
    put(p, d, handle); // past P[c], still under D: no release frees d first
    fd
}

fn is_handle(w: Word) -> bool {
    w >= 0 && w < NHANDLE
}

// Process `c`'s lowest free descriptor, or E_MFILE.
fn free(c: Proc) -> Word {
    let mut d = Desc::of(c, 0);
    for fd in 0..NDESC {
        if d.is_free() {
            return fd;
        }
        d = d.next();
    }
    E_MFILE
}

// Server `p`'s `handle` is in descriptor `d` now. Counted under the server's
// lock, as unref counts down: a count leaves 0 only here (dup2 and inherit copy
// a counted descriptor), and reaches 0 only in unref or a dead server's forget,
// so every move to or from 0 of a live server's is made under that lock with
// its flag, one step, as K made them.
fn put(p: Proc, d: Desc, handle: Word) {
    let s = p.space();
    let server = s.pid() + 1;
    d.set(server, handle, 0);
    s.lock();
    count(server, handle, 1);
    // A descriptor names it again: a notice not yet taken is stale.
    s.flag_off(PCB_CLOSED + handle);
    s.unlock();
    names(server, 1);
}

// The call server `s` held for thread `c` has ended (the reply, `s` ending):
// what `s` reserved for it and did not fill is free again. Most calls reserve
// nothing, and PCB_RESV says so without a walk.
// The caller took c's process's D first if there was any (lock_reserved).
pub fn release(s: Proc, c: Proc) {
    if c.get(PCB_RESV) == 0 {
        return;
    }
    debug_assert(held(c.space()));
    c.set(PCB_RESV, 0);
    let k = Held::of(s, c);
    let mut d = Desc::of(c, 0);
    for _ in 0..NDESC {
        if d.reserved_for(k) {
            d.clear();
        }
        d = d.next();
    }
}

// fdflags(fd, flags): FD_NOINHERIT, or 0 for none.
pub fn fdflags(p: Proc) -> Word {
    let s = p.space();
    lock(s);
    let r = sets_flags(p);
    unlock(s);
    r
}

fn sets_flags(p: Proc) -> Word {
    let d = match opened(p, p.get(PCB_A1)) {
        Some(d) => d,
        None => return E_BADF,
    };
    let flags = p.get(PCB_A2);
    if flags != 0 && flags != FD_NOINHERIT {
        return E_INVAL;
    }
    d.set_flags(flags);
    0
}

// A descriptor now names `handle` of server `server` - 1: count it, in the
// server's record (PCB_REFS, PCB_NAMED).
fn named(server: Word, handle: Word) {
    count(server, handle, 1);
    names(server, 1);
}

// Where server `s`'s count of the descriptors naming `handle` is.
fn refs_at(s: Proc, handle: Word) -> Word {
    debug_assert(is_handle(handle));
    s.addr() + PCB_REFS + 3 * handle
}

// Whether any descriptor names `handle` of server `s`, whose lock the caller
// holds: the count leaves and reaches 0 only under it.
pub fn is_named(s: Proc, handle: Word) -> bool {
    debug_assert(s.held());
    load(refs_at(s, handle)) != 0
}

// Add `by` to the descriptors naming `handle` of server `server` - 1; how many
// are left. Each add is one step, as two processes' Ds can move one count at
// once; the old value tells unref whether its was the last.
fn count(server: Word, handle: Word, by: Word) -> Word {
    let n = add(refs_at(Proc::of(server - 1), handle), by) + by;
    debug_assert(n >= 0);
    n
}

// Add `by` to how many descriptors name server `server` - 1 in all, which
// desc::ended's walk reads.
fn names(server: Word, by: Word) {
    add(Proc::of(server - 1).addr() + PCB_NAMED, by);
}

// A descriptor of process `p` naming `handle` of server `server` - 1 is gone. If
// none is left anywhere, tell the server, if it is still there, not being
// buried, and is not `p`, whose own close tells itself nothing (a thread of it
// does), with a NOTE_CLOSED notice. The count drops under the server's
// lock with the flag set, one step, as put's rise and clear are: a drop to 0
// made apart from its flag could come after a give, a close and the notice
// taken, and tell the server again of a handle it has since given out anew.
// The total, PCB_NAMED, drops last, so desc::ended's walk, which stops at 0,
// waits on this D until the notice is made: none reaches the slot's next tenant.
fn unref(p: Proc, server: Word, handle: Word) {
    let s = Proc::of(server - 1);
    s.lock();
    if count(server, handle, -1) == 0 && s != p && s.is_alive() && !is_gone(s) {
        s.flag_on(PCB_CLOSED + handle);
        s.rouse();
    }
    s.unlock();
    names(server, -1);
}

// Process `p` has ended (wait.tst, bury). Its descriptors close, and those
// reserved in it are free (its calls ended with it); and those naming it, which
// no call can reach now, go: a later process with its number never sees calls
// for handles it did not give. The walk stops where PCB_NAMED, which forget
// counts down, is 0, read again at each record: read once, it would miss a dup2
// elsewhere that raised it meanwhile (design 5.6). At 0 none is left anywhere,
// and none can come: a new one is a copy of one (a dup2 in its process, under
// that D, which the walk waits for; inherit, under PROC, which burial holds
// too), or the running server's own (give, fill), and `p` runs no more.
pub fn ended(p: Proc) {
    lock(p);
    let mut d = Desc::of(p, 0);
    for _ in 0..NDESC {
        if !d.is_free() {
            // Most are: clearing one costs a checked build's assert.
            let server = d.server();
            let handle = d.handle();
            d.clear();
            if server != 0 {
                unref(p, server, handle);
            }
        }
        d = d.next();
    }
    unlock(p);
    let it = p.pid() + 1;
    let mut q = Proc::of(0);
    let end = Proc::end();
    while p.get(PCB_NAMED) > 0 && q.addr() < end {
        forget(q, it);
        q = q.next();
    }
    debug_assert(p.get(PCB_NAMED) == 0);
}

// Free each descriptor of record `q` that names server `it` - 1, counting each
// off. A thread's record has none: its space's has them.
fn forget(q: Proc, it: Word) {
    lock(q);
    let mut d = Desc { at: q.addr() + PCB_DESCS };
    for _ in 0..NDESC {
        if d.server() == it {
            let handle = d.handle();
            d.clear();
            count(it, handle, -1);
            names(it, -1);
        }
        d = d.next();
    }
    unlock(q);
}

// Give `child`, a record of all zeros, copies of the descriptors of process
// `parent`: those without FD_NOINHERIT, each at its own number (spawn). Under
// the parent's D, as its other threads may change them; the child's need none:
// spawn holds PROC, so burial's walk (desc::ended), which would otherwise reach the
// child's record, waits until this is done (Desc::may_write).
pub fn inherit(child: Proc, parent: Proc) {
    lock(parent);
    let mut to = Desc { at: child.addr() + PCB_DESCS };
    let mut old = Desc::of(parent, 0);
    for _ in 0..NDESC {
        if old.flags() == 0 && old.server() != 0 {
            to.set(old.server(), old.handle(), 0);
            named(old.server(), old.handle());
        }
        old = old.next();
        to = to.next();
    }
    unlock(parent);
}
