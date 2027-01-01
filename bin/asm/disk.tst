// Source files, as the assembler asks for them, and their text. A file has
// a tryte for each character, past 9,841 one below 0; Tryst's text has two
// for those (detrytus docs/tryst.md, section 10).

use asm::files::Files;
use layout::PATH_MAX;
use trystd::error;
use trystd::fs;
use trystd::io;

const TRYTES: Word = 19683; // the values of a tryte
const HALF: Word = 9841;

// The text of the file at `path`. Room is made for all of it at once: a
// large one would take twice its size if it grew, and its text again.
pub fn read(path: [Tryte]) -> Result[String, Word] {
    let file = fs::open(path)?;
    let mut all: Vec[Tryte] = Vec::new();
    let _ = all.try_reserve(fs::stat(path)?.size);
    io::read_to_end(file.fd(), inout all)?;
    Ok(text(all[..]))
}

// What a file holds, or a path, as Tryst's text.
fn text(s: [Tryte]) -> String {
    let mut at = s.position(fn(t) t < 0).unwrap_or(s.len());
    let mut out = String::of(s[..at]);
    while at < s.len() {
        out.push(s[at] as Word + if s[at] < 0 { TRYTES } else { 0 });
        at += 1;
    }
    out
}

// Tryst's text as a file holds it, or a path: `text` back. Its lead is -1 for
// every character a tryte can be.
pub fn trytes(s: [Tryte]) -> Vec[Tryte] {
    let mut out: Vec[Tryte] = Vec::new();
    let mut i = 0;
    while i < s.len() {
        if s[i] < 0 {
            i += 1;
            out.push((s[i] as Word - HALF) as Tryte);
        } else {
            out.push(s[i]);
        }
        i += 1;
    }
    out
}

pub struct Disk {}

impl Files for Disk {
    // No file has a second name, so a path joined to the current directory
    // and folded is its file's only one.
    fn real(inout self, path: [Tryte]) -> String {
        let path = trytes(path);
        let mut all: Vec[Tryte] = Vec::new();
        if path.is_empty() || path[0] != '/' {
            let mut here: [Tryte; PATH_MAX + 1] = [0; PATH_MAX + 1];
            let Ok(n) = fs::current_dir(inout here[..]) else {
                // Deeper than a path may be: from here on then, as it was named.
                return text(path[..]);
            };
            all.append(here[..n]);
            all.push('/');
        }
        all.append(path[..]);
        let mut real: Vec[Tryte] = Vec::new();
        let mut at = 0;
        while at < all.len() {
            let end = at + all[at..].position(fn(t) t == '/').unwrap_or(all.len() - at);
            let part = all[at..end];
            if part.same("..") {
                while real.pop().is_some_and(fn(t) t != '/') {}
            } else if part.len() > 0 && !part.same(".") {
                real.push('/');
                real.append(part);
            }
            at = end + 1;
        }
        if real.is_empty() {
            real.push('/');
        }
        if real.len() > PATH_MAX {
            return text(path[..]); // as above
        }
        text(real[..])
    }

    fn read(inout self, path: [Tryte]) -> Result[String, String] {
        read(trytes(path)[..]).map_err(error::words)
    }
}
