// su [-c COMMAND] [NAME]: become user NAME (root if none) and run their
// shell, or `sh -c COMMAND` as them, as Unix's su does. It is setuid root
// (mode 4755): it asks for NAME's password, not echoed, and checks it
// against /etc/shadow (trystd::password), unless whoever runs it is root
// already. A user with no password cannot be become by anyone else: set
// one with passwd first. The shell runs in the same directory with USER,
// LOGNAME, HOME and SHELL set to NAME's (trystd::session). Exit with the
// shell's code; with 1 if NAME is not a user or the password is wrong.

use layout::ROOT_UID;
use trystd::env;
use trystd::io;
use trystd::io::Out;
use trystd::password;
use trystd::prompt;
use trystd::session;
use trystd::shadow;
use trystd::users;

fn usage() -> Word {
    io::eprint("usage: su [-c COMMAND] [NAME]");
    2
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut name: Vec[Tryte] = Vec::new();
    let mut command: Vec[Tryte] = Vec::new(); // the shell's arguments
    let mut named = false;
    let mut i = 1;
    while i < args.count() {
        let arg = args.at(i);
        if arg.same("-c") {
            i += 1;
            if i == args.count() {
                return usage();
            }
            command = Vec::of("-c\0");
            command.append(args.at(i));
            command.push(0);
        } else if named || arg.len() > 0 && arg[0] == '-' {
            return usage();
        } else {
            name = Vec::of(arg);
            named = true;
        }
        i += 1;
    }
    if !named {
        name = Vec::of("root");
    }
    let known = users::users();
    let user = match known.named(name[..]) {
        Some(row) => row,
        None => {
            let mut o = Out::to(io::STDERR);
            write(inout o, "su: no such user: {}", name[..]);
            let _ = o.line();
            return 1;
        }
    };
    let me = users::own();
    if me.euid() != ROOT_UID {
        return refuse("must be setuid root");
    }
    if me.ruid() != ROOT_UID {
        let hash = match shadow::hash_of(name[..]) {
            Ok(hash) => hash,
            Err(_) => return refuse("cannot read /etc/shadow"),
        };
        if hash.is_empty() {
            let mut o = Out::to(io::STDERR);
            write(inout o, "su: {} has no password; set one with passwd", name[..]);
            let _ = o.line();
            return 1;
        }
        let typed = match prompt::ask("Password: ", false) {
            Some(typed) => typed,
            None => return 1,
        };
        if !password::verify(typed[..], hash[..]) {
            return refuse("incorrect password");
        }
    }
    session::shell("su", known, user, command[..], false)
}

fn refuse(why: [Tryte]) -> Word {
    let mut o = Out::to(io::STDERR);
    write(inout o, "su: {}", why);
    let _ = o.line();
    1
}
