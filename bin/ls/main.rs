//! ls [-l] [-a] [PATH...]: each entry of each directory PATH (or of the
//! current directory), and each file PATH itself, as Unix's ls lists
//! them, in name order (the file server's). Names that start with a dot
//! are left out unless -a. Without -l, a file's size and name and a
//! directory's name and a slash, as the shell's built-in ls; with -l,
//! Unix's long form: type and permissions, links, owner, group, size,
//! when it was last written (UTC, as ls --time-style=long-iso) and name. Exit with 0, or with 1 if a
//! PATH cannot be listed (said on standard error).
#![no_std]

use trynum::Word;
use trystd::fs::{self, Metadata};
use trystd::io::form::{Pad0, Right};
use trystd::prelude::*;
use trystd::time::Utc;

trystd::main!(run);

struct Opts {
    long: bool,
    all: bool,
}

fn run() -> Word {
    let mut opts = Opts { long: false, all: false };
    let mut paths = 0;
    for arg in env::args().skip(1) {
        match arg.strip_prefix('-') {
            Some(flags) if !flags.is_empty() => {
                for f in flags.bytes() {
                    match f {
                        b'l' => opts.long = true,
                        b'a' => opts.all = true,
                        _ => {
                            Line::new().str("usage: ls [-l] [-a] [PATH...]").eprint();
                            return Word::new(2);
                        }
                    }
                }
            }
            _ => paths += 1,
        }
    }
    let mut status = Word::ZERO;
    if paths == 0 {
        status = list(".", &opts, false);
    }
    for arg in env::args().skip(1) {
        if !arg.starts_with('-') || arg == "-" {
            status = status.max(list(arg, &opts, paths > 1));
        }
    }
    status
}

/// List `path`: a directory's entries, or the file. 0, or 1 on failure.
fn list(path: &str, opts: &Opts, heading: bool) -> Word {
    let m = match fs::metadata(path) {
        Ok(m) => m,
        Err(e) => return fail(path, &e),
    };
    if !m.is_dir() {
        entry(path, &m, opts);
        return Word::ZERO;
    }
    if heading {
        Line::new().str(path).str(":").print().ok();
    }
    let dir = match fs::read_dir(path) {
        Ok(d) => d,
        Err(e) => return fail(path, &e),
    };
    if opts.all {
        for dot in [".", ".."] {
            let mut p = String::from(path);
            p.push('/');
            p.push_str(dot);
            if let Ok(m) = fs::metadata(&p) {
                entry(dot, &m, opts);
            }
        }
    }
    let mut status = Word::ZERO;
    for e in dir {
        match e.and_then(|e| e.metadata().map(|m| (e, m))) {
            Ok((e, m)) => {
                if opts.all || !e.file_name().starts_with('.') {
                    entry(e.file_name(), &m, opts);
                }
            }
            Err(err) => status = fail(path, &err),
        }
    }
    status
}

fn entry(name: &str, m: &Metadata, opts: &Opts) {
    let mut line = Line::new();
    if !opts.long {
        if m.is_dir() {
            line.str(name).str("/");
        } else {
            line.emit(m.len_w()).str(" ").str(name);
        }
        line.print().ok();
        return;
    }
    let kind = m.file_type();
    line.byte(if kind.is_dir() {
        b'd'
    } else if kind.is_char_device() {
        b'c'
    } else {
        b'-'
    });
    // setuid, setgid and sticky show in the x of owner, group and
    // others: s or t over an x, S or T where there is none.
    let mode = m.mode_w().to_usize().unwrap_or(0);
    for (shift, special, mark) in [(6, 0o4000, b's'), (3, 0o2000, b's'), (0, 0o1000, b't')] {
        let bits = mode >> shift;
        line.byte(if bits & 4 != 0 { b'r' } else { b'-' });
        line.byte(if bits & 2 != 0 { b'w' } else { b'-' });
        line.byte(match (bits & 1 != 0, mode & special != 0) {
            (true, true) => mark,
            (false, true) => mark - 32, // S or T
            (true, false) => b'x',
            (false, false) => b'-',
        });
    }
    line.emit(Right(m.nlink_w(), 3)).str(" ");
    line.emit(Right(m.uid_w(), 4)).str(" ");
    line.emit(Right(m.gid_w(), 4));
    line.emit(Right(m.len_w(), 8)).str(" ");
    if let Ok(t) = m.modified() {
        let t = Utc::from_system_time(t);
        line.emit(t.year_w()).str("-");
        line.emit(Pad0(t.month_w(), 2)).str("-");
        line.emit(Pad0(t.day_w(), 2)).str(" ");
        line.emit(Pad0(t.hour_w(), 2)).str(":");
        line.emit(Pad0(t.minute_w(), 2)).str(" ");
    }
    line.str(name);
    if m.is_dir() {
        line.str("/");
    }
    line.print().ok();
}

fn fail(path: &str, e: &io::Error) -> Word {
    Line::new().str("ls: ").str(path).str(": ").error(e).eprint();
    Word::ONE
}
