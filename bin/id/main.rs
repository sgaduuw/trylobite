//! id [USER]: say the user and group ids of this process, or of USER
//! from /etc/passwd and /etc/group, on standard output, as Unix's id
//! does: `uid=0(root) gid=0(root) groups=0(root),5(wheel)`, each id
//! with its name where the files give one, and euid= or egid= as well
//! when the effective id is not the real one. Exit with 0; with 1 for a
//! USER that is not there (said on standard error) or failing output.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::users::{self, User};

trystd::main!(run);

fn run() -> Word {
    let mut args = env::args().skip(1);
    let (first, more) = (args.next(), args.next());
    let mut line = Line::new();
    match (first, more) {
        (None, _) => {
            let c = users::cred_w(None).ok();
            let Some(c) = c else { return Word::ONE };
            let known = users::users();
            ids(&mut line, &known, "uid=", c.ruid);
            ids_group(&mut line, " gid=", c.rgid);
            if c.euid != c.ruid {
                ids(&mut line, &known, " euid=", c.euid);
            }
            if c.egid != c.rgid {
                ids_group(&mut line, " egid=", c.egid);
            }
            line.str(" groups=");
            group(&mut line, c.rgid);
            for &g in c.groups() {
                if g != c.rgid {
                    line.byte(b',');
                    group(&mut line, g);
                }
            }
        }
        (Some(name), None) => {
            let Some(u) = users::user_by_name(name) else {
                Line::new().str("id: ").str(name).str(": no such user").eprint();
                return Word::ONE;
            };
            line.str("uid=").emit(u.uid).byte(b'(').str(&u.name).byte(b')');
            ids_group(&mut line, " gid=", u.gid);
            line.str(" groups=");
            group(&mut line, u.gid);
            for g in users::groups_of_w(&u.name) {
                if g != u.gid {
                    line.byte(b',');
                    group(&mut line, g);
                }
            }
        }
        _ => {
            Line::new().str("usage: id [USER]").eprint();
            return Word::new(2);
        }
    }
    Word::from(u8::from(line.print().is_err()))
}

/// `what`, the user id and its name in brackets, if it has one.
fn ids(line: &mut Line, known: &[User], what: &str, uid: Word) {
    line.str(what).emit(uid);
    if let Some(u) = known.iter().find(|u| u.uid == uid) {
        line.byte(b'(').str(&u.name).byte(b')');
    }
}

fn ids_group(line: &mut Line, what: &str, gid: Word) {
    line.str(what);
    group(line, gid);
}

/// A group id and its name in brackets, if it has one.
fn group(line: &mut Line, gid: Word) {
    line.emit(gid);
    if let Some(g) = users::group_by_gid_w(gid) {
        line.byte(b'(').str(&g.name).byte(b')');
    }
}
