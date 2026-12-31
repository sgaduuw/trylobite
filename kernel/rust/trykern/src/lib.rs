//! The Rust part of the trylobite kernel (docs/kernel.md, "Rust in the
//! kernel"): the entropy pool, over vetted cryptography. The rest of the
//! kernel is Tryst (tryst/kernel) and assembly. Tryst calls the functions
//! named `rk_*`, under the devices' lock (DEV).

#![no_std]

mod random;
mod word;

/// Every `.equ` of include/layout.s that needs no build's names, each
/// an i64 (crates/trystd/build.rs).
#[allow(dead_code)]
mod layout {
    include!(concat!(env!("OUT_DIR"), "/layout.rs"));
}

#[panic_handler]
fn panic(_: &core::panic::PanicInfo) -> ! {
    unsafe extern "C" {
        /// kernel/rt.s: a Rust panic is a kernel panic.
        fn abort() -> !;
    }
    // SAFETY: it ends the machine, and touches no Rust value.
    unsafe { abort() }
}
