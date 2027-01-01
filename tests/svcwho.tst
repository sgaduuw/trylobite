// svcwho LABEL: say who this process is, for tests/test_svcd.py: its
// user and group ids (real, effective, saved), its supplementary
// groups, whether it could become root again, and its environment, on
// one line of standard output, then exit with 0.

use layout::SYS_SETUID;
use trystd::env;
use trystd::io;
use trystd::users;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let c = users::own();
    let mut line = String::new();
    write(inout line, "svcwho {}", if argc > 1 { args.at(1) } else { "" });
    write(inout line, " uid={},{},{}", c.ruid(), c.euid(), c.suid());
    write(inout line, " gid={},{},{} groups=", c.rgid(), c.egid(), c.sgid());
    for i in c.groups().indices() {
        write(inout line, "{}{}", if i > 0 { "," } else { "" }, c.groups()[i]);
    }
    // SAFETY: the call names no memory.
    let root = unsafe { tst_sys(SYS_SETUID, 0, 0, 0, 0, 0) } == 0;
    write(inout line, " root={} env=", if root { "became" } else { "refused" });
    let vars = env::vars();
    for i in 0..vars.count() {
        write(inout line, "{}{}", if i > 0 { ";" } else { "" }, vars.at(i));
    }
    line.append("\n");
    io::write_all(io::STDOUT, line[..]).unwrap();
    0
}
