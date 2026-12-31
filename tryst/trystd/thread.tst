// Threads of this process (docs/kernel.md, Threads). A program that starts
// any defines its root `fn thread(arg: Word) -> Word`: lib/tryst-thread.s
// starts every thread there, and what it gives is the code `join` hands
// back. Tryst has no function pointers, so `arg` is how that one function
// tells its threads apart. Threads share data through statics, an
// AtomicWord or what a sync::RawLock guards, as Tryst's thread-safety rule
// has it (detrytus docs/tryst.md, section 23).

use layout::JOIN_WAIT;
use layout::SYS_GETTID;
use layout::SYS_HART;
use layout::SYS_JOIN;
use sys::tst_sys;
use sys::tst_sys2;

// Start a thread at the program's `thread(arg)`, its stack growing down
// from `stack`: its number, or the negative error (E_NOSLOT). Unsafe to
// call: `stack` must be word-aligned, and the memory below it the
// thread's alone, enough for all it calls, until the thread has ended.
// A `static mut` array gives that, its last word's address plus 3 being
// `stack`, and so does a Vec of the heap that is never dropped, for threads
// that last as long as the process: nothing frees it when one ends.
pub extern fn tst_thread(arg: Word, stack: Word) -> Word;

// Wait for thread `tid` of this process to end: the code its `thread`
// gave, or the negative error: E_INVAL for the caller itself, E_NOCHILD
// for what is not another thread of this process, or was joined.
pub fn join(tid: Word) -> Result[Word, Word] {
    let mut more: [Word; 3] = [0; 3];
    // SAFETY: the kernel writes the call's a1 to a3 to all words of more,
    // which is this call's alone.
    let r = unsafe { tst_sys2(SYS_JOIN, tid, JOIN_WAIT, 0, builtin::addr_mut(more[0]) as Word) };
    if r < 0 { Err(r) } else { Ok(more[0]) }
}

// The calling thread's number; the first thread's is the process's.
pub fn me() -> Word {
    // SAFETY: gettid takes no address.
    unsafe { tst_sys(SYS_GETTID, 0, 0, 0, 0, 0) }
}

// The hart, -4 to 4, that runs the calling thread just now: another one, it
// may be, after any time slice.
pub fn hart() -> Word {
    // SAFETY: the call takes nothing.
    unsafe { tst_sys(SYS_HART, 0, 0, 0, 0, 0) }
}
