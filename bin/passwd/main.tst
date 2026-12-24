// passwd [NAME], passwd -d NAME: change a password, as Unix's passwd. It
// is setuid root (mode 4755), since only root may read or write
// /etc/shadow. Anyone may change their own password, giving the old one
// first if they have one; root may change anyone's without, and with -d
// remove one (the user then logs in at the console without one, and cannot
// sign in to sshd with a password). The new password is asked twice, not
// echoed, and kept as a hash (trystd::password). Exit with 0 once changed;
// with 1 if not.

use layout::ROOT_UID;
use trystd::env;
use trystd::error;
use trystd::io;
use trystd::io::Out;
use trystd::password;
use trystd::prompt;
use trystd::shadow;
use trystd::users;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut delete = false;
    let mut who = 0; // which argument names the user, if one does
    for i in 1..args.count() {
        let arg = args.at(i);
        if arg.same("-d") {
            delete = true;
        } else if who > 0 || arg.len() > 0 && arg[0] == '-' {
            io::eprint("usage: passwd [NAME], passwd -d NAME");
            return 2;
        } else {
            who = i;
        }
    }
    let me = users::own();
    if me.euid() != ROOT_UID {
        return refuse("must be setuid root");
    }
    let known = users::users();
    let found = if who > 0 { known.named(args.at(who)) } else { known.with(me.ruid()) };
    let user = match found {
        Some(row) => row,
        None => return refuse("no such user"),
    };
    let root = me.ruid() == ROOT_UID;
    if !root && (known.number(user, users::ID) != me.ruid() || delete) {
        return refuse("only root may change another's password");
    }
    let name = known.field(user, users::NAME);
    if delete {
        return set(name, "");
    }
    let mut o = Out::to(io::STDOUT);
    write(inout o, "Changing password for {}", name);
    let _ = o.line();
    if !root {
        let hash = match shadow::hash_of(name) {
            Ok(hash) => hash,
            Err(e) => {
                error::complain("passwd", "cannot read /etc/shadow", e);
                return 1;
            }
        };
        if !hash.is_empty() {
            let old = match prompt::ask("Current password: ", false) {
                Some(old) => old,
                None => return 1,
            };
            if !password::verify(old[..], hash[..]) {
                return refuse("incorrect password");
            }
        }
    }
    let new = match prompt::ask("New password: ", false) {
        Some(new) => new,
        None => return 1,
    };
    if new.is_empty() {
        return refuse("a password cannot be empty (root: passwd -d NAME)");
    }
    let again = match prompt::ask("Retype new password: ", false) {
        Some(again) => again,
        None => return 1,
    };
    if !again[..].same(new[..]) {
        return refuse("the passwords differ");
    }
    let hash = password::hash(new[..]);
    set(name, hash[..])
}

fn set(name: [Tryte], hash: [Tryte]) -> Word {
    match shadow::set_hash(name, hash) {
        Ok(_) => {
            let _ = io::write_all(io::STDOUT, "passwd: password changed\n");
            0
        }
        Err(e) => {
            error::complain("passwd", "cannot write /etc/shadow", e);
            1
        }
    }
}

fn refuse(why: [Tryte]) -> Word {
    let mut o = Out::to(io::STDERR);
    write(inout o, "passwd: {}", why);
    let _ = o.line();
    1
}
