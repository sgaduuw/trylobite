// whoami: say the name of the user this process runs as (its effective
// id), from /etc/passwd, on standard output, as Unix's whoami does.
// Exit with 0; with 1 if the id has no name there (said on standard
// error, with the number) or output fails.

use trystd::io;
use trystd::io::Out;
use trystd::users;

pub fn run(_argc: Word, _argv: Word) -> Word {
    let uid = users::own().euid();
    let known = users::users();
    match known.with(uid) {
        Some(row) => {
            let mut out = Out::to(io::STDOUT);
            out.str(known.field(row, users::NAME));
            if out.line().is_ok() { 0 } else { 1 }
        }
        None => {
            let mut out = Out::to(io::STDERR);
            write(inout out, "whoami: cannot find name for user ID {}", uid);
            let _ = out.line();
            1
        }
    }
}
