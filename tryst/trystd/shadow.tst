// /etc/shadow, where the password hashes are: a line per user, name:hash,
// which only root may read or write. An empty hash is no password.

use fs;
use fs::File;
use io;
use layout::E_BUSY;
use layout::E_NOENT;
use layout::ROOT_GID;
use layout::ROOT_UID;
use process;
use time;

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

// How long to wait for others to be done with a file, in nanoseconds: one
// that is stopped would keep it for ever. And how long between two looks,
// in ticks, each about a microsecond.
const PATIENCE: DWord = 5000000000;
const PAUSE: DWord = 100000;

// Set user `name`'s hash, in a line of its own at the end if there is
// none. The file is written anew beside the old one and renamed over it, so
// that a reader sees one or the other; the other lines are kept as they are.
//
// The new file is the lock as well: /etc/shadow.lock, whose holder is the
// process that has it open. The file server puts no file in the place of an
// open one (E_BUSY), so only one process at a time gets its own there, and
// one that ends, however it does, leaves nothing locked. It stays open
// until it is /etc/shadow: closed before, another's could take its place,
// still empty, and be what is renamed.
pub fn set_hash(name: [Tryte], hash: [Tryte]) -> Result[(), Word] {
    let file = when_free(fn() lock())?;
    let made = change(file.fd(), name, hash);
    if made.is_err() {
        drop(file);
        // If another has taken it since, theirs is open, and so stays.
        let _ = fs::remove("/etc/shadow.lock");
    }
    made
}

// `f`'s answer, once it is not that a file is busy, or that if it is for
// too long.
fn when_free[T, F: FnMut() -> Result[T, Word]](inout f: F) -> Result[T, Word] {
    let until = time::uptime_nanos() + PATIENCE;
    loop {
        match f() {
            Ok(got) => return Ok(got),
            Err(e) => {
                if e != E_BUSY || time::uptime_nanos() >= until {
                    return Err(e);
                }
            }
        }
        time::sleep_until(time::ticks() + PAUSE);
    }
}

// Put an empty file at /etc/shadow.lock, open: E_BUSY if another process
// has one there. It is made under a name of this process's own, as opening
// what is there would empty it for the one who has it, and anew at each
// try, so that one killed while it waits leaves nothing.
fn lock() -> Result[File, Word] {
    let mut own = String::new();
    write(inout own, "/etc/shadow.{}", process::id());
    // One already there may be anyone's to read, whoever made it, and opening
    // it would keep that.
    if let Err(e) = fs::remove(own.as_str()) {
        if e != E_NOENT {
            return Err(e);
        }
    }
    // Made 0600 from the start: a setuid program has its caller's umask, and
    // a descriptor taken before a chmod outlives it.
    let file = fs::create_as(own.as_str(), MODE)?;
    if let Err(e) = place(own.as_str()) {
        drop(file);
        let _ = fs::remove(own.as_str());
        return Err(e);
    }
    Ok(file)
}

// The chmod is for a umask that takes more than MODE's; the chown, as the
// group is the caller's.
fn place(own: [Tryte]) -> Result[(), Word] {
    fs::chmod(own, MODE)?;
    fs::chown(own, ROOT_UID, ROOT_GID)?;
    fs::rename(own, "/etc/shadow.lock")
}

// Write /etc/shadow with `name`'s hash changed to `fd`, the lock's, and
// put it in the old one's place, once nobody is reading that.
fn change(fd: Word, name: [Tryte], hash: [Tryte]) -> Result[(), Word] {
    let old = read()?;
    io::write_all(fd, changed(old[..], name, hash)[..])?;
    when_free(fn() fs::rename("/etc/shadow.lock", "/etc/shadow"))
}

// `old`, /etc/shadow's text, with `name`'s hash changed.
fn changed(old: [Tryte], name: [Tryte], hash: [Tryte]) -> Vec[Tryte] {
    let mut text: Vec[Tryte] = Vec::new();
    let mut done = false;
    let mut at = 0;
    while at < old.len() {
        let end = until(old, at, '\n');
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
    text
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
