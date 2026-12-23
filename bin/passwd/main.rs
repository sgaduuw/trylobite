//! passwd [NAME], passwd -d NAME: change a password, as Unix's passwd.
//! It is setuid root (mode 4755), since only root may read or write
//! /etc/shadow. Anyone may change their own password, giving the old one
//! first if they have one; root may change anyone's without, and with
//! -d remove one (the user then logs in at the console without one, and
//! cannot sign in to sshd with a password). The new password is asked
//! twice, not echoed, and kept as a hash (trycrypto::password: PBKDF2 over HMAC-SHA-256, with a
//! fresh random salt). Exit with 0 once changed; with 1 if not.
#![no_std]

extern crate alloc;

use trycrypto::password;
use trynum::Word;
use trystd::prelude::*;
use trystd::{env, users};

trystd::main!(run);

fn run() -> Word {
    let mut delete = false;
    let mut name = None;
    for arg in env::args().skip(1) {
        match arg {
            "-d" => delete = true,
            _ if name.is_none() && !arg.starts_with('-') => name = Some(arg),
            _ => {
                Line::new().str("usage: passwd [NAME], passwd -d NAME").eprint();
                return Word::new(2);
            }
        }
    }
    if users::geteuid() != users::ROOT {
        Line::new().str("passwd: must be setuid root").eprint();
        return Word::ONE;
    }
    let me = users::getuid();
    let user = match &name {
        Some(n) => users::user_by_name(n),
        None => users::user_by_uid(me),
    };
    let Some(user) = user else {
        Line::new().str("passwd: no such user").eprint();
        return Word::ONE;
    };
    if me != users::ROOT && (user.uid != me || delete) {
        Line::new().str("passwd: only root may change another's password").eprint();
        return Word::ONE;
    }
    if delete {
        return done(users::set_shadow_hash(&user.name, ""));
    }
    let _ = Line::new().str("Changing password for ").str(&user.name).print();
    if me != users::ROOT {
        let hash = match users::shadow_hash(&user.name) {
            Ok(hash) => hash.unwrap_or_default(),
            Err(e) => {
                Line::new().str("passwd: cannot read /etc/shadow: ").error(&e).eprint();
                return Word::ONE;
            }
        };
        if !hash.is_empty() {
            let Some(old) = users::ask("Current password: ", false) else {
                return Word::ONE;
            };
            if !password::verify(old.as_bytes(), &hash) {
                Line::new().str("passwd: incorrect password").eprint();
                return Word::ONE;
            }
        }
    }
    let Some(new) = users::ask("New password: ", false) else {
        return Word::ONE;
    };
    if new.is_empty() {
        Line::new().str("passwd: a password cannot be empty (root: passwd -d NAME)").eprint();
        return Word::ONE;
    }
    let Some(again) = users::ask("Retype new password: ", false) else {
        return Word::ONE;
    };
    if again != new {
        Line::new().str("passwd: the passwords differ").eprint();
        return Word::ONE;
    }
    done(users::set_shadow_hash(&user.name, &password::hash(new.as_bytes())))
}

fn done(r: trystd::io::Result<()>) -> Word {
    match r {
        Ok(()) => {
            let _ = Line::new().str("passwd: password changed").print();
            Word::ZERO
        }
        Err(e) => {
            Line::new().str("passwd: cannot write /etc/shadow: ").error(&e).eprint();
            Word::ONE
        }
    }
}
