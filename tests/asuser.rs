//! asuser UID GID COMMAND [ARG...]: run COMMAND as user UID in group GID
//! (no supplementary groups), and exit with its code: how the tests of
//! permissions become someone other than root (tests/test_permissions.py).
//! It must be started as root.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::process::Command;
use trystd::users;

trystd::main!(run);

/// An id given as a number, 0 or more.
fn id(a: &str) -> Option<Word> {
    a.parse().ok().and_then(Word::from_usize)
}

fn run() -> Word {
    let mut args = env::args().skip(1);
    let uid = args.next().and_then(id);
    let gid = args.next().and_then(id);
    let (Some(uid), Some(gid), Some(cmd)) = (uid, gid, args.next()) else {
        Line::new().str("usage: asuser UID GID COMMAND [ARG...]").eprint();
        return Word::new(2);
    };
    let became = users::setgroups_w(&[]).and_then(|_| users::setgid_w(gid)).and_then(|_| users::setuid_w(uid));
    if let Err(e) = became {
        Line::new().str("asuser: ").error(&e).eprint();
        return Word::ONE;
    }
    // As the shell would find it: a bare name in /bin.
    let mut path = String::from(cmd);
    if !cmd.contains('/') {
        path = String::from("/bin/") + cmd;
    }
    match Command::new(&path).args(args).status() {
        Ok(s) => s.code_w().unwrap_or(Word::ONE),
        Err(e) => {
            Line::new().str("asuser: ").str(cmd).str(": ").error(&e).eprint();
            Word::new(127)
        }
    }
}
