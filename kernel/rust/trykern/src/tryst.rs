//! What the Rust calls of the kernel's Tryst part (tryst/kernel/lib.tst,
//! whose entries these are), while both exist. Only a record's address or
//! a number from 0 to 2^31 - 1 may cross, as a pointer or an i32: a `Word`
//! is two registers here and one there.

use crate::proc::Proc;

unsafe extern "C" {
    #[link_name = "k$enqueue"]
    fn k_enqueue(p: *mut u8);
    #[link_name = "k$unlist"]
    fn k_unlist(p: *mut u8);
    #[link_name = "k$sleeps"]
    fn k_sleeps(p: *mut u8);
    #[link_name = "k$alarmed"]
    fn k_alarmed(p: *mut u8);
}

/// Process `p` is ready: put it on the run queue.
pub fn enqueue(p: Proc) {
    unsafe { k_enqueue(p.0) }
}

/// Take record `p` off the run queue and the sleepers' list.
pub fn unlist(p: Proc) {
    unsafe { k_unlist(p.0) }
}

/// Process `p` sleeps until the time in its saved a1 and a2.
pub fn sleeps(p: Proc) {
    unsafe { k_sleeps(p.0) }
}

/// Process `p` has an alarm set (`Proc::set_alarm`).
pub fn alarmed(p: Proc) {
    unsafe { k_alarmed(p.0) }
}
