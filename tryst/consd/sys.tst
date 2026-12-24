// The console server's way to the kernel and to the console's registers.
//
// The calls that another server makes just as this one does are in
// tryst/trysrv. A call that answers in a0 alone is builtin::sys, in place;
// receive answers in all six registers, so it goes through
// servers/consd/consd.s. The server catches no signals, so no call comes
// back with E_INTR.

use layout::CONSOLE_IN;
use layout::PAGE;
use layout::PI_SIGIGN;
use layout::PI_SIGMASK;
use layout::SIGTTIN;
use layout::SRC_CONSOLE;
use layout::SYS_ARM;
use layout::SYS_DRIVE;
use layout::SYS_GETPGRP;
use layout::SYS_KILL;
use layout::SYS_KILLPG;
use layout::SYS_ORPHANED;
use layout::V_DEVICE;

// SYS_RECEIVE: who sent the message (its a0), and its a1 to a5 in the
// five words at `out`.
extern fn cn_receive(out: *mut Word) -> Word;

// The centre of the console's page of registers, where SYS_DRIVE maps it,
// and from there the output, and the terminal's rows and columns (detrytus
// docs/platform.md).
const REGS: Word = V_DEVICE + PAGE * (SRC_CONSOLE - 1);
const OUT: Word = 0;
pub const ROWS: Word = 6;
pub const COLUMNS: Word = 9;

// The register at `at` from REGS.
pub fn register(at: Word) -> Word {
    // SAFETY: lib.tst drives the console before it reads one, so the page
    // is mapped, and each offset is a word's in it.
    unsafe { *((REGS + at) as *const Word) }
}

// The next code point typed, taken from the console, or a negative number.
// The compiler would drop the load if its result were not used, and the
// code point would stay.
pub fn next_typed() -> Word {
    register(CONSOLE_IN)
}

pub fn output() -> *mut Word {
    (REGS + OUT) as *mut Word
}

// Print the `n` trytes at `at`, one at least, on `output`.
pub fn print(output: *mut Word, at: Word, n: Word) {
    let end = at + n;
    let mut next = at;
    loop {
        // SAFETY: `at` is the server's own buffer (lib.tst), with `n` trytes
        // that copy_in put there; the register is mapped, as register's.
        unsafe { *output = *(next as *const Tryte) as Word; }
        next += 1;
        if next == end {
            return;
        }
    }
}

// Put `code` in the tryte at `at`.
pub fn put(at: Word, code: Word) {
    // SAFETY: `at` is in the server's own buffer (lib.tst).
    unsafe { *(at as *mut Tryte) = code as Tryte; }
}

// Whether the procinfo record at `record` says that a SIGTTIN would do
// nothing: its process ignores it, or its thread blocks it.
pub fn ignores_ttin(record: Word) -> bool {
    // SAFETY: `record` is a word's address, and has a record there
    // (lib.tst).
    let ignored = unsafe { *((record + PI_SIGIGN) as *const Word) };
    let blocked = unsafe { *((record + PI_SIGMASK) as *const Word) };
    let ttin = builtin::bsh(1, SIGTTIN); // a signal's bit is 2^signal
    builtin::band(ignored, ttin) != 0 || builtin::band(blocked, ttin) != 0
}

// The next message: who sent it, and its five words.
pub fn receive(inout words: [Word; 5]) -> Word {
    // SAFETY: cn_receive stores five words from the first of words' five.
    unsafe { cn_receive(builtin::addr_mut(words[0])) }
}

// Drive the console: its registers at REGS, its interrupts as notices.
pub fn drive() -> Word {
    // SAFETY: maps the console's page, which nothing else is at.
    unsafe { builtin::sys(SYS_DRIVE, SRC_CONSOLE) }
}

// Let the console interrupt once.
pub fn arm() {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_ARM, SRC_CONSOLE) };
}

// Process `who`'s group, or a failure if it has gone.
pub fn group_of(who: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_GETPGRP, who) }
}

// Whether nobody is left to continue `group`: 0 if somebody is, 1, or a
// failure if it is empty.
pub fn orphaned(group: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_ORPHANED, group) }
}

// Send process `who` `signal` as process `namer` might: what came of it
// (KILL_), or a failure.
pub fn kill(who: Word, namer: Word, signal: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_KILL, who, namer, signal) }
}

// The same to each process of `group`.
pub fn kill_group(group: Word, namer: Word, signal: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_KILLPG, group, namer, signal) }
}
