// The SSH protocol, for bin/ssh, sbin/sshd and bin/ssh-keygen: SSH's data
// types (wire), message numbers (msg), Ed25519 keys (keys) and their files
// (private, files), the transport (transport) with its key exchange (kex)
// and cipher (cipher), and a channel's sending side (channel). User
// authentication and what a channel carries are the programs' own.
//
// The protocol is ours; every cryptographic primitive under it is
// crates/trycrypto's, from the RustCrypto and dalek crates (crypto).
//
// tools/fs.py names it to the compiler for a program that uses it. The
// curve arithmetic keeps tables of points on the stack: the first thread's
// grows as it needs, another thread's would not.

pub mod channel;
mod cipher;
pub mod crypto;
pub mod fault;
pub mod files;
pub mod kex;
pub mod keys;
pub mod msg;
pub mod patterns;
pub mod private;
pub mod transport;
pub mod wire;
