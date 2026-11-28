//! chown OWNER[:GROUP] FILE..., chown :GROUP FILE...: give each FILE the
//! owner OWNER and the group GROUP, each a name from /etc/passwd or
//! /etc/group or a number, as Unix's chown. Only root gives a file to
//! someone else; a file's owner may give it one of its own groups.
//! Exit with 0, or with 1 if one cannot be changed (said on standard
//! error), 2 for a name that is not there.
#![no_std]

use trystd::prelude::*;
use trystd::users;

trystd::main!(run);

fn usage() -> i32 {
    Line::new().str("usage: chown OWNER[:GROUP] FILE... | chown :GROUP FILE...").eprint();
    2
}

fn run() -> i32 {
    let mut args = env::args().skip(1);
    let (Some(spec), true) = (args.next(), args.len() > 0) else {
        return usage();
    };
    let (owner, group) = match spec.split_once(':') {
        Some((o, g)) => (o, Some(g)),
        None => (spec, None),
    };
    if owner.is_empty() && group.is_none_or(|g| g.is_empty()) {
        return usage();
    }
    let uid = match owner {
        "" => None,
        name => match name.parse::<u32>().ok().or_else(|| users::user_by_name(name).map(|u| u.uid)) {
            Some(uid) => Some(uid),
            None => return unknown("user", name),
        },
    };
    let gid = match group {
        None | Some("") => None,
        Some(name) => match name.parse::<u32>().ok().or_else(|| users::group_by_name(name).map(|g| g.gid)) {
            Some(gid) => Some(gid),
            None => return unknown("group", name),
        },
    };
    let mut status = 0;
    for file in args {
        if let Err(e) = fs::chown(file, uid.map(|u| u as i32), gid.map(|g| g as i32)) {
            Line::new().str("chown: ").str(file).str(": ").error(&e).eprint();
            status = 1;
        }
    }
    status
}

fn unknown(what: &str, name: &str) -> i32 {
    Line::new().str("chown: no such ").str(what).str(": ").str(name).eprint();
    2
}
