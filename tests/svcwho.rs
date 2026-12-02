//! svcwho LABEL: say who this process is, for tests/test_svcd.py: its
//! user and group ids (real, effective, saved), its supplementary
//! groups, whether it could become root again, and its environment, on
//! one line of standard output, then exit with 0.
#![no_std]

use trystd::prelude::*;
use trystd::users;

trystd::main!(run);

fn run() -> i32 {
    let label = env::args().nth(1).unwrap_or("");
    let Ok(c) = users::cred(None) else { return 1 };
    let mut line = Line::new();
    line.str("svcwho ").str(label);
    line.str(" uid=").num(c.ruid as i64).byte(b',').num(c.euid as i64).byte(b',').num(c.suid as i64);
    line.str(" gid=").num(c.rgid as i64).byte(b',').num(c.egid as i64).byte(b',').num(c.sgid as i64);
    line.str(" groups=");
    for (k, &g) in c.groups().iter().enumerate() {
        if k > 0 {
            line.byte(b',');
        }
        line.num(g as i64);
    }
    let root = users::setresuid(Some(users::ROOT), Some(users::ROOT), Some(users::ROOT));
    line.str(if root.is_ok() { " root=became" } else { " root=refused" });
    line.str(" env=");
    for (k, (name, value)) in env::vars_bytes().iter().enumerate() {
        if k > 0 {
            line.byte(b';');
        }
        line.bytes(name).byte(b'=').bytes(value);
    }
    line.print().is_err() as i32
}
