//! The SSH protocol for trylobite's ssh and sshd: SSH's data types
//! (`wire`), message numbers (`msg`), Ed25519 keys and their files
//! (`keys`), the transport with its key exchange and cipher
//! (`transport`), and a channel's sending side (`channel`). User
//! authentication and what a channel carries are the programs' own.
//!
//! The protocol is ours; every cryptographic primitive under it is
//! trycrypto's, from the RustCrypto and dalek crates.
#![no_std]

extern crate alloc;

pub mod channel;
pub mod keys;
pub mod msg;
pub mod transport;
pub mod wire;

use trynum::Word;

/// Where a user's own files are: $HOME, or / (root's home) without it.
pub fn home() -> alloc::string::String {
    let mut home = trystd::env::var("HOME").unwrap_or_else(|_| alloc::string::String::from("/"));
    while home.len() > 1 && home.ends_with('/') {
        home.pop();
    }
    home
}

/// `name` in the user's ~/.ssh.
pub fn user_file(name: &str) -> alloc::string::String {
    let mut path = home();
    if !path.ends_with('/') {
        path.push('/');
    }
    path.push_str(".ssh/");
    path.push_str(name);
    path
}

/// Make the directory `path` is in, mode 700, if it is not there
/// (~/.ssh, /etc/ssh).
pub fn make_parent(path: &str) -> trystd::io::Result<()> {
    use trystd::fs;
    let Some(slash) = path.rfind('/').filter(|&i| i > 0) else {
        return Ok(());
    };
    let dir = &path[..slash];
    if fs::exists(dir)? {
        return Ok(());
    }
    // 700 at creation, not after: a chmod leaves a moment when the
    // caller's umask decides, and what is opened then stays open.
    fs::DirBuilder::new().mode_w(Word::new(0o700)).create(dir)?;
    fs::set_permissions(dir, fs::Permissions::from_mode_w(Word::new(0o700)))
}

/// Save a new key pair: the private key at `path`, readable by its owner
/// alone, and the public key line at `path`.pub. Refuses to replace a
/// key that is there.
pub fn save_key(path: &str, key: &trycrypto::ed25519_dalek::SigningKey, comment: &str) -> trystd::io::Result<()> {
    use trystd::fs;
    use trystd::io::Write;
    make_parent(path)?;
    // 600 at creation, as make_parent; the chmod makes it exact.
    let mut file = fs::File::options().write(true).create_new(true).mode_w(Word::new(0o600)).open(path)?;
    fs::set_permissions(path, fs::Permissions::from_mode_w(Word::new(0o600)))?;
    file.write_all(keys::write_private(key, comment).as_bytes())?;
    drop(file);
    let mut public = keys::public_line(&key.verifying_key(), comment);
    public.push('\n');
    let mut pub_path = alloc::string::String::from(path);
    pub_path.push_str(".pub");
    // 644 at most, as OpenSSH: public, but never another user's to replace.
    let mut file = fs::File::options().write(true).create(true).truncate(true).mode_w(Word::new(0o644)).open(&pub_path)?;
    file.write_all(public.as_bytes())
}
