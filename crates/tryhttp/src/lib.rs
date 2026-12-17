//! The logic of `sbin/httpd` that does no I/O, so it is tested on the
//! host with `cargo test`, so it writes to an `FnMut(&[u8])`, not
//! trystd's `Piece` (docs/rust-subset.md, Printing).
#![no_std]

extern crate alloc;

mod cache;
mod path;
mod ring;
pub use cache::*;
pub use path::*;
pub use ring::*;
mod config;
mod date;
mod mime;
mod request;
pub use config::*;
pub use date::*;
pub use mime::*;
pub use request::*;
