//! The trylobite filesystem (docs/filesystem.md): one copy-on-write
//! B-tree holding every inode, directory entry and extent, after
//! bcachefs, on a disk of ternary blocks.
//!
//! The file server (servers/fsd) and the host's disk tool
//! (tools/rust/tryfs) both build on this crate, so there is one
//! implementation of the format. Each brings a [`Store`]: the file
//! server's is its block windows, read and written through the disk
//! server; the host's ([`mem::MemStore`], with the `std` feature) is a
//! whole disk image in memory.
//!
//! A word is a [`trynum::Word`] here: every number on the disk is a word,
//! and include/layout.s names them all. [`layout`] has them as the `i64`s
//! its build script writes, for callers; the crate itself reads them from
//! [`consts`], values as `Word` and offsets within a block as `usize`.
//!
//! Changes are transactions. Nothing reachable from either superblock's
//! root is ever written over: a node about to change is first copied to a
//! free block ([`Fs::cow`]), and so up to the root, and the blocks the
//! old version used become free only at the commit after the one whose
//! superblock names the new root, since until then the older superblock
//! still names their tree ([`Fs::commit`]). A call that fails part way
//! leaves the disk as it was ([`Fs::abort`]). File data is copied on
//! write in the same way ([`Fs::write_block`]).

#![no_std]
#![allow(clippy::new_without_default)]

#[cfg(any(test, feature = "std"))]
extern crate std;
#[cfg(feature = "alloc")]
extern crate alloc;

pub mod layout {
    //! include/layout.s's numbers, every one an i64.
    #![allow(dead_code)]
    include!(concat!(env!("OUT_DIR"), "/layout.rs"));
}

pub mod bits;
pub mod consts;
pub mod data;
pub mod extent;
pub mod fs;
pub mod inline;
pub mod key;
pub mod node;
pub mod ops;
pub mod store;
pub mod sum;
pub mod tree;

#[cfg(feature = "alloc")]
pub mod check;
#[cfg(feature = "std")]
pub mod mem;

pub use fs::{Boot, Fs, Inode, Root, Super, Time};
pub use key::Key;
pub use store::{Slot, Store};

/// A failure: one of include/layout.s's E_ numbers ([`consts`]).
pub type Error = trynum::Word;
pub type Result<T> = core::result::Result<T, Error>;

#[cfg(all(test, feature = "std"))]
mod tests;
#[cfg(all(test, feature = "std"))]
mod power;
#[cfg(all(test, feature = "std"))]
mod reserve_tests;
#[cfg(all(test, feature = "std"))]
mod supers_tests;
#[cfg(all(test, feature = "std"))]
mod data_tests;
#[cfg(all(test, feature = "std"))]
mod inline_tests;
#[cfg(all(test, feature = "std"))]
mod model_tests;
#[cfg(all(test, feature = "std"))]
mod check_tests;
