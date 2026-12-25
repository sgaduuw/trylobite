// trystd in Tryst: what the programs of bin/ written in Tryst share, as
// crates/trystd is for those in Rust, and only what those programs need
// so far. The heap, Vec, String, Box and the print forms are Tryst's own
// (detrytus docs/tryst.md, sections 30 and 31), over lib/tryst-brk.s and
// lib/tryst-write.s.
//
// tools/fs.py names it to the compiler as `trystd`, with `layout`, the
// numbers of include/layout.s, which it writes for each build. Text is a
// [Tryte], and no address leaves trystd or comes in but `run`'s argv. A
// failed call's error is its negative code, an E_ number, which error.tst
// puts in words.

mod sys;
pub mod block;
pub mod console;
pub mod device;
pub mod env;
pub mod fd;
pub mod io;
pub mod ipc;
pub mod keys;
pub mod log;
pub mod names;
pub mod net;
pub mod fs;
pub mod error;
pub mod os;
pub mod password;
pub mod pattern;
pub mod process;
pub mod prompt;
pub mod random;
pub mod service;
pub mod session;
pub mod shadow;
pub mod signal;
pub mod sync;
pub mod text;
pub mod thread;
pub mod time;
pub mod users;
