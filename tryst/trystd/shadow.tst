// /etc/shadow, where the password hashes are: a line per user, name:hash,
// which only root may read or write. An empty hash is no password.

use fs;
use io;
use layout::E_EXIST;
use layout::E_NOENT;
use layout::ROOT_GID;
use layout::ROOT_UID;

// Root's to read and write, and nobody else's: 0600.
const MODE: Word = 384;

// User `name`'s hash: empty if there is no line for it, or no file. A
// file that cannot be read is an error, never empty, which is no password
// and lets anyone in at the console.
pub fn hash_of(name: [Tryte]) -> Result[Vec[Tryte], Word] {
    let text = read()?;
    let mut at = 0;
    while at < text.len() {
        let next = until(text[..], at, '\n');
        // A return that ends the line is none of the hash; one before another
        // field is, or the hash would read as empty.
        let end = if next > at && text[next - 1] == RETURN { next - 1 } else { next };
        let colon = until(text[..end], at, ':');
        if colon < end && text[at..colon].same(name) {
            return Ok(Vec::of(text[colon + 1..until(text[..end], colon + 1, ':')]));
        }
        at = next + 1;
    }
    Ok(Vec::new())
}

// Set user `name`'s hash, in a line of its own at the end if there is
// none. The file is written anew beside the old one and renamed over it, so
// that a reader sees one or the other; the other lines are kept as they are.
pub fn set_hash(name: [Tryte], hash: [Tryte]) -> Result[(), Word] {
    let old = read()?;
    let mut text: Vec[Tryte] = Vec::new();
    let mut done = false;
    let mut at = 0;
    while at < old.len() {
        let end = until(old[..], at, '\n');
        let colon = until(old[..end], at, ':');
        if !done && old[at..colon].same(name) {
            add(inout text, name, hash);
            // What the line has after its hash, with the colon before it.
            text.append(old[until(old[..end], (colon + 1).min(end), ':')..end]);
            done = true;
        } else {
            text.append(old[at..end]);
        }
        text.push('\n');
        at = end + 1;
    }
    if !done {
        add(inout text, name, hash);
        text.push('\n');
    }
    let new = "/etc/shadow.new";
    // One left behind may be anyone's to read, and opening it keeps that.
    if let Err(e) = fs::remove(new) {
        if e != E_NOENT {
            return Err(e);
        }
    }
    // Another passwd's, made since: opening it would empty it.
    // ponytail: two that look at once still pass; a lock would stop them.
    if fs::stat(new).is_ok() {
        return Err(E_EXIST);
    }
    // Made 0600 from the start: a setuid program has its caller's umask, and
    // a descriptor taken before a chmod outlives it. The chmod is for a
    // umask that takes more; the chown, as the group is the caller's.
    let file = fs::create_as(new, MODE)?;
    fs::chmod(new, MODE)?;
    fs::chown(new, ROOT_UID, ROOT_GID)?;
    io::write_all(file.fd(), text[..])?;
    fs::rename(new, "/etc/shadow")
}

const RETURN: Tryte = 13;

fn add(inout text: Vec[Tryte], name: [Tryte], hash: [Tryte]) {
    text.append(name);
    text.push(':');
    text.append(hash);
}

// Where the first `t` of `text` from `at` on is, or else its end.
fn until(text: [Tryte], at: Word, t: Tryte) -> Word {
    at + text[at..].position(fn(c) c == t).unwrap_or(text.len() - at)
}

// All of the file, nothing if it is not there.
fn read() -> Result[Vec[Tryte], Word] {
    let mut text: Vec[Tryte] = Vec::new();
    match fs::open("/etc/shadow") {
        Ok(file) => io::read_to_end(file.fd(), inout text)?,
        Err(e) => {
            if e != E_NOENT {
                return Err(e);
            }
        }
    }
    Ok(text)
}
