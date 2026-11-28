//! ps: say each process on standard output, a line each, as Unix's ps
//! does: its number, its parent's, the user it runs as (its effective
//! id, named from /etc/passwd), its state, the pages it holds, the
//! ticks it has run in user mode and its name. Every process, as ps -e:
//! there are no terminals to choose by. Exit with 0, or with 1 if
//! output fails.
#![no_std]

use trystd::os;
use trystd::users::{self, User};
use trystd::prelude::*;

trystd::main!(run);

fn run() -> i32 {
    list().is_err() as i32
}

fn list() -> io::Result<()> {
    let known = users::users();
    let mut line = Line::new();
    line.str("  PID  PPID USER     STATE    PAGES       TIME NAME").print()?;
    for (pid, p) in os::processes() {
        line.num_right(pid as i64, 5);
        match p.parent {
            Some(n) => line.num_right(n as i64, 6),
            None => line.str("     -"),
        };
        line.byte(b' ');
        user(&mut line, &known, pid);
        line.byte(b' ').str_left(p.state.name(), 7);
        line.num_right(p.pages as i64, 6).num_right(p.cpu, 11).byte(b' ');
        line.str(if p.name().is_empty() { "-" } else { p.name() }).print()?;
    }
    Ok(())
}

/// The user process `pid` runs as, in eight columns: its name, or its
/// number when /etc/passwd has none.
fn user(line: &mut Line, known: &[User], pid: u32) {
    let Ok(c) = users::cred(Some(pid)) else {
        line.str_left("-", 8);
        return;
    };
    match known.iter().find(|u| u.uid == c.euid) {
        Some(u) => line.str_left(&u.name, 8),
        None => {
            line.num(c.euid as i64);
            let mut width = 1;
            let mut n = c.euid;
            while n >= 10 {
                n /= 10;
                width += 1;
            }
            for _ in width..8 {
                line.byte(b' ');
            }
            line
        }
    };
}
