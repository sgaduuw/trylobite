// dropwrite MODE PATH: open PATH for append as root, then change who
// the process is and write through that same descriptor.
//   drop: give up root (user and group 7) then write
//   bounce: be uid 7 for one open call, be root again, then write

use layout::KEEP_ID;
use layout::SYS_SETGID;
use layout::SYS_SETUID;
use trystd::env;
use trystd::fs;
use trystd::io;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

fn be(call: Word, real: Word, effective: Word, saved: Word) {
    // SAFETY: neither call names memory.
    assert(unsafe { tst_sys(call, real, effective, saved, 0, 0) } == 0);
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let file = fs::append(args.at(2)).unwrap();
    if args.at(1).same("drop") {
        be(SYS_SETGID, 7, 7, 7);
        be(SYS_SETUID, 7, 7, 7);
    } else {
        be(SYS_SETUID, KEEP_ID, 7, KEEP_ID);
        let _ = fs::open("/bin/id");
        be(SYS_SETUID, KEEP_ID, 0, KEEP_ID);
    }
    io::write_all(file.fd(), "x").unwrap();
    0
}
