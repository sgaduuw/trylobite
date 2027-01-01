// shadowgrab: try, as whoever runs it, to get the new /etc/shadow open for
// writing while passwd (setuid root) has it, under either name it has in
// turn, and once passwd has renamed it over /etc/shadow, write through that
// descriptor. Says
// `shadowgrab: held` if it ever got one, `shadowgrab: refused` if it was
// only ever refused one, and `shadowgrab: missed` if /etc/shadow was
// replaced and it never saw the file: how tests/test_login.py checks that
// the new shadow is never a file its caller may write.

use layout::E_ACCES;
use trystd::fs;
use trystd::io;
use trystd::process;

pub fn run(_argc: Word, _argv: Word) -> Word {
    let before = fs::stat("/etc/shadow").unwrap().ino;
    // passwd's file has its process number, one of the next after this, and
    // then the lock's name.
    let mut names: Vec[String] = Vec::new();
    for i in 1..4 {
        names.push(format("/etc/shadow.{}", process::id() + i));
    }
    names.push(String::of("/etc/shadow.lock"));
    let mut seen = false;
    loop {
        for name in names[..] {
            match fs::open_to_write(name[..]) {
                Ok(file) => {
                    // Held. Wait for passwd to rename it over /etc/shadow,
                    // then write: the descriptor was checked once, at open.
                    while names[..].any(fn(n) fs::stat(n[..]).is_ok()) {}
                    let _ = io::write_all(file.fd(), "root::\n");
                    println("shadowgrab: held");
                    return 0;
                }
                Err(e) => seen = seen || e == E_ACCES,
            }
        }
        if fs::stat("/etc/shadow").map(fn(now) now.ino != before).unwrap_or(false) {
            println("shadowgrab: {}", if seen { "refused" } else { "missed" });
            return 0;
        }
    }
}
