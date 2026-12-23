//! su [-c COMMAND] [NAME]: become user NAME (root if none) and run their
//! shell, or `sh -c COMMAND` as them, as Unix's su does. It is setuid
//! root (mode 4755): it asks for NAME's password, not echoed, and checks
//! it against /etc/shadow (trycrypto::password), unless whoever runs it
//! is root already. A user with no password cannot be become by anyone
//! else: set one with passwd first. The shell runs in the same
//! directory with USER, LOGNAME, HOME and SHELL set to NAME's. Exit with
//! the shell's code; with 1 if NAME is not a user or the password is
//! wrong.
#![no_std]

extern crate alloc;

use trycrypto::password;
use trynum::Word;
use trystd::prelude::*;
use trystd::process::Command;
use trystd::{env, users};

trystd::main!(run);

fn run() -> Word {
    let mut name = None;
    let mut command = None;
    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg {
            "-c" => match args.next() {
                Some(c) => command = Some(c),
                None => return usage(),
            },
            _ if name.is_none() && !arg.starts_with('-') => name = Some(arg),
            _ => return usage(),
        }
    }
    let name = name.unwrap_or("root");
    let Some(user) = users::user_by_name(name) else {
        Line::new().str("su: no such user: ").str(name).eprint();
        return Word::ONE;
    };
    if users::geteuid() != users::ROOT {
        Line::new().str("su: must be setuid root").eprint();
        return Word::ONE;
    }
    if users::getuid() != users::ROOT {
        // Why not is left out: the words for it are a page more.
        let Ok(hash) = users::shadow_hash(&user.name) else {
            Line::new().str("su: cannot read /etc/shadow").eprint();
            return Word::ONE;
        };
        let hash = hash.unwrap_or_default();
        if hash.is_empty() {
            Line::new().str("su: ").str(&user.name).str(" has no password; set one with passwd").eprint();
            return Word::ONE;
        }
        let Some(typed) = users::ask("Password: ", false) else {
            return Word::ONE;
        };
        if !password::verify(typed.as_bytes(), &hash) {
            Line::new().str("su: incorrect password").eprint();
            return Word::ONE;
        }
    }
    if users::become_user(&user).is_err() {
        Line::new().str("su: cannot become ").str(&user.name).eprint();
        return Word::ONE;
    }
    let shell = if user.shell.is_empty() { "/bin/sh" } else { user.shell.as_str() };
    let home = if user.home.is_empty() { "/" } else { user.home.as_str() };
    let mut cmd = Command::new(shell);
    if let Some(c) = &command {
        cmd.arg("-c").arg(c);
    }
    let status = cmd
        .env("USER", &user.name)
        .env("LOGNAME", &user.name)
        .env("HOME", home)
        .env("SHELL", shell)
        .status();
    match status {
        Ok(status) => status.code().unwrap_or(Word::ONE),
        Err(_) => {
            Line::new().str("su: cannot start ").str(shell).eprint();
            Word::ONE
        }
    }
}

fn usage() -> Word {
    Line::new().str("usage: su [-c COMMAND] [NAME]").eprint();
    Word::new(2)
}
