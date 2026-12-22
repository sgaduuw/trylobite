// wc [FILE]...: count the lines, words and code points of each file, or
// of standard input when none is named, and say them on standard
// output, as Unix's wc does: a line per file, ending with its name, and
// a total when there are two or more. Exit with 0, or with 1 if a file
// cannot be read (said on standard error) or output fails. A filter
// too, for the end of a pipe: ls | wc.

use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::io::Out;

#[derive(Copy, Clone)]
struct Counts { lines: Word, words: Word, points: Word }

// Count what descriptor `fd` gives until its end.
fn count(fd: Word) -> Result[Counts, Word] {
    let mut c = Counts { lines: 0, words: 0, points: 0 };
    let mut inside = false; // inside a word
    let mut buf: [Tryte; io::CHUNK] = [0; io::CHUNK];
    loop {
        let n = io::read(fd, inout buf)?;
        if n == 0 {
            return Ok(c);
        }
        c.points += n;
        for t in buf[0..n] {
            if t == '\n' {
                c.lines += 1;
            }
            // A space, or a control character such as a newline or tab,
            // ends a word.
            if t <= ' ' {
                inside = false;
            } else if !inside {
                inside = true;
                c.words += 1;
            }
        }
    }
}

fn count_file(name: Word) -> Result[Counts, Word] {
    let fd = fs::open(name)?;
    let got = count(fd);
    fs::close(fd);
    got
}

// The counts, side by side.
fn numbers(inout o: Out, c: Counts) {
    o.num(c.lines);
    o.put(' ');
    o.num(c.words);
    o.put(' ');
    o.num(c.points);
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut o = io::out(io::STDOUT);
    if args.count <= 1 {
        return match count(io::STDIN) {
            Ok(c) => {
                numbers(inout o, c);
                if o.line().is_ok() { 0 } else { 1 }
            }
            Err(_) => 1,
        };
    }
    let mut status = 0;
    let mut total = Counts { lines: 0, words: 0, points: 0 };
    for i in 1..args.count {
        let name = args.at(i);
        match count_file(name) {
            Ok(c) => {
                total.lines += c.lines;
                total.words += c.words;
                total.points += c.points;
                numbers(inout o, c);
                o.put(' ');
                o.arg(name);
                if o.line().is_err() {
                    return 1;
                }
            }
            Err(e) => {
                error::complain("wc", name, e);
                status = 1;
            }
        }
    }
    if args.count > 2 {
        numbers(inout o, total);
        o.str(" total");
        if o.line().is_err() {
            return 1;
        }
    }
    status
}
