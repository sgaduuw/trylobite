// The kernel's calls, over lib/tryst-sys.s.

// System call `n` with `a` to `e` in a1 to a5, made again after a caught
// signal's E_INTR: its a0. Unsafe to call: an address among them must be
// one the call may read or write.
pub extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;
