// chown OWNER[:GROUP] FILE..., chown :GROUP FILE...: give each FILE the
// owner OWNER and the group GROUP, each a name from /etc/passwd or
// /etc/group or a number, as Unix's chown. Only root gives a file to
// someone else; a file's owner may give it one of its own groups.
// Exit with 0, or with 1 if one cannot be changed (said on standard
// error), 2 for a name that is not there.

use layout::KEEP_ID;
use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::users;

fn usage() -> Word {
    io::eprint("usage: chown OWNER[:GROUP] FILE... | chown :GROUP FILE...");
    2
}

fn unknown(what: [Tryte], name: [Tryte]) -> Word {
    error::because("chown", what, name);
    2
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count() < 3 {
        return usage();
    }
    let spec = args.at(1);
    let colon = spec.position(fn(t) t == ':').unwrap_or(spec.len());
    let owner = spec[..colon];
    let group = spec[(colon + 1).min(spec.len())..];
    if owner.len() == 0 && group.len() == 0 {
        return usage();
    }
    let mut uid = KEEP_ID;
    if owner.len() > 0 {
        uid = match users::user_id(owner) {
            Some(n) => n,
            None => return unknown("no such user", owner),
        };
    }
    let mut gid = KEEP_ID;
    if group.len() > 0 {
        gid = match users::group_id(group) {
            Some(n) => n,
            None => return unknown("no such group", group),
        };
    }
    let mut status = 0;
    for i in 2..args.count() {
        match fs::chown(args.at(i), uid, gid) {
            Ok(_) => {}
            Err(e) => {
                error::complain("chown", args.at(i), e);
                status = 1;
            }
        }
    }
    status
}
