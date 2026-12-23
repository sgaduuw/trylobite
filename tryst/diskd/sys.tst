// The disk server's way to the kernel and to the disk's registers.
//
// A call that answers in a0 alone is builtin::sys, in place; receive
// answers in all six registers, so it goes through servers/diskd/diskd.s.
// The server catches no signals, so no call comes back with E_INTR.

use layout::PAGE;
use layout::SRC_DISK;
use layout::SYS_ARM;
use layout::SYS_COPYIN;
use layout::SYS_COPYOUT;
use layout::SYS_DRIVE;
use layout::SYS_EXIT;
use layout::SYS_GETPID;
use layout::SYS_GIVE;
use layout::SYS_NAME;
use layout::SYS_PHYS;
use layout::SYS_PROC;
use layout::SYS_RECEIVE;
use layout::SYS_REGISTER;
use layout::SYS_REPLY;
use layout::SYS_WINDOW;
use layout::V_DEVICE;

// SYS_RECEIVE: who sent the message (its a0), and its a1 to a5 in the
// five words at `out`.
extern fn dk_receive(out: *mut Word) -> Word;

// A command's store and a status's load, with their fences.
extern fn dk_command(register: *mut Word, value: Word);
extern fn dk_status(register: *const Word) -> Word;

// The centre of the disk's page of registers, where SYS_DRIVE maps it.
const REGS: Word = V_DEVICE + PAGE * (SRC_DISK - 1);

// The register at `at` from REGS (DISK_, include/layout.s).
pub fn register(at: Word) -> Word {
    // SAFETY: lib.tst drives the disk before it reads one, so the page is
    // mapped, and each DISK_ offset is a word's in it. The compiler
    // makes each store through a pointer, and each load whose result is
    // used, in order; a register read only for what the read does would
    // need more.
    unsafe { *((REGS + at) as *const Word) }
}

pub fn set_register(at: Word, value: Word) {
    // SAFETY: as register's. What the disk moves is up to DISK_LIST, which
    // names the server's own window and nothing else (lib.tst).
    unsafe { *((REGS + at) as *mut Word) = value; }
}

// Give the device a command, in the register at `at`: it finds in RAM all
// that was stored there before. A command goes no other way.
pub fn command(at: Word, value: Word) {
    // SAFETY: as set_register's.
    unsafe { dk_command((REGS + at) as *mut Word, value); }
}

// The status register at `at`. Of a command that is done, what the device
// wrote is in RAM for any load after this, and what it read may be written
// over. A status is read no other way.
pub fn status(at: Word) -> Word {
    // SAFETY: as register's.
    unsafe { dk_status((REGS + at) as *const Word) }
}

// The next message: who sent it, and its five words.
pub fn receive(inout words: [Word; 5]) -> Word {
    // SAFETY: dk_receive stores five words from the first of words' five.
    unsafe { dk_receive(builtin::addr_mut(words[0])) }
}

pub fn reply(who: Word, answer: Word) {
    // SAFETY: names no memory; a process that has gone is the kernel's to
    // refuse.
    unsafe { builtin::sys(SYS_REPLY, who, answer) };
}

// Drive the disk: its registers at REGS, its interrupts as notices.
pub fn drive() -> Word {
    // SAFETY: maps the device's page, which nothing else is at.
    unsafe { builtin::sys(SYS_DRIVE, SRC_DISK) }
}

// Let the disk interrupt once.
pub fn arm() {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_ARM, SRC_DISK) };
}

// Make block window 0, at V_BLOCK.
pub fn window() -> Word {
    // SAFETY: maps a page that nothing else is at.
    unsafe { builtin::sys(SYS_WINDOW, 0) }
}

// Process `who`'s `n` trytes from `src` to `to`, here: 0, or a failure.
pub fn copy_in(who: Word, src: Word, to: Word, n: Word) -> Word {
    // SAFETY: lib.tst's `to` and `n` are window 0, the whole of it, which
    // no Tryst value is in; the kernel checks the caller's side.
    unsafe { builtin::sys(SYS_COPYIN, who, src, to, n) }
}

// The `n` trytes from `src`, here, to process `who`'s `to`.
pub fn copy_out(who: Word, src: Word, to: Word, n: Word) -> Word {
    // SAFETY: only reads here; the kernel checks the caller's side.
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

pub fn getpid() -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_GETPID) }
}

// Process `who`'s procinfo record at `out`: 0, or a failure.
pub fn procinfo(who: Word, out: Word) -> Word {
    // SAFETY: lib.tst's `out` is the centre of window 0's middle word,
    // and the record is well under half a page.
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
