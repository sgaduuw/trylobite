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
use trystd::prelude::*;
use trystd::process::Command;
use trystd::{env, users};

trystd::main!(run);

fn run() -> i32 {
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
        return 1;
    };
    if users::geteuid() != users::ROOT {
        Line::new().str("su: must be setuid root").eprint();
        return 1;
    }
    if users::getuid() != users::ROOT {
        let hash = users::shadow_hash(&user.name).unwrap_or_default();
        if hash.is_empty() {
            Line::new().str("su: ").str(&user.name).str(" has no password; set one with passwd").eprint();
            return 1;
        }
        let Some(typed) = users::ask("Password: ", false) else {
            return 1;
        };
        if !password::verify(typed.as_bytes(), &hash) {
            Line::new().str("su: incorrect password").eprint();
            return 1;
        }
    }
    if users::become_user(&user).is_err() {
        Line::new().str("su: cannot become ").str(&user.name).eprint();
        return 1;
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
        Ok(status) => status.code().unwrap_or(1),
        Err(_) => {
            Line::new().str("su: cannot start ").str(shell).eprint();
            1
        }
    }
}

fn usage() -> i32 {
    Line::new().str("usage: su [-c COMMAND] [NAME]").eprint();
    2
}
