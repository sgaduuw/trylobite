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
        let n = io::read(fd, inout buf[..])?;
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
fn head(name: [Tryte], lines: Word, headed: bool, inout said: bool) -> Result[(), Word] {
    let file = fs::open(name)?;
    if headed {
        let mut o = io::Out::to(io::STDOUT);
        if said {
            o.put('\n'); // a blank line between files
        }
        said = true;
        o.str("==> ");
        o.str(name);
        o.str(" <==");
        o.line()?;
    }
    copy(file.fd(), lines)
}

fn usage() -> Word {
    io::eprint("usage: head [-n N] [FILE]...");
    1
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut lines = 10;
    let mut first = 1; // the first file's argument
    if args.count() > 1 && args.at(1).len() > 0 && args.at(1)[0] == '-' {
        if args.count() < 3 || !args.at(1).same("-n") {
            return usage();
        }
        match env::number(args.at(2), 10, 9) {
            Some(n) => lines = n,
            None => return usage(),
        }
        first = 3;
    }
    if args.count() <= first {
        return if copy(io::STDIN, lines).is_ok() { 0 } else { 1 };
    }
    let headed = args.count() - first > 1;
    let mut said = false;
    let mut status = 0;
    for i in first..args.count() {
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
