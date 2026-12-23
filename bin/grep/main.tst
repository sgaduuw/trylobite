// grep [-v] TEXT [FILE]...: say each line of the files, or of standard
// input when none is named, that holds TEXT, or with -v each line that
// does not, on standard output, as Unix's grep does for a fixed string
// (grep -F): there are no patterns. With two files or more, each line
// starts with its file's name and a colon. A line longer than LINE
// trytes is taken a LINE at a time. Exit with 0 if a line was said, 1 if
// none was, and 2 if a file cannot be read (said on standard error) or
// output fails. A filter too: ls bin | grep e.

use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::io::Out;

// The longest line looked at whole. A buffer on the stack and not a Vec:
// a program that keeps off the heap needs a page less.
const LINE: Word = 729;

// Whether `text` is in `line`. The second tryte of a character past 9,841
// is one a character of its own could be, so none is looked for there.
fn holds(line: [Tryte], text: [Tryte]) -> bool {
    let n = text.len();
    if n == 0 {
        return true;
    }
    let first = text[0];
    let mut second = false;
    for i in 0..line.len() - n + 1 {
        let t = line[i];
        if t == first && !second && line[i..i + n].same(text) {
            return true;
        }
        second = t < 0;
    }
    false
}

// What to look for, and what to do with it: `name` goes before each line,
// unless it is empty.
struct Search { text: [Tryte], name: [Tryte], invert: bool }

impl Search {
    // Add `line` to `out` if holding the text is what -v asks for: whether
    // it was.
    fn look(self, line: [Tryte], inout out: Out) -> bool {
        if holds(line, self.text) == self.invert {
            return false;
        }
        if self.name.len() > 0 {
            out.str(self.name);
            out.put(':');
        }
        out.str(line);
        out.put('\n');
        true
    }

    // Look at each line descriptor `fd` gives, to its end, and make `found`
    // true at one that was said. What there is to say is written before
    // each read, so a line typed is answered at once, and all of it before
    // a complaint about this file or the next.
    fn all(self, fd: Word, inout found: bool) -> Result[(), Word] {
        let mut out = Out::to(io::STDOUT);
        let mut line: [Tryte; LINE] = [0; LINE];
        let mut n = 0;
        let mut buf: [Tryte; io::CHUNK] = [0; io::CHUNK];
        loop {
            out.flush()?;
            let got = io::read(fd, inout buf[..])?;
            if got == 0 {
                break;
            }
            for t in buf[..got] {
                // The end of the line, or as much of it as fits: a character
                // of two trytes, the first below 0, is not cut in two.
                if t == '\n' || n == LINE || (n == LINE - 1 && t < 0) {
                    found = self.look(line[..n], inout out) || found;
                    n = 0;
                }
                if t != '\n' {
                    line[n] = t;
                    n += 1;
                }
            }
        }
        if n > 0 {
            found = self.look(line[..n], inout out) || found;
        }
        out.flush()
    }
}

fn usage() -> Word {
    io::eprint("usage: grep [-v] TEXT [FILE]...");
    2
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut at = 1; // the text's argument
    if args.count() > 1 && args.at(1).len() > 0 && args.at(1)[0] == '-' {
        if !args.at(1).same("-v") {
            return usage();
        }
        at = 2;
    }
    if args.count() <= at {
        return usage();
    }
    let text = args.at(at);
    let invert = at == 2;
    let mut found = false;
    let mut failed = false;
    if args.count() == at + 1 {
        let input = Search { text: text, name: "", invert: invert };
        failed = input.all(io::STDIN, inout found).is_err();
    }
    for i in at + 1..args.count() {
        let name = args.at(i);
        let search = Search {
            text: text,
            name: if args.count() > at + 2 { name } else { "" },
            invert: invert,
        };
        match one(name, search, inout found) {
            Ok(_) => {}
            Err(e) => {
                error::complain("grep", name, e);
                failed = true;
            }
        }
    }
    if failed { 2 } else if found { 0 } else { 1 }
}

fn one(path: [Tryte], search: Search, inout found: bool) -> Result[(), Word] {
    let file = fs::open(path)?;
    search.all(file.fd(), inout found)
}
