// The kernel's own messages: kernel/console.s prints and keeps the log.

extern fn kputc(c: Word);
extern fn kputn(n: Word);
extern fn kputs(s: Word);
extern fn kputs_upto(s: [Tryte]) -> Word;

// Print code point `c`.
pub fn putc(c: Word) {
    // SAFETY: kernel/console.s's, under the kernel lock: it writes the
    // console and the log, no Tryst value.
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
    unsafe { kputs_upto(s) };
}

// Print the 0-ended string at address `at`, one of kernel/data.s's.
pub fn puts_at(at: Word) {
    // SAFETY: as putc's.
    unsafe { kputs(at) }
}
