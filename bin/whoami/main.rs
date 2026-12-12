//! whoami: say the name of the user this process runs as (its effective
//! id), from /etc/passwd, on standard output, as Unix's whoami does.
//! Exit with 0; with 1 if the id has no name there (said on standard
//! error, with the number) or output fails.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::users;

trystd::main!(run);

fn run() -> Word {
    let uid = users::geteuid_w();
    match users::user_by_uid_w(uid) {
        Some(u) => Word::from(u8::from(Line::new().str(&u.name).print().is_err())),
        None => {
            esayln!("whoami: cannot find name for user ID ", uid);
            Word::ONE
        }
    }
}
