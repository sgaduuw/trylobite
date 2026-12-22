// head [-n N] [FILE]...: say the first N lines (10 unless given) of each
// file, or of standard input when none is named, on standard output, as
// Unix's head does: with two files or more, each starts with a line
// "==> NAME <==", and a blank line comes between them. Exit with 0, or
// with 1 if a file cannot be read (said on standard error), N is not
// a number, or output fails. A filter too: ls bin | head -n 3.

use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;

// Copy what descriptor `fd` gives to standard output, up to the end of
// its `lines`th line or its end.
fn copy(fd: Word, lines: Word) -> Result[(), Word] {
    let mut left = lines;
    let mut buf: [Tryte; io::CHUNK] = [0; io::CHUNK];
    while left > 0 {
        let n = io::read(fd, inout buf)?;
        if n == 0 {
            break;
        }
        let mut i = 0;
        while i < n && left > 0 {
            if buf[i] == '\n' {
                left -= 1;
            }
            i += 1;
        }
        io::write_all(io::STDOUT, buf[0..i])?;
    }
    Ok(())
}

// The file `name`'s first `lines` lines, after its heading when `headed`;
// `said` is whether a heading came before.
fn head(name: Word, lines: Word, headed: bool, inout said: bool) -> Result[(), Word] {
    let fd = fs::open(name)?;
    let done = body(fd, name, lines, headed, inout said);
    fs::close(fd);
    done
}

fn body(fd: Word, name: Word, lines: Word, headed: bool, inout said: bool) -> Result[(), Word] {
    if headed {
        let mut o = io::out(io::STDOUT);
        if said {
            o.put('\n'); // a blank line between files
        }
        said = true;
        o.str("==> ");
        o.arg(name);
        o.str(" <==");
        o.line()?;
    }
    copy(fd, lines)
}

// The argument at `s` as a count in decimal digits, at most 9 of them.
fn number(s: Word) -> Option[Word] {
    let len = env::length(s);
    if len == 0 || len > 9 {
        return None;
    }
    let mut n = 0;
    for i in 0..len {
        let t = env::tryte(s, i);
        if t < '0' || t > '9' {
            return None;
        }
        n = n * 10 + (t as Word - '0' as Word);
    }
    Some(n)
}

fn usage() -> Word {
    let mut o = io::out(io::STDERR);
    o.str("usage: head [-n N] [FILE]...");
    let _ = o.line();
    1
}

// Whether the argument at `s` is -n.
fn is_n(s: Word) -> bool {
    env::length(s) == 2 && env::tryte(s, 0) == '-' && env::tryte(s, 1) == 'n'
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut lines = 10;
    let mut first = 1; // the first file's argument
    if args.count > 1 && env::tryte(args.at(1), 0) == '-' {
        if args.count < 3 || !is_n(args.at(1)) {
            return usage();
        }
        match number(args.at(2)) {
            Some(n) => lines = n,
            None => return usage(),
        }
        first = 3;
    }
    if args.count <= first {
        return if copy(io::STDIN, lines).is_ok() { 0 } else { 1 };
    }
    let headed = args.count - first > 1;
    let mut said = false;
    let mut status = 0;
    for i in first..args.count {
        match head(args.at(i), lines, headed, inout said) {
            Ok(_) => {}
            Err(e) => {
                error::complain("head", args.at(i), e);
                status = 1;
            }
        }
    }
    status
}
