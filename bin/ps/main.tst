// ps: say each process on standard output, a line each, as Unix's ps
// does: its number, its parent's, the user it runs as (its effective
// id, named from /etc/passwd), its state, the pages it holds, the
// ticks it has run in user mode and its name. Every process, as ps -e:
// there are no terminals to choose by. Exit with 0, or with 1 if
// output fails.

use layout::NPROC;
use trystd::io;
use trystd::io::Out;
use trystd::os;
use trystd::users;
use trystd::users::Row;

pub fn run(_argc: Word, _argv: Word) -> Word {
    let known = users::users();
    // Each user's id and line, found once: there may be many processes.
    let mut ids: Vec[(Word, Row)] = Vec::new();
    let mut at = 0;
    while let Some(row) = known.next(inout at) {
        ids.push((known.number(row, users::ID), row));
    }
    let mut out = Out::to(io::STDOUT);
    out.str("  PID  PPID USER     STATE    PAGES       TIME NAME\n");
    let mut text = String::new();
    for pid in 0..NPROC {
        if let Some(p) = os::process(pid) {
            // A row of at most io::CHUNK is one write, so that what others
            // write to the console meanwhile does not cut it. A longer one
            // takes a user name of some 200 trytes.
            let _ = out.flush();
            write(inout out, "{:>5}", pid);
            match p.parent() {
                Some(n) => write(inout out, "{:>6} ", n),
                None => out.str("     - "),
            }
            match users::cred(pid) {
                Ok(c) => match ids[..].position(fn(i) i.0 == c.euid()) {
                    Some(k) => text.append(known.field(ids[k].1, users::NAME)),
                    None => write(inout text, "{}", c.euid()),
                },
                Err(_) => text.append("-"),
            }
            left(inout out, inout text, 8);
            out.put(' ');
            p.say_state(inout text);
            left(inout out, inout text, 7);
            write(inout out, "{:>6}{:>11} ", p.pages(), p.cpu());
            out.str(if p.name().len() == 0 { "-" } else { p.name() });
            out.put('\n');
        }
    }
    if out.flush().is_ok() { 0 } else { 1 }
}

// `text`, with spaces after it to a width of `width`, which leaves it empty.
fn left(inout out: Out, inout text: String, width: Word) {
    out.str(text[..]);
    for _ in text.len()..width {
        out.put(' ');
    }
    text.clear();
}
