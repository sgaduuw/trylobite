// What the rest of this section needs of signals, until they are Tryst
// themselves: the Rust's signal.rs and cred.rs, by functions of their types.

use proc::Proc;

extern fn rk_post(q: Word, sig: Word) -> Word;
extern fn rk_unpark(q: Word);
extern fn rk_may_signal(p: Word, q: Word) -> Word;
extern fn rk_should_answer(t: Word) -> Word;
extern fn rk_interrupt_sleeper(t: Word);

// Send signal `sig`, not 0, to process `q`: 0, KILL_CAUGHT or KILL_STOPPED.
pub fn post(q: Proc, sig: Word) -> Word {
    // SAFETY: under the kernel lock, as every entry of the section.
    unsafe { rk_post(q.addr(), sig) }
}

// Process `q` is no longer held: its threads go on, unless it is stopped too.
pub fn unpark(q: Proc) {
    // SAFETY: as post's.
    unsafe { rk_unpark(q.addr()) }
}

// Whether `p` may signal any process `q`, by their users.
pub fn allowed(p: Proc, q: Proc) -> bool {
    // SAFETY: as post's.
    unsafe { rk_may_signal(p.addr(), q.addr()) != 0 }
}

// Whether the server that holds the call of thread `t` should answer it now: a
// signal waits that `t` lets in, or its process is stopped.
pub fn should_answer(t: Proc) -> bool {
    // SAFETY: as post's.
    unsafe { rk_should_answer(t.addr()) != 0 }
}

// Thread `t` sleeps in a system call with PCB_SIGNOTE set: wake it with E_INTR if
// a signal it lets in waits and may cut the call short.
pub fn interrupt_sleeper(t: Proc) {
    // SAFETY: as post's.
    unsafe { rk_interrupt_sleeper(t.addr()) }
}
