//! svcwho LABEL: say who this process is, for tests/test_svcd.py: its
//! user and group ids (real, effective, saved), its supplementary
//! groups, whether it could become root again, and its environment, on
//! one line of standard output, then exit with 0.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::users;

trystd::main!(run);

fn run() -> Word {
    let label = env::args().nth(1).unwrap_or("");
    let Ok(c) = users::cred_w(None) else { return Word::ONE };
    let mut line = Line::new();
    line.str("svcwho ").str(label);
    line.str(" uid=").emit(c.ruid).byte(b',').emit(c.euid).byte(b',').emit(c.suid);
    line.str(" gid=").emit(c.rgid).byte(b',').emit(c.egid).byte(b',').emit(c.sgid);
    line.str(" groups=");
    for (k, &g) in c.groups().iter().enumerate() {
        if k > 0 {
            line.byte(b',');
        }
        line.emit(g);
    }
    let root = users::setresuid_w(Some(users::ROOT_W), Some(users::ROOT_W), Some(users::ROOT_W));
    line.str(if root.is_ok() { " root=became" } else { " root=refused" });
    line.str(" env=");
    for (k, (name, value)) in env::vars_bytes().iter().enumerate() {
        if k > 0 {
            line.byte(b';');
        }
        line.bytes(name).byte(b'=').bytes(value);
    }
    Word::from(u8::from(line.print().is_err()))
}
