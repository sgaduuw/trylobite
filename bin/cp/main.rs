//! cp FROM TO, cp FROM... DIR: copy file FROM to TO, made or emptied
//! first, or each FROM into directory DIR under its own last name, as
//! Unix's cp does. Directories are not copied, nor a file onto itself;
//! a new file gets the permissions of the one it copies.
//! Exit with 0, or with 1 if anything fails (said on standard error).
#![no_std]

use trynum::Word;
use trystd::fs::{self, File, OpenOptions};
use trystd::prelude::*;
use trystd::sys::{self, index};

trystd::main!(run);

/// Room for a path, on the stack: the tools keep off the heap, so that
/// they need a page less.
type PathBuf = [u8; index::PATH_MAX + 1];

/// `dir`/the last name of `from`, made in `buf`; None if it is longer
/// than a path may be.
fn into<'a>(buf: &'a mut PathBuf, dir: &str, from: &str) -> Option<&'a str> {
    let last = from.trim_end_matches('/').rsplit('/').next().unwrap_or(from);
    let slash = if dir.ends_with('/') { "" } else { "/" };
    let mut n = 0;
    for part in [dir, slash, last] {
        buf.get_mut(n..n + part.len())?.copy_from_slice(part.as_bytes());
        n += part.len();
    }
    if n > index::PATH_MAX {
        return None;
    }
    core::str::from_utf8(&buf[..n]).ok()
}

/// Copy `from` to `to`, saying why not on standard error.
fn copy(from: &str, to: &str) -> bool {
    let what = match fs::metadata(from) {
        Ok(m) => m,
        Err(e) => return failed(from, e.description()),
    };
    if what.is_dir() {
        return failed(from, "is a directory");
    }
    if fs::metadata(to).is_ok_and(|m| m.ino_w() == what.ino_w()) {
        return failed(from, "is the same file");
    }
    let mut input = match File::open(from) {
        Ok(f) => f,
        Err(e) => return failed(from, e.description()),
    };
    let new = fs::metadata(to).is_err();
    // A new copy is made with the original's permissions, never wider than
    // it while data is written: a copy of a private file at the default
    // mode would be readable (at umask 0 writable) by anyone for the whole
    // copy, and a descriptor taken then outlives a chmod afterwards. The
    // mode of a file that is there already is ignored, and kept.
    let mode = what.mode_w().to_usize().map_or(Word::ZERO, |m| sys::len_w(m & index::UMASK_MAX));
    let mut output = match OpenOptions::new().write(true).create(true).truncate(true).mode_w(mode).open(to) {
        Ok(f) => f,
        Err(e) => return failed(to, e.description()),
    };
    if let Err(e) = io::copy(&mut input, &mut output) {
        return failed(to, e.description());
    }
    // The umask took its share at creation, so give the copy the
    // original's permissions whole (a program stays one to run), less
    // setuid, setgid and sticky, as Unix's cp gives it.
    if new {
        if let Err(e) = fs::set_permissions(to, fs::Permissions::from_mode_w(mode)) {
            return failed(to, e.description());
        }
    }
    true
}

fn failed(name: &str, why: &str) -> bool {
    Line::new().str("cp: ").str(name).str(": ").str(why).eprint();
    false
}

fn run() -> Word {
    let args = env::args().skip(1);
    let froms = args.len().saturating_sub(1);
    let (Some(to), true) = (args.last(), froms > 0) else {
        Line::new().str("usage: cp FROM TO, or cp FROM... DIR").eprint();
        return Word::ONE;
    };
    let dir = fs::metadata(to).is_ok_and(|m| m.is_dir());
    if !dir && froms > 1 {
        failed(to, "not a directory");
        return Word::ONE;
    }
    let mut status = Word::ZERO;
    let mut buf: PathBuf = [0; index::PATH_MAX + 1];
    for from in env::args().skip(1).take(froms) {
        let ok = match dir {
            false => copy(from, to),
            true => match into(&mut buf, to, from) {
                Some(target) => copy(from, target),
                None => failed(from, "name too long"),
            },
        };
        if !ok {
            status = Word::ONE;
        }
    }
    status
}
