// The IP server's way to the kernel, and the clock.
//
// The calls another server makes just as this one does are tryst/trysrv's
// (copy_in, copy_out, exit, register_as, set_name). A call that answers in
// a0 alone is builtin::sys, in place; one that answers in more registers
// goes through a leaf of servers/ipd/ipd.s, as the network server's
// receive does, and so does the clock, a CSR, which Tryst has no builtin
// to read. The server catches no signals, so no call comes back with
// E_INTR, which the Rust's trysys made again.
//
// Where the Rust's trysys passed fewer words than a call takes, it passed
// 0 for the rest, and so does each call this module makes. The ones the
// server makes through trysrv, and heap.tst's brk, pass only the words
// they name, so the other registers hold whatever was there: harmless,
// since the kernel reads no more of a call's words than it takes.
//
// heap.tst's brk and frame.tst's two descriptor calls are there, in place,
// so that those modules' tests need none of ipd.s.

use frame::Piece;
use layout::ALARM_NOTICE;
use layout::IO_LISTEN;
use layout::NET_FD;
use layout::SYS_ALARM;
use layout::SYS_CALL;
use layout::SYS_FILL;
use layout::SYS_IOCALL;
use layout::SYS_LOOKUP;
use layout::SYS_MONOTONIC;
use layout::SYS_RECEIVE;
use layout::SYS_REPLY;
use layout::SYS_RESERVE;
use layout::SYS_WINDOW;

// SYS_RECEIVE: who sent the message (its a0), and its a1 to a5 in the five
// words at `out`.
extern fn ip_receive(out: *mut Word) -> Word;
// System call `n` with `a` and `b` in a1 and a2 and 0 in a3 to a5: its a0,
// and its a1 and a2 in the two words at `out`.
extern fn ip_sys2(n: Word, a: Word, b: Word, out: *mut Word) -> Word;
// The clock, the time and timeh CSRs, read high, low, high until the high
// word held, so that the two agree: the low word at `out`, the high one
// after it.
extern fn ip_now(out: *mut Word);
// The time CSR alone.
extern fn ip_time() -> Word;
// SYS_THREAD, from ipd.s's ip_thread: start the sender thread at
// ip_tentry, which calls lib.tst's sender with `arg`, on the stack that runs down from `stack`:
// its number, or why not (negative). Unsafe to call: `stack` must be
// word-aligned room that is the thread's alone.
pub extern fn ip_thread(arg: Word, stack: Word) -> Word;

// A message receive gave: who sent it, `who` (FROM_KERNEL for a notice), its
// operation (or the notice's NOTE_) and its words after that.
#[derive(Copy, Clone)]
pub struct Message {
    pub who: Word,
    pub op: Word,
    pub a: [Word; 3],
}

// Wait for a call or a notice.
pub fn receive() -> Message {
    let mut words: [Word; 5] = [0; 5];
    // SAFETY: ip_receive stores five words from the first of words' five.
    let who = unsafe { ip_receive(builtin::addr_mut(words[0])) };
    Message { who: who, op: words[0], a: [words[1], words[2], words[3]] }
}

// Answer the call of `to` with four words: 0, E_NOPROC.
pub fn reply(to: Word, answer: [Word; 4]) -> Word {
    // SAFETY: names no memory; a process that has gone is the kernel's to
    // refuse.
    unsafe { builtin::sys(SYS_REPLY, to, answer[0], answer[1], answer[2], answer[3]) }
}

// Copy the trytes of `to` from `src` in process `pid`, whose call is held:
// 0, E_NOPROC, E_FAULT (an address the process does not have).
pub fn copyin(pid: Word, src: Word, to: Piece) -> Word {
    // A piece is inside a made window or a ring (frame.tst), which no
    // Tryst value is in: room for its trytes, as copy_in needs.
    trysrv::copy_in(pid, src, to.addr(), to.len())
}

// Copy the trytes of `src` to `to` in process `pid`: as copyin.
pub fn copyout(pid: Word, src: Piece, to: Word) -> Word {
    trysrv::copy_out(pid, src.addr(), to, src.len())
}

// Reserve a descriptor of process `pid`'s for a handle to come: the
// descriptor, E_MFILE, E_NOPROC.
pub fn reserve(pid: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_RESERVE, pid, 0, 0, 0, 0) }
}

// Put handle `handle` in process `pid`'s descriptor `fd`, reserved before:
// the descriptor, or why not.
pub fn fill(pid: Word, fd: Word, handle: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_FILL, pid, fd, handle, 0, 0) }
}

// Make block window `k`: 0, E_INVAL, E_NOMEM.
pub fn window(k: Word) -> Word {
    // SAFETY: maps a page that nothing else is at (frame.tst's windows).
    unsafe { builtin::sys(SYS_WINDOW, k, 0, 0, 0, 0) }
}

// A NOTE_ALARM notice when the clock reaches the time whose low and high
// words are `low` and `high` (NO_ALARM, 0 cancels it): 0, E_INVAL.
pub fn alarm(low: Word, high: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_ALARM, low, high, ALARM_NOTICE, 0, 0) }
}

// The process registered as `name`, a string that ends with 0, waiting
// for it as `flags` says (LOOKUP_WAIT), and its protocol: the process or
// why not, and the protocol.
pub fn lookup(name: [Tryte], flags: Word) -> (Word, Word) {
    let mut more: [Word; 2] = [0; 2];
    // SAFETY: the kernel reads the name up to its 0; ip_sys2 stores two
    // words from the first of more's two.
    let found = unsafe {
        ip_sys2(SYS_LOOKUP, builtin::addr(name[0]) as Word, flags, builtin::addr_mut(more[0]))
    };
    (found, more[0])
}

// Call process `to` with operation `op` and no words: its answer, and the
// two words after it.
pub fn call(to: Word, op: Word) -> (Word, Word, Word) {
    let mut more: [Word; 2] = [0; 2];
    // SAFETY: names no memory of the server's but more, whose two words
    // ip_sys2 stores from the first.
    let r = unsafe { ip_sys2(SYS_CALL, to, op, builtin::addr_mut(more[0])) };
    (r, more[0], more[1])
}

// Listen on the network server's descriptor, NET_FD: its frames come as
// notices (lib.tst).
pub fn listen() -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_IOCALL, NET_FD, IO_LISTEN, 0, 0, 0) }
}

// The clock in ticks, its low and high words (TIMEH_TICKS).
pub fn now() -> (Word, Word) {
    let mut t: [Word; 2] = [0; 2];
    // SAFETY: ip_now stores two words from the first of t's two.
    unsafe { ip_now(builtin::addr_mut(t[0])) };
    (t[0], t[1])
}

// The clock's low word alone, as the assembly server read it for a round
// trip or a first sequence number.
pub fn time() -> Word {
    // SAFETY: reads a CSR and touches no memory.
    unsafe { ip_time() }
}

// Whole seconds of real time since the machine started.
pub fn uptime() -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_MONOTONIC, 0, 0, 0, 0, 0) }
}

// The time `ticks` from now (0 <= ticks), its low and high words: a low
// word that passes the largest word wraps, as the machine's add does, and
// carries into the high (the assembly server's ip_later). With `ticks` not
// negative, the sum wrapped exactly when it came out below the low word
// it started from.
pub fn later(ticks: Word) -> (Word, Word) {
    let (low, high) = now();
    let at = low.wrapping_add(ticks);
    if at < low { (at, high + 1) } else { (at, high) }
}
