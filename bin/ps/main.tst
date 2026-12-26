// ps [-e] [-o COLUMN,...]: say each process on standard output, a line each,
// as Unix's ps does: its number, its parent's, the user it runs as (its
// effective id, named from /etc/passwd), its state, the pages it holds,
// the ticks it has run in user mode and its name. Every process, as ps
// -e (which it takes, and needs not): there are no terminals to choose
// by. -o names the columns instead, in its order: pid, ppid, user,
// state, pages, time and name are those,
// and sys, ready, idle, call, futex and other are the ticks the process
// has spent in the kernel (its lock's waits included), ready for a hart,
// waiting for work, waiting for its call's server, in a futex or a join,
// and in any other state. With time they are every tick since it began.
// lock is the part of sys it waited for the kernel lock, each wait once it
// ended: not one more share to add to those.
// Each column's header is its name in capitals. Exit with 0, with 1 if
// output fails, or with 2 for a bad argument.

use layout::NPROC;
use trystd::env;
use trystd::io;
use trystd::io::Out;
use trystd::os;
use trystd::os::Process;
use trystd::users;
use trystd::users::Row;
use trystd::users::Table;

const PID: Word = 0;
const PPID: Word = 1;
const USER: Word = 2;
const STATE: Word = 3;
const PAGES: Word = 4;
const TIME: Word = 5;
const NAME: Word = 6;
const SYS: Word = 7;
const READY: Word = 8;
const IDLE: Word = 9;
const CALL: Word = 10;
const FUTEX: Word = 11;
const OTHER: Word = 12;
const LOCK: Word = 13;
const COLUMNS: Word = 14;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut columns: Vec[Word] = Vec::new();
    let mut i = 1;
    while i < args.count() {
        if args.at(i).same("-e") {
            // Every process is what ps says anyway.
            i += 1;
            continue;
        }
        if !args.at(i).same("-o") || i + 1 == args.count() {
            return usage();
        }
        let list = args.at(i + 1);
        let mut start = 0;
        while start <= list.len() {
            let end = start + list[start..].position(fn(t) t == ',').unwrap_or(list.len() - start);
            match column(list[start..end]) {
                Some(c) => columns.push(c),
                None => return usage(),
            }
            start = end + 1;
        }
        i += 2;
    }
    if columns.len() == 0 {
        for c in PID..NAME + 1 {
            columns.push(c);
        }
    }
    let known = users::users();
    // Each user's id and line, found once: there may be many processes.
    let mut ids: Vec[(Word, Row)] = Vec::new();
    let mut at = 0;
    while let Some(row) = known.next(inout at) {
        ids.push((known.number(row, users::ID), row));
    }
    let mut out = Out::to(io::STDOUT);
    let mut text = String::new();
    let mut name = String::new();
    for k in 0..columns.len() {
        name.clear();
        say(columns[k], inout name);
        for t in name[..] {
            text.push(t as Word - 32); // the names are lower case letters only
        }
        cell(inout out, inout text, columns[k], k + 1 == columns.len());
    }
    out.put('\n');
    for pid in 0..NPROC {
        if let Some(p) = os::process(pid) {
            // A row of at most io::CHUNK is one write, so that what others
            // write to the console meanwhile does not cut it. A longer one
            // takes a user name of some 200 trytes.
            let _ = out.flush();
            for k in 0..columns.len() {
                value(inout text, columns[k], pid, p, known, ids[..]);
                cell(inout out, inout text, columns[k], k + 1 == columns.len());
            }
            out.put('\n');
        }
    }
    if out.flush().is_ok() { 0 } else { 1 }
}

fn usage() -> Word {
    io::eprint("usage: ps [-e] [-o COLUMN,...]");
    2
}

// Add column `c`'s name.
fn say(c: Word, inout o: String) {
    match c {
        PID => o.append("pid"),
        PPID => o.append("ppid"),
        USER => o.append("user"),
        STATE => o.append("state"),
        PAGES => o.append("pages"),
        TIME => o.append("time"),
        NAME => o.append("name"),
        SYS => o.append("sys"),
        READY => o.append("ready"),
        IDLE => o.append("idle"),
        CALL => o.append("call"),
        FUTEX => o.append("futex"),
        OTHER => o.append("other"),
        LOCK => o.append("lock"),
        _ => {}
    }
}

// The column `name` names.
fn column(name: [Tryte]) -> Option[Word] {
    let mut known = String::new();
    for c in 0..COLUMNS {
        known.clear();
        say(c, inout known);
        if name.same(known[..]) {
            return Some(c);
        }
    }
    None
}

// Add what process `pid`, `p`, has in column `c`.
fn value(inout o: String, c: Word, pid: Word, p: Process, known: Table, ids: [(Word, Row)]) {
    match c {
        PID => write(inout o, "{}", pid),
        PPID => match p.parent() {
            Some(n) => write(inout o, "{}", n),
            None => o.append("-"),
        },
        USER => match users::cred(pid) {
            Ok(cred) => match ids.position(fn(i) i.0 == cred.euid()) {
                Some(k) => o.append(known.field(ids[k].1, users::NAME)),
                None => write(inout o, "{}", cred.euid()),
            },
            Err(_) => o.append("-"),
        },
        STATE => p.say_state(inout o),
        PAGES => write(inout o, "{}", p.pages()),
        TIME => write(inout o, "{}", p.cpu()),
        NAME => o.append(if p.name().len() == 0 { "-" } else { p.name() }),
        SYS => write(inout o, "{}", p.sys()),
        READY => write(inout o, "{}", p.ready()),
        IDLE => write(inout o, "{}", p.idle()),
        CALL => write(inout o, "{}", p.call()),
        FUTEX => write(inout o, "{}", p.futex()),
        OTHER => write(inout o, "{}", p.other()),
        LOCK => write(inout o, "{}", p.lock()),
        _ => {}
    }
}

// `text` as column `c` has it, which leaves it empty: numbers to the right
// of the column's width, words to the left of it, and a space after each
// column but the last, which is not padded.
fn cell(inout out: Out, inout text: String, c: Word, last: bool) {
    let width = match c {
        PID | PPID | PAGES => 5,
        USER | NAME => 8,
        STATE => 7,
        _ => 10,
    };
    let left = c == USER || c == STATE || c == NAME;
    if !left {
        for _ in text.len()..width {
            out.put(' ');
        }
    }
    out.str(text[..]);
    if left && !last {
        for _ in text.len()..width {
            out.put(' ');
        }
    }
    if !last {
        out.put(' ');
    }
    text.clear();
}
