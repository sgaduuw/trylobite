// nologin: the shell of an account nobody logs in to, such as a
// service's (_dhcp, _httpd): says so on standard output and exits with
// 1, as BSD's nologin does, so login, su and sshd start no session.

use trystd::io;

pub fn run(argc: Word, argv: Word) -> Word {
    let mut out = io::Out::to(io::STDOUT);
    out.str("This account is currently not available.");
    let _ = out.line(); // the answer is the same with nowhere to say it
    1
}
