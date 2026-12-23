//! The logic of `sbin/logd` that does no I/O, so it is tested on the host
//! with `cargo test` (docs/superpowers/specs/2026-12-18-log-server-design.md).
//! It cannot use trystd there, so what the clock and the files say comes
//! in as words and names.
#![no_std]

extern crate alloc;

mod lines;
mod name;
mod queue;
mod room;
mod rotate;
mod rules;
mod stamp;
pub use lines::*;
pub use name::*;
pub use queue::*;
pub use room::*;
pub use rotate::*;
pub use rules::*;
pub use stamp::*;
