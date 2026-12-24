// The pipe server's way to the kernel, but for the calls that other
// servers make too (tryst/trysrv). A call that answers in a0 alone is
// builtin::sys, in place; receive answers in all six registers, so it goes
// through servers/piped/piped.s. The server catches no signals, so no call
// comes back with E_INTR.

use layout::BRK_QUERY;
use layout::KILL_ANY;
use layout::SIGPIPE;
use layout::SYS_BRK;
use layout::SYS_FILL;
use layout::SYS_KILL;
use layout::SYS_REPLY;
use layout::SYS_RESERVE;

// SYS_RECEIVE: who sent the message (its a0), and its a1 to a5 in the
// five words at `out`.
extern fn pp_receive(out: *mut Word) -> Word;

// The next message: who sent it, and its five words.
pub fn receive(inout words: [Word; 5]) -> Word {
    // SAFETY: pp_receive stores five words from the first of words' five.
    unsafe { pp_receive(builtin::addr_mut(words[0])) }
}

// Answer process `who` with two descriptors.
pub fn reply_with(who: Word, first: Word, second: Word) {
    // SAFETY: names no memory; a process that has gone is the kernel's to
    // refuse.
    unsafe { builtin::sys(SYS_REPLY, who, first, second) };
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

// Reserve a descriptor of process `who`, which waits in a call: the
// descriptor, or a failure. The reply frees what is not filled by then.
pub fn reserve(who: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_RESERVE, who) }
}

// Make process `who`'s reserved descriptor one for `handle`: 0, or a
// failure if the process has ended.
pub fn fill(who: Word, descriptor: Word, handle: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_FILL, who, descriptor, handle) }
}

// Send process `who` SIGPIPE, which ends it unless it ignores or catches
// it.
pub fn broken_pipe(who: Word) {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_KILL, who, KILL_ANY, SIGPIPE) };
}
