//! nologin: the shell of an account nobody logs in to, such as a
//! service's (_dhcp, _httpd): says so on standard output and exits with
//! 1, as BSD's nologin does, so login, su and sshd start no session.
#![no_std]

use trystd::prelude::*;
use trynum::Word;

trystd::main!(run);

fn run() -> Word {
    sayln!("This account is currently not available.");
    Word::ONE
}
