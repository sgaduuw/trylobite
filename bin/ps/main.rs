//! ps: say each process on standard output, a line each, as Unix's ps
//! does: its number, its parent's, the user it runs as (its effective
//! id, named from /etc/passwd), its state, the pages it holds, the
//! ticks it has run in user mode and its name. Every process, as ps -e:
//! there are no terminals to choose by. Exit with 0, or with 1 if
//! output fails.
#![no_std]

use trynum::Word;
use trystd::io::form::{Left, Right};
use trystd::os;
use trystd::users::{self, User};
use trystd::prelude::*;

trystd::main!(run);

fn run() -> Word {
    Word::from(u8::from(list().is_err()))
}

fn list() -> io::Result<()> {
    let known = users::users();
    let mut line = Line::new();
    line.str("  PID  PPID USER     STATE    PAGES       TIME NAME").print()?;
    for (pid, p) in os::processes_w() {
        line.emit(Right(pid, 5));
        match p.parent_w() {
            Some(n) => line.emit(Right(n, 6)),
            None => line.str("     -"),
        };
        line.byte(b' ');
        user(&mut line, &known, pid);
        line.byte(b' ').str_left(p.state.name(), 7);
        line.emit(Right(p.pages_w(), 6)).emit(Right(p.cpu_w(), 11)).byte(b' ');
        line.str(if p.name().is_empty() { "-" } else { p.name() }).print()?;
    }
    Ok(())
}

/// The user process `pid` runs as, in eight columns: its name, or its
/// number when /etc/passwd has none.
fn user(line: &mut Line, known: &[User], pid: Word) {
    let Ok(c) = users::cred_w(Some(pid)) else {
        line.str_left("-", 8);
        return;
    };
    match known.iter().find(|u| u.uid == c.euid) {
        Some(u) => line.str_left(&u.name, 8),
        None => line.emit(Left(c.euid, 8)),
    };
}
