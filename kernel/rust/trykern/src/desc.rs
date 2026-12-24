//! Descriptors: a table in each process's record, turning read and write
//! on a number into calls to the server behind it. The kernel keeps only
//! the routing: which server, and the handle that server gave out. Only
//! the server puts a descriptor into a table (give), so a handle cannot be
//! forged; and since SYS_CALL refuses the IO_ operations, a server that
//! gets one knows the kernel brought it from a descriptor it gave. The
//! kernel tells the server when the last descriptor naming a handle goes,
//! so the server never has to know who holds its handles.
//!
//! A server may also reserve a descriptor before the work it names, and
//! fill it last (reserve, fill): a call whose work can fail, or cannot be
//! undone, learns that the caller has no descriptor free before it
//! starts, and hands it over only once it is done. A reserved descriptor
//! names nothing, so nothing else can take, copy or overwrite it, and it
//! is free again when the held call ends unfilled (release).
//!
//! A descriptor is DESC trytes of the record from PCB_DESCS, three words:
//! the server plus 1, the handle, and its flags. Open, the server word is
//! not 0. Free, the server and handle words are both 0. Reserved, the
//! server word is 0, the handle word the reserving server plus 1 and the
//! flags word the client thread whose call it holds: the server word stays
//! 0, so every test for an open descriptor passes over it. Only the Desc
//! methods below know this.

use crate::ipc;
use crate::layout::*;
use crate::proc::Proc;
use crate::word::{Word, load, load_at, load_small_at, store_at};

/// A descriptor, by address.
#[derive(Clone, Copy, PartialEq, Eq)]
struct Desc(*mut u8);

impl Desc {
    /// Process `p`'s descriptor `fd`, which must be in range: for a
    /// thread, its process's, as threads share them.
    fn of(p: Proc, fd: Word) -> Desc {
        Desc(p.space().at(PCB_DESCS + (fd as i32 * DESC as i32) as Word)) // 32-bit: no helper call
    }

    fn all(p: Proc) -> Descs {
        let at = Desc::of(p, 0).0;
        Descs { at, end: at.wrapping_offset((NDESC * DESC) as isize) }
    }

    /// The server plus 1, or 0 when it names nothing.
    fn server(self) -> Word {
        load(self.0)
    }

    fn handle(self) -> Word {
        load_at(self.0, 3)
    }

    fn flags(self) -> Word {
        load_at(self.0, 6)
    }

    fn set(self, server: Word, handle: Word) {
        store_at(self.0, 0, server);
        store_at(self.0, 3, handle);
    }

    fn set_flags(self, flags: Word) {
        store_at(self.0, 6, flags);
    }

    // Every word of a descriptor is small (a process number plus 1, a
    // handle below NHANDLE, a flag or a thread number), so the tests
    // below read each as an i32 (word.rs, load_small_at).

    /// It names a server's handle.
    fn is_open(self) -> bool {
        load_small_at(self.0, 0) != 0
    }

    /// It names nothing and nobody has reserved it.
    fn is_free(self) -> bool {
        load_small_at(self.0, 0) == 0 && load_small_at(self.0, 3) == 0
    }

    /// Reserve it for the held call `k`.
    fn reserve(self, k: Held) {
        self.set(0, k.server as Word);
        self.set_flags(k.client as Word);
    }

    /// Whether it is reserved for the held call `k`.
    fn reserved_for(self, k: Held) -> bool {
        load_small_at(self.0, 0) == 0
            && load_small_at(self.0, 3) == k.server
            && load_small_at(self.0, 6) == k.client
    }

    /// Make it free.
    fn clear(self) {
        self.set(0, 0);
        self.set_flags(0);
    }
}

/// A process's descriptors in order (Desc::all): stepping a pointer and
/// inlined, as proc::Table is and for its reason. A range mapped to
/// descriptors was two calls for each.
struct Descs {
    at: *mut u8,
    end: *mut u8,
}

impl Iterator for Descs {
    type Item = Desc;

    #[inline(always)]
    fn next(&mut self) -> Option<Desc> {
        if self.at >= self.end {
            return None;
        }
        let d = Desc(self.at);
        self.at = self.at.wrapping_offset(DESC as isize);
        Some(d)
    }
}

/// A call a server holds, as a reservation names it: the server's
/// process plus 1 and the client thread. Worked out once per call, as
/// Proc::pid divides. The call is held by the thread that received it,
/// but what it gives belongs to its process: a thread's end does not
/// clear descriptors (thread::bury), a process's does (rk_desc_ended).
#[derive(Clone, Copy)]
struct Held {
    server: i32,
    client: i32,
}

impl Held {
    fn of(s: Proc, c: Proc) -> Held {
        Held { server: s.space().pid() as i32 + 1, client: c.pid() as i32 }
    }
}

/// Process `p`'s descriptor `fd` if it names something; else E_BADF.
fn desc_of(p: Proc, fd: Word) -> Result<Desc, Word> {
    desc_of_any(p, fd).and_then(|d| if d.is_open() { Ok(d) } else { Err(E_BADF) })
}

/// The same for any descriptor in range, naming something or not.
fn desc_of_any(p: Proc, fd: Word) -> Result<Desc, Word> {
    if (0..NDESC).contains(&fd) {
        Ok(Desc::of(p, fd))
    } else {
        Err(E_BADF)
    }
}

/// Resume the caller with `r` as its result (ipc::RESUME).
fn done(p: Proc, r: Word) -> i32 {
    p.set(PCB_A0, r);
    ipc::RESUME
}

/// read(fd, buffer, n), write(fd, buffer, n) and iocall(fd, op, x, y):
/// call fd's server with the IO_ operation, the handle, and the two
/// arguments. The call goes on as ipc::call, from the rewritten saved
/// registers, so the caller sees what a call leaves: 1, it sleeps.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_read(p: *mut u8) -> i32 {
    let p = Proc(p);
    io(p, IO_READ, p.get(PCB_A2), p.get(PCB_A3))
}

#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_write(p: *mut u8) -> i32 {
    let p = Proc(p);
    io(p, IO_WRITE, p.get(PCB_A2), p.get(PCB_A3))
}

#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_iocall(p: *mut u8) -> i32 {
    let p = Proc(p);
    let op = p.get(PCB_A2);
    if op >= 0 || op < IO_FIRST {
        return done(p, E_INVAL);
    }
    io(p, op, p.get(PCB_A3), p.get(PCB_A4))
}

fn io(p: Proc, op: Word, x: Word, y: Word) -> i32 {
    let d = match desc_of(p, p.get(PCB_A1)) {
        Ok(d) => d,
        Err(e) => return done(p, e),
    };
    p.set(PCB_A5, y);
    p.set(PCB_A4, x);
    p.set(PCB_A3, d.handle());
    p.set(PCB_A2, op);
    p.set(PCB_A1, d.server() - 1);
    ipc::call(p)
}

/// close(fd)
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_close(p: *mut u8) {
    let p = Proc(p);
    let r = match desc_of(p, p.get(PCB_A1)) {
        Ok(d) => {
            let (server, handle) = (d.server(), d.handle());
            d.clear();
            unref(p, server, handle);
            0
        }
        Err(e) => e,
    };
    p.set(PCB_A0, r);
}

/// dup2(fd, to): to becomes a copy of fd, which a child inherits whatever
/// fd's flags; what to held is closed. A reserved `to` is E_BUSY, and
/// stays as it is: it is the server's to fill.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_dup2(p: *mut u8) {
    let p = Proc(p);
    let r = dup2(p);
    p.set(PCB_A0, r);
}

fn dup2(p: Proc) -> Word {
    let from = match desc_of(p, p.get(PCB_A1)) {
        Ok(d) => d,
        Err(e) => return e,
    };
    let to_fd = p.get(PCB_A2);
    let to = match desc_of_any(p, to_fd) {
        Ok(d) => d,
        Err(e) => return e,
    };
    if !to.is_open() && !to.is_free() {
        return E_BUSY;
    }
    if to != from {
        let (server, handle) = (to.server(), to.handle()); // what it held
        to.set(from.server(), from.handle());
        to.set_flags(0);
        named(from.server(), from.handle());
        if server != 0 {
            unref(p, server, handle);
        }
    }
    to_fd
}

/// give(pid, handle): put the caller's handle in process pid's lowest free
/// descriptor. Pid must be waiting for the caller's reply, so a server
/// gives only to a process that asked it for something.
pub fn sys_give(p: Proc) -> i32 {
    hand(p, GIVE)
}

/// reserve(pid): reserve process pid's lowest free descriptor for the
/// caller, which holds pid's call, to fill before it answers.
pub fn sys_reserve(p: Proc) -> i32 {
    hand(p, RESERVE)
}

/// fill(pid, fd, handle): put the caller's handle in descriptor fd, which
/// it reserved for pid's call and still holds. The reservation goes when
/// the call ends (release), so once pid's process has ended this is
/// E_NOPROC, and the server knows nobody has the handle.
pub fn sys_fill(p: Proc) -> i32 {
    hand(p, FILL)
}

/// What `hand` does: give is reserve, then fill, on the one path.
const GIVE: i32 = 0;
const RESERVE: i32 = 1;
const FILL: i32 = 2;

/// give, reserve or fill, as `what` says, from the caller's saved
/// registers: its result is the descriptor, or why not.
#[inline(never)]
fn hand(p: Proc, what: i32) -> i32 {
    let r = handed(p, what);
    p.set(PCB_A0, r);
    ipc::RESUME
}

#[inline(always)]
fn handed(p: Proc, what: i32) -> Word {
    let handle = p.get(if what == FILL { PCB_A3 } else { PCB_A2 });
    if what != RESERVE && !(0..NHANDLE).contains(&handle) {
        return E_INVAL;
    }
    let Some(c) = ipc::client_of(p, p.get(PCB_A1)) else {
        return E_NOPROC;
    };
    let k = Held::of(p, c);
    let resv = load_small_at(c.0, PCB_RESV);
    let fd = if what == FILL {
        let fd = p.get(PCB_A2);
        if !(0..NDESC).contains(&fd) || !Desc::of(c, fd).reserved_for(k) {
            return E_BADF;
        }
        c.set(PCB_RESV, (resv - 1) as Word);
        fd
    } else {
        let Some(fd) = (0..NDESC).find(|&fd| Desc::of(c, fd).is_free()) else {
            return E_MFILE;
        };
        Desc::of(c, fd).reserve(k);
        if what == RESERVE {
            c.set(PCB_RESV, (resv + 1) as Word);
            return fd;
        }
        fd
    };
    let d = Desc::of(c, fd);
    d.set(k.server as Word, handle);
    d.set_flags(0);
    named(k.server as Word, handle);
    // A descriptor names it again: a notice not yet taken is stale.
    p.space().flag_off(PCB_CLOSED + handle); // where the notice would go
    fd
}

/// The call server `s` held for thread `c` has ended (the reply, `s`
/// ending): what `s` reserved for it and did not fill is free again. Most
/// calls reserve nothing, and PCB_RESV says so without a walk.
#[inline(always)]
pub fn release(s: Proc, c: Proc) {
    if load_small_at(c.0, PCB_RESV) != 0 {
        release_all(s, c);
    }
}

#[inline(never)]
fn release_all(s: Proc, c: Proc) {
    c.set(PCB_RESV, 0);
    let k = Held::of(s, c);
    for d in Desc::all(c) {
        if d.reserved_for(k) {
            d.clear();
        }
    }
}

/// fdflags(fd, flags): FD_NOINHERIT, or 0 for none.
#[unsafe(no_mangle)]
pub extern "C" fn rk_sys_fdflags(p: *mut u8) {
    let p = Proc(p);
    let r = match desc_of(p, p.get(PCB_A1)) {
        Err(e) => e,
        Ok(d) => {
            let flags = p.get(PCB_A2);
            if flags == 0 || flags == FD_NOINHERIT {
                d.set_flags(flags);
                0
            } else {
                E_INVAL
            }
        }
    };
    p.set(PCB_A0, r);
}

/// A descriptor now names `handle` of server `server` - 1: count it,
/// in the server's record (PCB_REFS, PCB_NAMED).
fn named(server: Word, handle: Word) {
    count(server, handle, 1);
}

/// Add `by` to the descriptors naming `handle` of server `server` - 1;
/// how many are left.
fn count(server: Word, handle: Word, by: Word) -> Word {
    let s = Proc::of(server - 1);
    let n = s.get(PCB_REFS + 3 * handle) + by;
    s.set(PCB_REFS + 3 * handle, n);
    s.set(PCB_NAMED, s.get(PCB_NAMED) + by);
    n
}

/// A descriptor of process `p` naming `handle` of server `server` - 1
/// is gone. If none is left anywhere, tell the server, if it is still
/// there and is not `p` ending itself, with a NOTE_CLOSED notice.
fn unref(p: Proc, server: Word, handle: Word) {
    if count(server, handle, -1) > 0 {
        return; // still named
    }
    let Some(s) = Proc::alive(server - 1).filter(|&s| s != p) else {
        return;
    };
    s.flag_on(PCB_CLOSED + handle);
    s.rouse();
}

/// Process `pid`, record `p`, has ended (bury, through desc_ended). Its
/// descriptors close, and those reserved in it are free (its calls ended
/// with it); and those naming it, which no call can reach now, go: a
/// later process with its number never sees calls for handles it did not
/// give. PCB_NAMED says how many those are, so the search stops at the
/// last: it must count every one, or some would stay.
#[unsafe(no_mangle)]
pub extern "C" fn rk_desc_ended(p: *mut u8, pid: i32) {
    let p = Proc(p);
    for d in Desc::all(p) {
        let (server, handle) = (d.server(), d.handle());
        d.clear(); // reserved ones too: its calls ended with it
        if server != 0 {
            unref(p, server, handle);
        }
    }
    let mut left = p.get(PCB_NAMED);
    if left == 0 {
        return; // nothing names it: no need to look
    }
    let it = pid as Word + 1;
    for q in Proc::table() {
        for d in Desc::all(q) {
            if d.server() == it {
                d.set(0, 0);
                left -= 1;
                if left == 0 {
                    return;
                }
            }
        }
    }
}

/// Give `child`, a record of all zeros, copies of the descriptors of
/// process `parent` if it has one: those without FD_NOINHERIT, each at
/// its own number (spawn, through desc_inherit).
#[unsafe(no_mangle)]
pub extern "C" fn rk_desc_inherit(child: *mut u8, parent: i32) {
    if parent < 0 {
        return;
    }
    let child = Proc(child);
    let parent = Proc::of(parent as Word);
    for fd in 0..NDESC {
        let from = Desc::of(parent, fd);
        if from.flags() == 0 && from.server() != 0 {
            Desc::of(child, fd).set(from.server(), from.handle());
            named(from.server(), from.handle());
        }
    }
}
