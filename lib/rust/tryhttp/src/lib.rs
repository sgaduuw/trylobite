//! The logic of `sbin/httpd` that does no I/O, so it is tested on the
//! host with `cargo test`. It depends on nothing, not even trystd.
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
