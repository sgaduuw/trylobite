// login: ask who is there, and give them their shell. It reads a name at a
// "login: " prompt and a password, not echoed, at "Password: ", checks it
// against the user's hash in /etc/shadow (trystd::password), and then
// becomes that user, goes to their home directory, sets USER, LOGNAME, HOME
// and SHELL, and runs their shell from /etc/passwd (trystd::session). It
// must start as root, which init is.
//
// A user whose hash is empty has no password: at the console the name is
// enough. A hash that is not one (`*`, `!`) opens to no password. Every
// failure says only "Login incorrect", and asks for a password even for a
// name there is no such user of.
//
// At the console (init starts it for an /etc/init line `login`) it asks
// again when the shell exits, as getty and login do on Unix; at the end of
// input (Ctrl-D at the prompt) it exits, which powers the machine off as
// the console shell's exit does.
//
// `login -s NAME` is how the console's login starts a session: it becomes
// NAME and runs the shell, and only root may (a child has all of its
// parent's ids, the saved one too, so login, which stays root for the next,
// starts the shell from a process of its own).

use layout::ROOT_UID;
use trystd::console;
use trystd::env;
use trystd::fd;
use trystd::io;
use trystd::password;
use trystd::process;
use trystd::prompt;
use trystd::session;
use trystd::shadow;
use trystd::users;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let root = users::own().euid() == ROOT_UID;
    if args.count() > 1 {
        if !args.at(1).same("-s") {
            io::eprint("usage: login");
            return 2;
        }
        if args.count() < 3 || !root {
            return 1;
        }
        let known = users::users();
        return match known.named(args.at(2)) {
            Some(user) => session::shell("login", known, user, "", true),
            None => 1,
        };
    }
    if !fd::is_open(io::STDIN) {
        // Started by init: the console's first descriptor comes as 0.
        if let Ok(con) = console::open() {
            let _ = fd::copy(con, io::STDOUT);
            let _ = fd::copy(con, io::STDERR);
        }
    }
    if !root {
        io::eprint("login: must be run as root");
        return 1;
    }
    while let Some(name) = prompt::ask("login: ", true) {
        if name.is_empty() {
            continue;
        }
        if knows_password(name[..]) {
            start(name[..]);
        } else {
            let _ = io::write_all(io::STDOUT, "Login incorrect\n");
        }
    }
    0
}

// Whether there is a user `name` and whoever is there knows its password.
fn knows_password(name: [Tryte]) -> bool {
    let there = users::users().named(name).is_some();
    let mut hash: Vec[Tryte] = Vec::new();
    if there {
        // One that cannot be read may be there, and nothing opens it.
        if let Ok(h) = shadow::hash_of(name) {
            if h.is_empty() {
                return true;
            }
            hash = h;
        }
    }
    match prompt::ask("Password: ", false) {
        Some(typed) => password::verify(typed[..], hash[..]) && there,
        None => false,
    }
}

// Run user `name`'s session, and wait for it.
fn start(name: [Tryte]) {
    let mut args: Vec[Tryte] = Vec::of("/bin/login\0-s\0");
    args.append(name);
    args.push(0);
    if process::run(args[..]).is_err() {
        io::eprint("login: cannot start a session");
    }
}
