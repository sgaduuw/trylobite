//! login [-r]: ask who is there, and give them their shell. It reads a
//! name at a "login: " prompt and a password, not echoed, at
//! "Password: ", checks the password against the user's hash in
//! /etc/shadow (trycrypto::password: PBKDF2 over HMAC-SHA-256, from the
//! RustCrypto crates), and then becomes that user (their groups, group
//! id and user id), goes to their home directory, sets USER, LOGNAME,
//! HOME and SHELL, and runs their shell from /etc/passwd. It must start
//! as root, which init and telnetd are.
//!
//! A user whose hash is empty has no password: at the console the name
//! is enough, but with -r (remote: telnetd starts login so) such a user
//! may not log in at all. A hash that is not one (`*`, `!`) opens to no
//! password. Every failure says only "Login incorrect", and asks for a
//! password even for a name there is no such user of.
//!
//! At the console (init starts it for an /etc/init line `login`) it asks
//! again when the shell exits, as getty and login do on Unix; at the end
//! of input (Ctrl-D at the prompt) it exits, which powers the machine
//! off as the console shell's exit does. With -r it exits with the
//! shell, which ends the connection, and after three failures.
//!
//! `login -s NAME` is how the console's login starts a session: it
//! becomes NAME and runs the shell, and only root may (a child has all
//! of its parent's ids, the saved one too, so login, which stays root
//! for the next, starts the shell from a process of its own).
#![no_std]

extern crate alloc;

use trycrypto::password;
use trynum::Word;
use trystd::prelude::*;
use trystd::process::Command;
use trystd::{console, env, fs, sys, users};

trystd::main!(run);

/// Tries a remote login has.
const TRIES: usize = 3;

fn run() -> Word {
    let mut remote = false;
    let mut args = env::args().skip(1);
    while let Some(arg) = args.next() {
        match arg {
            "-r" => remote = true,
            "-s" => {
                // A session of the console's login: root's to start.
                let name = args.next().unwrap_or("");
                return match users::user_by_name(name) {
                    Some(user) if users::geteuid_w() == users::ROOT_W => shell(&user),
                    _ => Word::ONE,
                };
            }
            _ => {
                Line::new().str("usage: login [-r]").eprint();
                return Word::new(2);
            }
        }
    }
    if !fs::is_open_w(sys::word::STDIN) {
        // Started by init: the console's first descriptor comes as 0.
        if let Ok(con) = console::open() {
            let con = con.into_raw_w();
            let _ = fs::dup2_w(con, sys::word::STDOUT);
            let _ = fs::dup2_w(con, sys::word::STDERR);
        }
    }
    if users::geteuid_w() != users::ROOT_W {
        Line::new().str("login: must be run as root").eprint();
        return Word::ONE;
    }
    let mut failed = 0;
    loop {
        let Some(name) = users::ask("login: ", true) else {
            return Word::ZERO;
        };
        if name.is_empty() {
            continue;
        }
        match check(&name, remote) {
            Some(user) => {
                let code = session(&user, remote);
                if remote {
                    return code;
                }
                failed = 0;
            }
            None => {
                let _ = Line::new().str("Login incorrect").print();
                failed += 1;
                if remote && failed >= TRIES {
                    return Word::ONE;
                }
            }
        }
    }
}

/// The user `name` is, if they know its password.
fn check(name: &str, remote: bool) -> Option<users::User> {
    let user = users::user_by_name(name);
    let hash = user.as_ref().and_then(|u| users::shadow_hash(&u.name)).unwrap_or_default();
    if hash.is_empty() && user.is_some() {
        // No password: enough at the console, never from afar.
        return if remote { None } else { user };
    }
    let typed = users::ask("Password: ", false)?;
    let good = password::verify(typed.as_bytes(), &hash);
    if good { user } else { None }
}

/// Run `user`'s shell as them, and wait for it: its exit code. At the
/// console, where login carries on as root for the next, a process of
/// its own (`login -s NAME`) becomes the user and runs the shell, since
/// a child inherits all of its parent's ids, the saved one too; with -r
/// login is done once the shell is, so it becomes the user itself.
fn session(user: &users::User, remote: bool) -> Word {
    if remote {
        return shell(user);
    }
    match Command::new("/bin/login").arg("-s").arg(&user.name).spawn() {
        Ok(mut child) => match child.wait() {
            Ok(status) => status.code_w().unwrap_or(Word::ONE),
            Err(_) => Word::ONE,
        },
        Err(_) => {
            Line::new().str("login: cannot start a session").eprint();
            Word::ONE
        }
    }
}

/// Become `user` for good and run their shell in their home: its exit
/// code.
fn shell(user: &users::User) -> Word {
    let home = if user.home.is_empty() { "/" } else { user.home.as_str() };
    let shell = if user.shell.is_empty() { "/bin/sh" } else { user.shell.as_str() };
    if users::become_user(user).is_err() {
        Line::new().str("login: cannot become ").str(&user.name).eprint();
        return Word::ONE;
    }
    if env::set_current_dir(home).is_err() {
        let _ = env::set_current_dir("/");
    }
    let status = Command::new(shell)
        .env("USER", &user.name)
        .env("LOGNAME", &user.name)
        .env("HOME", home)
        .env("SHELL", shell)
        .status();
    match status {
        Ok(status) => status.code_w().unwrap_or(Word::ONE),
        Err(_) => {
            Line::new().str("login: cannot start ").str(shell).eprint();
            Word::ONE
        }
    }
}
