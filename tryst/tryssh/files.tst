// Where a user's keys are, reading a private one and saving a new pair.

use crypto;
use fault::Fault;
use keys;
use keys::Key;
use layout::E_EXIST;
use layout::E_NOENT;
use private;
use trystd::env;
use trystd::fs;
use trystd::io;
use wire;

const OWNER_ONLY_DIR: Word = 448; // 700
const OWNER_ONLY: Word = 384; // 600
const OTHERS_READ: Word = 420; // 644

// `name` in the user's ~/.ssh: $HOME's, or root's home's, /, without it.
pub fn user_file(name: [Tryte]) -> String {
    let vars = env::vars();
    match vars.find("HOME") {
        Some(i) => format("{}/.ssh/{}", trimmed(env::value(vars.at(i))), name),
        None => format("/.ssh/{}", name),
    }
}

// The directory `dir` without a / at its end, so that / is nothing.
pub fn trimmed(dir: [Tryte]) -> [Tryte] from dir {
    let mut end = dir.len();
    while end > 0 && dir[end - 1] == '/' {
        end -= 1;
    }
    dir[..end]
}

// Make the directory `path` is in, for its owner alone, if it is not there
// (~/.ssh, /etc/ssh).
pub fn make_parent(path: [Tryte]) -> Result[(), Word] {
    let mut end = path.len();
    while end > 0 && path[end - 1] != '/' {
        end -= 1;
    }
    if end < 2 || is_there(path[..end - 1])? {
        return Ok(());
    }
    // 700 when it is made, not after: a chmod leaves a moment when the umask
    // decides, and what is opened then stays open. The chmod makes it exact.
    fs::make_dir_as(path[..end - 1], OWNER_ONLY_DIR)?;
    fs::chmod(path[..end - 1], OWNER_ONLY_DIR)
}

pub fn is_there(path: [Tryte]) -> Result[bool, Word] {
    match fs::stat(path) {
        Ok(_) => Ok(true),
        Err(e) => if e == E_NOENT { Ok(false) } else { Err(e) },
    }
}

// The private key in the file `path`, and its comment. The text read is
// wiped.
pub fn read_key(path: [Tryte]) -> Result[(Key, Vec[Tryte]), Fault] {
    let mut text = fs::read(path).map_err(fn(e) Fault::Call(e))?;
    let key = private::read(text[..]);
    crypto::wipe(inout text[..]);
    key
}

// Save a new key pair: the private key at `path`, readable by its owner
// alone, and the public key's line at `path`.pub. A key that is there is not
// replaced: E_EXIST.
pub fn save_key(path: [Tryte], key: Key, comment: [Tryte]) -> Result[(), Word] {
    make_parent(path)?;
    if is_there(path)? {
        return Err(E_EXIST);
    }
    let comment = wire::as_octets(comment);
    // As make_parent.
    let file = fs::create_as(path, OWNER_ONLY)?;
    fs::chmod(path, OWNER_ONLY)?;
    let mut text = private::write(key, comment[..]);
    let done = io::write_all(file.fd(), text[..]);
    crypto::wipe(inout text[..]);
    done?;
    let mut line = keys::public_line(key.public(), comment[..]);
    line.append("\n");
    // 644 at most, as OpenSSH: public, but never another user's to replace.
    let file = fs::create_as(format("{}.pub", path)[..], OTHERS_READ)?;
    io::write_all(file.fd(), line[..])
}
