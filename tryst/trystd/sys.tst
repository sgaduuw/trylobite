// The kernel's calls, over lib/tryst-sys.s, and the strings it leaves in
// a program's memory. Private to trystd, so that a program's own
// safe code names no address but the argv it hands to env::args.

// System call `n` with `a` to `e` in a1 to a5, made again after a caught
// signal's E_INTR: its a0. Unsafe to call: an address among them must be
// one the call may read or write.
pub extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

// The same with `a` to `c` in a1 to a3, for a call that answers in more
// than a0: its a1 and a2 are left in the two words at `at`, which must be
// ones it may write (lib/tryst-sys2.s).
pub extern fn tst_sys2(n: Word, a: Word, b: Word, c: Word, at: Word) -> Word;

// How many trytes the string at `at` has before its 0. For trystd's own
// callers, each of which says why there is a string there.
pub fn length(at: Word) -> Word {
    let mut n = 0;
    // SAFETY: the callers' promise above: no further than the 0.
    while unsafe { *((at + n) as *const Tryte) } as Word != 0 {
        n += 1;
    }
    n
}
