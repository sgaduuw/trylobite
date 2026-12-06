//! whoami: say the name of the user this process runs as (its effective
//! id), from /etc/passwd, on standard output, as Unix's whoami does.
//! Exit with 0; with 1 if the id has no name there (said on standard
//! error, with the number) or output fails.
#![no_std]

use trystd::prelude::*;
use trystd::users;

trystd::main!(run);

fn run() -> i32 {
    let uid = users::geteuid();
    match users::user_by_uid(uid) {
        Some(u) => Line::new().str(&u.name).print().is_err() as i32,
        None => {
            Line::new().str("whoami: cannot find name for user ID ").num(uid as i64).eprint();
            1
        }
    }
}
