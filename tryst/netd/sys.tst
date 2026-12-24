// The network server's way to the kernel and to the device's registers.
//
// The calls that another server makes just as this one does are in
// tryst/trysrv. A call that answers in a0 alone is builtin::sys, in place;
// receive answers in all six registers, so it goes through
// servers/netd/netd.s. The server catches no signals, so no call
// comes back with E_INTR.

use layout::PAGE;
use layout::SRC_NET;
use layout::SYS_ARM;
use layout::SYS_DRIVE;
use layout::SYS_NOTIFY;
use layout::SYS_REPLY;
use layout::SYS_WINDOW;
use layout::V_DEVICE;

// SYS_RECEIVE: who sent the message (its a0), and its a1 to a5 in the
// five words at `out`.
extern fn nt_receive(out: *mut Word) -> Word;

// A command's store and a status's load, with their fences.
extern fn nt_command(register: *mut Word, value: Word);
extern fn nt_status(register: *const Word) -> Word;

// The centre of the device's page of registers, where SYS_DRIVE maps it.
const REGS: Word = V_DEVICE + PAGE * (SRC_NET - 1);

// The register at `at` from REGS (NET_, include/layout.s).
pub fn register(at: Word) -> Word {
    // SAFETY: lib.tst drives the device before it reads one, so the page is
    // mapped, and each NET_ offset is a word's in it. The compiler
    // makes each store through a pointer, and each load whose result is
    // used, in order; a register read only for what the read does would
    // need more.
    unsafe { *((REGS + at) as *const Word) }
}

pub fn set_register(at: Word, value: Word) {
    // SAFETY: as register's. What the device writes is up to NET_RX_ADDR
    // and NET_RX_SIZE, which name window 1, where no Tryst value is, and
    // nothing else (lib.tst).
    unsafe { *((REGS + at) as *mut Word) = value; }
}

// Give the device a command, in the register at `at`: it finds in RAM all
// that was stored there before. A command goes no other way.
pub fn command(at: Word, value: Word) {
    // SAFETY: as set_register's.
    unsafe { nt_command((REGS + at) as *mut Word, value); }
}

// The status register at `at`. Of a command that is done, what the device
// wrote is in RAM for any load after this, and what it read may be written
// over. A status is read no other way.
pub fn status(at: Word) -> Word {
    // SAFETY: as register's.
    unsafe { nt_status((REGS + at) as *const Word) }
}

// The next message: who sent it, and its five words.
pub fn receive(inout words: [Word; 5]) -> Word {
    // SAFETY: nt_receive stores five words from the first of words' five.
    unsafe { nt_receive(builtin::addr_mut(words[0])) }
}

// Answer process `who` 0, and two words more.
pub fn reply_with(who: Word, first: Word, second: Word) {
    // SAFETY: names no memory; a process that has gone is the kernel's to
    // refuse.
    unsafe { builtin::sys(SYS_REPLY, who, 0, first, second) };
}

// Send process `who` a NOTE_SIGNAL notice.
pub fn notify(who: Word) {
    // SAFETY: as reply_with's.
    unsafe { builtin::sys(SYS_NOTIFY, who) };
}

// Drive the device: its registers at REGS, its interrupts as notices.
pub fn drive() -> Word {
    // SAFETY: maps the device's page, which nothing else is at.
    unsafe { builtin::sys(SYS_DRIVE, SRC_NET) }
}

// Let the device interrupt once.
pub fn arm() {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_ARM, SRC_NET) };
}

// Make block window `k`, at V_BLOCK + PAGE * k.
pub fn window(k: Word) -> Word {
    // SAFETY: maps a page that nothing else is at.
    unsafe { builtin::sys(SYS_WINDOW, k) }
}
