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

use ipc;
use ipc::client_of;
use ipc::lock_client;
use layout::DESC;
use layout::E_BADF;
use layout::E_BUSY;
use layout::E_INVAL;
use layout::E_MFILE;
use layout::E_NOPROC;
use layout::FD_NOINHERIT;
use layout::IO_FIRST;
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
use layout::PCB_NAMED;
use layout::PCB_REFS;
use layout::PCB_RESV;
use proc::Proc;
use word::load;
use word::store;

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

    fn set(self, server: Word, handle: Word, flags: Word) {
        store(self.at, server);
        store(self.at + 3, handle);
        store(self.at + 6, flags);
    }

    fn set_flags(self, flags: Word) {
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
// or not; None is E_BADF.
fn in_range(p: Proc, fd: Word) -> Option[Desc] {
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
pub fn io(p: Proc, op: Word, x: Word, y: Word) -> bool {
    match opened(p, p.get(PCB_A1)) {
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
    }
}

// close(fd)
pub fn close(p: Proc) -> Word {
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
    let c = match client_of(p, p.get(PCB_A1)) {
        Some(c) => c,
        None => return E_NOPROC,
    };
    let fd = free(c);
    if fd >= 0 {
        put(p, Desc::of(c, fd), handle);
    }
    fd
}

// reserve(pid): reserve process pid's lowest free descriptor for the caller,
// which holds pid's call, to fill before it answers.
pub fn reserve(p: Proc) -> Word {
    // Held under the lock, as release counts it off under it (ipc.tst).
    let c = match lock_client(p, p.get(PCB_A1)) {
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
    let c = match lock_client(p, p.get(PCB_A1)) {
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
    put(p, d, handle); // ponytail: past the lock, so a release may free d first: D's, B5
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

// Server `p`'s `handle` is in descriptor `d` now.
fn put(p: Proc, d: Desc, handle: Word) {
    let s = p.space();
    d.set(s.pid() + 1, handle, 0);
    named(s.pid() + 1, handle);
    // A descriptor names it again: a notice not yet taken is stale.
    s.lock();
    s.flag_off(PCB_CLOSED + handle);
    s.unlock();
}

// The call server `s` held for thread `c` has ended (the reply, `s` ending):
// what `s` reserved for it and did not fill is free again. Most calls reserve
// nothing, and PCB_RESV says so without a walk.
pub fn release(s: Proc, c: Proc) {
    if c.get(PCB_RESV) == 0 {
        return;
    }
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
}

// Add `by` to the descriptors naming `handle` of server `server` - 1; how many
// are left.
fn count(server: Word, handle: Word, by: Word) -> Word {
    debug_assert(is_handle(handle));
    let s = Proc::of(server - 1);
    let n = s.get(PCB_REFS + 3 * handle) + by;
    debug_assert(n >= 0);
    s.set(PCB_REFS + 3 * handle, n);
    s.set(PCB_NAMED, s.get(PCB_NAMED) + by);
    n
}

// A descriptor of process `p` naming `handle` of server `server` - 1 is gone. If
// none is left anywhere, tell the server, if it is still there and is not `p`
// ending itself, with a NOTE_CLOSED notice.
fn unref(p: Proc, server: Word, handle: Word) {
    if count(server, handle, -1) > 0 {
        return; // still named
    }
    let s = Proc::of(server - 1);
    if s != p && s.is_alive() {
        s.lock();
        s.flag_on(PCB_CLOSED + handle);
        s.rouse();
        s.unlock();
    }
}

// Process `p` has ended (wait.tst, bury). Its descriptors close, and those
// reserved in it are free (its calls ended with it); and those naming it, which
// no call can reach now, go: a later process with its number never sees calls
// for handles it did not give. PCB_NAMED says how many those are, so the search
// stops at the last: it must count every one, or some would stay.
pub fn ended(p: Proc) {
    let mut d = Desc::of(p, 0);
    for _ in 0..NDESC {
        let server = d.server();
        let handle = d.handle();
        d.clear();
        if server != 0 {
            unref(p, server, handle);
        }
        d = d.next();
    }
    let mut left = p.get(PCB_NAMED);
    let it = p.pid() + 1;
    let mut q = Proc::of(0);
    let end = Proc::end();
    while left > 0 && q.addr() < end {
        left -= forget(q, it);
        q = q.next();
    }
    debug_assert(left == 0);
}

// Free each descriptor of record `q` that names server `it` - 1; how many. A
// thread's record has none: its space's has them.
fn forget(q: Proc, it: Word) -> Word {
    let mut n = 0;
    let mut d = Desc { at: q.addr() + PCB_DESCS };
    for _ in 0..NDESC {
        if d.server() == it {
            d.clear();
            n += 1;
        }
        d = d.next();
    }
    n
}

// Give `child`, a record of all zeros, copies of the descriptors of process
// `parent`: those without FD_NOINHERIT, each at its own number (spawn).
pub fn inherit(child: Proc, parent: Proc) {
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
}
