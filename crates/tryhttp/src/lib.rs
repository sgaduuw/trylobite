//! The logic of `sbin/httpd` that does no I/O, so it is tested on the
//! host with `cargo test`. It depends on trynum alone: a crate that
//! depends on trystd cannot be tested on the host, where trystd's
//! language items meet std's. So what it writes goes to a sink,
//! `FnMut(&[u8])`, as trynum's `Word::write_decimal` does, rather than
//! to trystd's `Piece`.
#![no_std]

extern crate alloc;

mod path;
pub use path::*;
mod config;
mod date;
mod mime;
mod request;
pub use config::*;
pub use date::*;
pub use mime::*;
pub use request::*;
