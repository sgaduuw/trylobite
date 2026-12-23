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
use trystd::users::Table;

pub fn run(_argc: Word, _argv: Word) -> Word {
    let known = users::users();
    let mut out = Out::to(io::STDOUT);
    out.str("  PID  PPID USER     STATE    PAGES       TIME NAME\n");
    let mut text = String::new();
    for pid in 0..NPROC {
        if let Some(p) = os::process(pid) {
            write(inout out, "{:>5}", pid);
            match p.parent() {
                Some(n) => write(inout out, "{:>6} ", n),
                None => out.str("     - "),
            }
            user(inout text, known, pid);
            left(inout out, text, 8);
            out.put(' ');
            text.clear();
            p.say_state(inout text);
            left(inout out, text, 7);
            write(inout out, "{:>6}{:>11} ", p.pages(), p.cpu());
            out.str(if p.name().len() == 0 { "-" } else { p.name() });
            out.put('\n');
        }
    }
    if out.flush().is_ok() { 0 } else { 1 }
}

// Make `text` the user process `pid` runs as: its name, or its number when
// /etc/passwd has none.
fn user(inout text: String, known: Table, pid: Word) {
    text.clear();
    match users::cred(pid) {
        Ok(c) => match known.with(c.euid()) {
            Some(row) => text.append(known.field(row, users::NAME)),
            None => write(inout text, "{}", c.euid()),
        },
        Err(_) => text.append("-"),
    }
}

// `text`, with spaces after it to a width of `width`.
fn left(inout out: Out, text: String, width: Word) {
    out.str(text[..]);
    for _ in text.len()..width {
        out.put(' ');
    }
}
