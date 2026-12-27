// The kernel's own messages: kernel/console.s prints and keeps the log, a
// hart's line at a time under C. And the console driver's output (conout),
// printed under C after the hart's line, so that neither lands inside the
// other's line.

use devices;
use layout::E_INVAL;
use layout::E_PERM;
use layout::E_RANGE;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::SRC_CONSOLE;
use mem::page_left;
use mem::user_at;
use proc::Proc;

extern fn kputc(c: Word);
extern fn kputn(n: Word);
extern fn kputs(s: Word);
extern fn kputs_upto(at: Word, n: Word) -> Word;
extern fn kconout(at: Word, n: Word);

// Print code point `c`.
pub fn putc(c: Word) {
    // SAFETY: kernel/console.s's: it writes this hart's line, and the
    // console and the log under C, no Tryst value.
    unsafe { kputc(c) }
}

// Print `n` in decimal.
pub fn putn(n: Word) {
    // SAFETY: as putc's.
    unsafe { kputn(n) }
}

// Print `s`, which must not be empty.
pub fn puts(s: [Tryte]) {
    debug_assert(s.len() > 0);
    // SAFETY: as putc's. It reads no further than the length.
    unsafe { kputs_upto(builtin::addr(s[0]) as Word, s.len()) };
}

// Print the 0-ended string at address `at`, one of kernel/data.s's.
pub fn puts_at(at: Word) {
    // SAFETY: as putc's.
    unsafe { kputs(at) }
}

// puts(address): print a 0-ended string from the caller's memory in one go, so
// preemption cannot split it. The kernel reads it through the direct map, so a
// process cannot make it print kernel memory, or fault inside it; the string
// stops at the end of what the process has mapped. E_RANGE if it has nothing
// there at all.
pub fn user_puts(p: Proc) -> Word {
    let mut at = p.get(PCB_A1);
    let mut text = user_at(p, at);
    if text == 0 {
        return E_RANGE;
    }
    while text != 0 {
        let n = page_left(at);
        // SAFETY: as putc's. It reads the `n` trytes of the caller's page from
        // user_at's address on, at most.
        if unsafe { kputs_upto(text, n) } != 0 {
            return 0;
        }
        at += n; // on into the next page, if mapped
        text = user_at(p, at);
    }
    0
}

// conout(buffer, n): print the caller's n trytes at buffer on the console,
// not in the log. Only the console's driver may: it prints what programs
// write to the console (tryst/consd). Every page is checked before any is
// printed, so a bad buffer prints nothing.
pub fn conout(p: Proc) -> Word {
    if !devices::drives(p, SRC_CONSOLE) {
        return E_PERM;
    }
    let (a, n) = (p.get(PCB_A1), p.get(PCB_A2));
    if n < 0 {
        return E_INVAL;
    }
    // Counted down, not up to `a + n`, which a large n would wrap.
    let mut at = a;
    let mut left = n;
    while left > 0 {
        if user_at(p, at) == 0 {
            return E_RANGE;
        }
        let some = page_left(at).min(left);
        at += some;
        left -= some;
    }
    at = a;
    left = n;
    while left > 0 {
        let some = page_left(at).min(left);
        // SAFETY: kernel/console.s's, under C: `some` (> 0)
        // trytes of the caller's page from user_at's address, which the loop
        // above found.
        unsafe { kconout(user_at(p, at), some) };
        at += some;
        left -= some;
    }
    0
}
