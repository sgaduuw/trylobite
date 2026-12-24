// The kernel calls the Tryst servers and init share: the disk, network, IP,
// pipe and console servers and init (tryst/diskd, tryst/netd, tryst/ipd,
// tryst/piped, tryst/consd, tryst/init) name this crate with --crate trysrv
// (tools/server.py). A call comes here once a second one needs it as it is;
// what each makes in a way of its own stays in its sys.tst, as its receive
// does, whose assembly is its own.
//
// Each call answers in a0 alone, so it is builtin::sys, in place. The
// servers catch no signals, so none comes back with E_INTR.
//
// The functions that write to an address here (copy_in, procinfo) trust
// their caller: it must be memory of the server's own that no Tryst value
// is in. Tryst has no `unsafe fn` to say so.

use layout::BRK_QUERY;
use layout::SYS_BRK;
use layout::SYS_COPYIN;
use layout::SYS_COPYOUT;
use layout::SYS_EXIT;
use layout::SYS_GETPID;
use layout::SYS_GIVE;
use layout::SYS_NAME;
use layout::SYS_PHYS;
use layout::SYS_PROC;
use layout::SYS_REGISTER;
use layout::SYS_REPLY;

// Answer process `who`: 0, or a failure if it has gone.
pub fn reply(who: Word, answer: Word) -> Word {
    // SAFETY: names no memory; a process that has gone is the kernel's to
    // refuse.
    unsafe { builtin::sys(SYS_REPLY, who, answer) }
}

// Answer process `who` 0, and two words more.
pub fn reply_with(who: Word, first: Word, second: Word) {
    // SAFETY: as reply's.
    unsafe { builtin::sys(SYS_REPLY, who, 0, first, second) };
}

// Process `who`'s `n` trytes from `src` to `to`, here: 0, or a failure.
pub fn copy_in(who: Word, src: Word, to: Word, n: Word) -> Word {
    // SAFETY: the caller's `to` has room for `n` trytes and holds no Tryst
    // value; the kernel checks the process's side.
    unsafe { builtin::sys(SYS_COPYIN, who, src, to, n) }
}

// The `n` trytes from `src`, here, to process `who`'s `to`: 0, or a
// failure.
pub fn copy_out(who: Word, src: Word, to: Word, n: Word) -> Word {
    // SAFETY: only reads here; the kernel checks the process's side.
    unsafe { builtin::sys(SYS_COPYOUT, who, src, to, n) }
}

// Give process `who` a descriptor for `handle`: the descriptor, or a
// failure.
pub fn give(who: Word, handle: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_GIVE, who, handle) }
}

// The physical address of `at`.
pub fn physical(at: Word) -> Word {
    // SAFETY: only looks the address up.
    unsafe { builtin::sys(SYS_PHYS, at) }
}

// Where the heap starts, with nothing in it yet.
pub fn heap() -> Word {
    // SAFETY: only asks.
    unsafe { builtin::sys(SYS_BRK, BRK_QUERY) }
}

// Make the heap reach `end`: a failure if it is negative.
pub fn grow(end: Word) -> Word {
    // SAFETY: maps pages past the image, where nothing else is; the server
    // never shrinks its heap.
    unsafe { builtin::sys(SYS_BRK, end) }
}

pub fn getpid() -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_GETPID) }
}

// Process `who`'s procinfo record at `out`, a word's address: 0, or a
// failure.
pub fn procinfo(who: Word, out: Word) -> Word {
    // SAFETY: the caller's `out` has room for a record and holds no Tryst
    // value.
    unsafe { builtin::sys(SYS_PROC, who, out) }
}

// This program's name for ps, a string that ends with 0.
pub fn set_name(name: [Tryte]) {
    // SAFETY: the kernel reads up to the 0.
    unsafe { builtin::sys(SYS_NAME, builtin::addr(name[0]) as Word) };
}

// Register as `name`, a string that ends with 0, with `protocol`.
pub fn register_as(name: [Tryte], protocol: Word) -> Word {
    // SAFETY: as set_name's.
    unsafe { builtin::sys(SYS_REGISTER, builtin::addr(name[0]) as Word, protocol) }
}

pub fn exit(code: Word) {
    // SAFETY: does not come back.
    unsafe { builtin::sys(SYS_EXIT, code) };
    loop {}
}
