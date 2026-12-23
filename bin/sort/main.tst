// sort [-bfnru] [-t C] [-k N[,M]] [-o FILE] [FILE]...: the lines of the
// files, or of standard input when none is named (or for `-`), sorted, on
// standard output, as Unix's sort does:
//
//   -n        by the number each key starts with (blanks, a sign, digits
//             and a fraction; anything else counts as 0)
//   -f        upper and lower case alike
//   -b        blanks at the start of a key left out
//   -r        in reverse
//   -u        each key once: the first of the lines whose keys are equal
//   -t C      fields are separated by C (by blanks when not given)
//   -k N[,M]  the key runs from field N to the end of field M (to the end
//             of the line without M), counted from 1; letters after a
//             number (-k2n) set those options for the whole sort
//   -o FILE   the output to FILE, made or emptied once every input is
//             read, so that `sort -o f f` sorts f in place
//
// Lines whose keys are equal keep their order (the sort is stable),
// unless -u keeps only the first; without -u, lines whose keys are equal
// are then compared whole, as POSIX asks. Text is ordered by code point.
// A last line with no newline gets one. Exit with 0, or with 2 if a file
// cannot be read or written (said on standard error) or an option is
// wrong.
//
// Every line is read into one Vec of trytes, with the start and end of
// each line in another, and the second sorted.

mod order;

use order::Order;
use trystd::env;
use trystd::env::Args;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::io::Out;

// Where a line starts in the text, and where its newline is.
#[derive(Copy, Clone)]
struct Line { start: Word, end: Word }

// Add what descriptor `fd` gives to `text`, ending its last line.
fn slurp(fd: Word, inout text: Vec[Tryte]) -> Result[(), Word] {
    io::read_to_end(fd, inout text)?;
    if text.last().unwrap_or('\n') != '\n' {
        text.push('\n');
    }
    Ok(())
}

fn slurp_file(name: [Tryte], inout text: Vec[Tryte]) -> Result[(), Word] {
    let file = fs::open(name)?;
    slurp(file.fd(), inout text)
}

fn find_lines(text: [Tryte]) -> Vec[Line] {
    let mut lines: Vec[Line] = Vec::new();
    let mut start = 0;
    for i in 0..text.len() {
        if text[i] == '\n' {
            lines.push(Line { start: start, end: i });
            start = i + 1;
        }
    }
    lines
}

// Write each line, with its newline.
fn put(fd: Word, text: [Tryte], lines: [Line]) -> Result[(), Word] {
    let mut out = Out::to(fd);
    for l in lines {
        out.str(text[l.start..l.end + 1]);
    }
    out.flush()
}

fn put_file(name: [Tryte], text: [Tryte], lines: [Line]) -> Result[(), Word] {
    let file = fs::create(name)?;
    put(file.fd(), text, lines)
}

// A field number of -k, from 1, as an index from 0, with the letters after
// it (`2n`), which set those options for the whole sort. A position in the
// field (N.C) is not taken: None rather than sort by something else.
fn field_number(s: [Tryte], inout order: Order) -> Option[Word] {
    let digits = s.position(fn(t) t < '0' || t > '9').unwrap_or(s.len());
    for t in s[digits..] {
        if t == 'u' || !order.set(t) {
            return None;
        }
    }
    let n = env::number(s[..digits], 10, 4)?;
    if n == 0 { None } else { Some(n - 1) }
}

// Take the N[,M] of -k into `order`: whether it was one.
fn key_option(s: [Tryte], inout order: Order) -> bool {
    let comma = s.position(fn(t) t == ',').unwrap_or(s.len());
    let first = match field_number(s[..comma], inout order) {
        Some(n) => n,
        None => return false,
    };
    order.first = Some(first);
    order.last = None;
    if comma < s.len() {
        order.last = field_number(s[comma + 1..], inout order);
        return order.last.is_some();
    }
    true
}

// Whether `done` went well; if not, it is said of `name`.
fn went(name: [Tryte], done: Result[(), Word]) -> bool {
    match done {
        Ok(_) => true,
        Err(e) => {
            error::complain("sort", name, e);
            false
        }
    }
}

fn usage() -> Word {
    io::eprint("usage: sort [-bfnru] [-t C] [-k N[,M]] [-o FILE] [FILE]...");
    2
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut order = Order::new();
    // The name after -o: argument `output` from its tryte `output_at` on. 0,
    // the command's own, for none.
    let mut output = 0;
    let mut output_at = 0;
    let mut files: Vec[Word] = Vec::new(); // the arguments that name one
    let mut options = true;
    let mut i = 1;
    while i < args.count {
        let arg = args.at(i);
        i += 1;
        if !options || arg.len() < 2 || arg[0] != '-' {
            files.push(i - 1);
            continue;
        }
        if arg.same("--") {
            options = false;
            continue;
        }
        let mut at = 1;
        while at < arg.len() {
            let c = arg[at];
            at += 1;
            if order.set(c) {
                continue;
            }
            if c != 't' && c != 'k' && c != 'o' {
                return usage();
            }
            // The value is the rest of the argument, or the next.
            let mut k = i - 1;
            if at == arg.len() {
                if i == args.count {
                    return usage();
                }
                k = i;
                at = 0;
                i += 1;
            }
            let value = args.at(k)[at..];
            if c == 'o' {
                output = k;
                output_at = at;
            } else if c == 'k' {
                if !key_option(value, inout order) {
                    return usage();
                }
            } else if value.len() == 1 {
                order.sep = Some(value[0]);
            } else {
                return usage();
            }
            break;
        }
    }

    let mut text: Vec[Tryte] = Vec::new();
    if files.is_empty() && !went("-", slurp(io::STDIN, inout text)) {
        return 2;
    }
    for k in files[..] {
        let name = args.at(k);
        let read = if name.same("-") {
            slurp(io::STDIN, inout text)
        } else {
            slurp_file(name, inout text)
        };
        if !went(name, read) {
            return 2;
        }
    }

    let text = text[..];
    let mut lines = find_lines(text);
    lines[..].sort_by(fn(a, b) order.lines(text[a.start..a.end], text[b.start..b.end]));
    if order.unique {
        let mut kept: Option[Line] = None;
        lines.retain(fn(l) {
            let again = match kept {
                Some(k) => order.keys(text[k.start..k.end], text[l.start..l.end]) == Trit::Zero,
                None => false,
            };
            if !again {
                kept = Some(l);
            }
            !again
        });
    }

    let ok = if output == 0 {
        went("standard output", put(io::STDOUT, text, lines[..]))
    } else {
        let name = args.at(output)[output_at..];
        went(name, put_file(name, text, lines[..]))
    };
    if ok { 0 } else { 2 }
}
