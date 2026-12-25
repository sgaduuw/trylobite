// The kernel's calls, over lib/tryst-sys.s, and the strings it leaves in
// a program's memory. Private to trystd, so that a program's own
// safe code names no address but the argv it hands to env::args.

use layout::E_NOPROC;
use layout::LOOKUP_NOW;
use layout::SYS_LOOKUP;

// System call `n` with `a` to `e` in a1 to a5, made again after a caught
// signal's E_INTR: its a0. Unsafe to call: an address among them must be
// one the call may read or write.
pub extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

// The same with `a` to `c` in a1 to a3, for a call that answers in more
// than a0: its a1 to a3 are left in the three words at `at`, which must be
// ones it may write (lib/tryst-sys2.s).
pub extern fn tst_sys2(n: Word, a: Word, b: Word, c: Word, at: Word) -> Word;

// The process number of the server registered as `name`, a string ended by
// a 0, if it is there now and speaks protocol `version`.
pub fn server(name: [Tryte], version: Word) -> Result[Word, Word] {
    let mut more: [Word; 3] = [0; 3];
    // SAFETY: the kernel reads the string, which the borrow keeps in place,
    // and the rest of its answer goes to all words of more, which is this
    // call's alone.
    let pid = unsafe {
        let at = builtin::addr(name[0]) as Word;
        tst_sys2(SYS_LOOKUP, at, LOOKUP_NOW, 0, builtin::addr_mut(more[0]) as Word)
    };
    if pid < 0 || more[0] != version { Err(E_NOPROC) } else { Ok(pid) }
}

// A time in ticks as the calls take it: its low word, then its high one.
pub fn halves(t: DWord) -> (Word, Word) {
    let low = t as Word; // as cuts to the low word
    (low, ((t - low as DWord) / 7625597484987) as Word)
}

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
