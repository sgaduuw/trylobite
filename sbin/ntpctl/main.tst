// ntpctl [-s status|sources|all]: show what sbin/ntpd knows, as
// OpenNTPD's ntpctl and ntpq -p do: whether the clock is set, from
// which server, when it was last stepped and by how much, and for each
// source its address, its own reference, stratum, when it last
// answered, how often ntpd asks, which of the last 8 rounds it answered
// (reach, in octal as ntpq shows it), the round trip and its offset.
// The source the clock was last set from is marked *, and one that has
// not answered for a round is marked ?. Without -s it shows all. It asks
// ntpd over IPC (NTP_STATUS), so ntpd must be running: exit 1 if not.

use layout::NTP_PROTOCOL;
use layout::NTP_STATUS;
use trystd::env;
use trystd::io;
use trystd::io::Out;
use trystd::ipc;
use trystd::time;

// More than ntpd has to say: four sources and a name, at most 253.
const REPORT_MAX: Word = 4096;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut status = true;
    let mut sources = true;
    if args.count() == 3 && args.at(1).same("-s") {
        let what = args.at(2);
        if what.same("status") {
            sources = false;
        } else if what.same("sources") || what.same("peers") {
            status = false;
        } else if !what.same("all") {
            return usage();
        }
    } else if args.count() != 1 {
        return usage();
    }
    let mut buf: [Tryte; REPORT_MAX] = [0; REPORT_MAX];
    let n = match ipc::ask("ntp\0", NTP_PROTOCOL, NTP_STATUS, inout buf[..]) {
        Ok(n) => n.min(REPORT_MAX),
        Err(_) => {
            io::eprint("ntpctl: ntpd is not running");
            return 1;
        }
    };
    let text = buf[..n];
    // Where the line of the daemon starts, and those of its sources.
    let mut daemon: Option[Word] = None;
    let mut rows: Vec[Word] = Vec::new();
    let mut at = 0;
    while at < n {
        let line = line_at(text, at);
        let words = line.count(fn(t) t == ' ') + 1;
        if words == 6 && word(line, 0).same("server") {
            daemon = Some(at);
        } else if words == 9 && word(line, 0).same("source") {
            rows.push(at);
        }
        at += line.len() + 1;
    }
    let start = match daemon {
        Some(at) => at,
        None => {
            io::eprint("ntpctl: ntpd's answer made no sense");
            return 1;
        }
    };
    let daemon = line_at(text, start);
    let now = time::now();
    let poll = whole(word(daemon, 2)) / 1000000; // ticks, about a million a second
    let mut out = Out::to(io::STDOUT);
    if status {
        say_status(inout out, text, daemon, rows[..], now);
        write(inout out, "{} asks every {} s\n", word(daemon, 1), poll);
    }
    if sources {
        if status {
            out.str("\n");
        }
        out.str("  remote           refid            st  when  poll reach    delay ms   offset ms\n");
        for at in rows[..] {
            say_source(inout out, line_at(text, at), poll, now);
        }
    }
    if out.flush().is_ok() { 0 } else { 1 }
}

fn usage() -> Word {
    io::eprint("usage: ntpctl [-s status|sources|all]");
    2
}

// The line of `text` that starts at `at`, without its end.
fn line_at(text: [Tryte], at: Word) -> [Tryte] from text {
    let rest = text[at..];
    rest[..rest.position(fn(t) t as Word == 10).unwrap_or(rest.len())]
}

// Word `k` of `line`, from 0: the words have a space between them.
fn word(line: [Tryte], k: Word) -> [Tryte] from line {
    let mut at = 0;
    for _ in 0..k {
        at += line[at..].position(fn(t) t == ' ').unwrap_or(0) + 1;
    }
    line[at..at + line[at..].position(fn(t) t == ' ').unwrap_or(line.len() - at)]
}

// Whether the source of line `row` answered the last round.
fn answered(row: [Tryte]) -> bool { whole(word(row, 3)) % 2 == 1 }

// Whether the clock was last set from it.
fn selected(row: [Tryte]) -> bool { word(row, 7).same("1") }

fn say_status(inout out: Out, text: [Tryte], daemon: [Tryte], rows: [Word], now: Word) {
    let answering = rows.count(fn(at) answered(line_at(text, at)));
    write(inout out, "{}/{} sources answering, clock ", answering, rows.len());
    out.str(if word(daemon, 3).same("1") { "synced" } else { "unsynced" });
    if let Some(i) = rows.position(fn(at) selected(line_at(text, at))) {
        write(inout out, " to {}", word(line_at(text, rows[i]), 1));
    }
    let at = whole(word(daemon, 4));
    if at != 0 {
        let by = Micros { us: number(word(daemon, 5)), places: 6, plus: "+" };
        write(inout out, ", stepped {} s {} ago", by, Ago { secs: now - at });
    }
    out.str("\n");
}

fn say_source(inout out: Out, row: [Tryte], poll: Word, now: Word) {
    out.str(if selected(row) { "* " } else if answered(row) { "  " } else { "? " });
    left(inout out, word(row, 1), 16);
    left(inout out, word(row, 8), 16);
    let when = whole(word(row, 4));
    let heard = when != 0;
    right(inout out, if heard { word(row, 2) } else { "-" }, 2);
    out.str(" ");
    if heard {
        right(inout out, format("{}", Ago { secs: now - when })[..], 5);
    } else {
        out.str("    -");
    }
    let reach = whole(word(row, 3));
    write(inout out, " {:>5}   {}{}{} ", poll, reach / 64, reach / 8 % 8, reach % 8);
    if heard {
        let delay = Micros { us: number(word(row, 6)), places: 3, plus: "" };
        let offset = Micros { us: number(word(row, 5)), places: 3, plus: "+" };
        right(inout out, format("{}", delay)[..], 11);
        out.str(" ");
        right(inout out, format("{}", offset)[..], 11);
    } else {
        out.str("          -           -");
    }
    out.str("\n");
}

// `s` in a column `width` wide, and a space.
fn left(inout out: Out, s: [Tryte], width: Word) {
    out.str(s);
    spaces(inout out, width - s.len());
    out.str(" ");
}

// `s` at the end of a column `width` wide.
fn right(inout out: Out, s: [Tryte], width: Word) {
    spaces(inout out, width - s.len());
    out.str(s);
}

fn spaces(inout out: Out, n: Word) {
    for _ in 0..n {
        out.put(' ');
    }
}

// A whole number, perhaps negative; 0 for anything else.
fn number(s: [Tryte]) -> DWord {
    let negative = s.len() > 0 && s[0] == '-';
    let digits = s[if negative { 1 } else { 0 }..];
    // 24 digits stay within a double word.
    if digits.len() > 24 || !digits.all(fn(t) t >= '0' && t <= '9') {
        return 0;
    }
    let mut n: DWord = 0;
    for t in digits {
        n = n * 10 + (t as Word - '0' as Word) as DWord;
    }
    if negative { -n } else { n }
}

// `number`, as a word: 0 past one.
fn whole(s: [Tryte]) -> Word {
    let n = number(s);
    let word = n as Word;
    if word as DWord == n { word } else { 0 }
}

// How long ago, in the largest unit that fits, as ntpq: 42s, 17m, 3h, 2d.
struct Ago { secs: Word }

impl Show for Ago {
    fn show[W: Writer](self, inout w: W) {
        let secs = self.secs.max(0);
        if secs < 120 {
            write(inout w, "{}s", secs);
        } else if secs < 7200 {
            write(inout w, "{}m", secs / 60);
        } else if secs < 172800 {
            write(inout w, "{}h", secs / 3600);
        } else {
            write(inout w, "{}d", secs / 86400);
        }
    }
}

// µs in milliseconds (3 decimals) or seconds (6), a `-` before one below 0
// and `plus` before the rest.
struct Micros { us: DWord, places: Word, plus: [Tryte] }

impl Show for Micros {
    fn show[W: Writer](self, inout w: W) {
        w.write(if self.us < 0 { "-" } else { self.plus });
        let us = self.us.abs();
        if self.places == 3 {
            write(inout w, "{}.{:03}", us / 1000, (us % 1000) as Word);
        } else {
            write(inout w, "{}.{:06}", us / 1000000, (us % 1000000) as Word);
        }
    }
}
