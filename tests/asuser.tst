// asuser UID GID COMMAND [ARG...]: run COMMAND as user UID in group GID
// (no supplementary groups), and exit with its code: how the tests of
// permissions become someone other than root (tests/test_permissions.py).
// It must be started as root.

use layout::SYS_SETGID;
use layout::SYS_SETUID;
use trystd::env;
use trystd::error;
use trystd::io;
use trystd::process;
use trystd::process::End;
use trystd::users;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count() < 4 {
        io::eprint("usage: asuser UID GID COMMAND [ARG...]");
        return 2;
    }
    let none: [Word; 1] = [0];
    users::set_groups(none[..0]).unwrap();
    let be = fn(call: Word, arg: Word) {
        let id = parse_word(args.at(arg)).unwrap();
        // SAFETY: neither call names memory.
        assert(unsafe { tst_sys(call, id, id, id, 0, 0) } == 0);
    };
    be(SYS_SETGID, 2);
    be(SYS_SETUID, 1);
    let mut command = String::new();
    for i in 3..args.count() {
        command.append(args.at(i));
        command.push(0);
    }
    match process::start(command[..]) {
        Ok(pid) => match process::wait(pid, false) {
            Ok(End::Exited(code)) => code,
            _ => 1,
        },
        Err(e) => {
            error::complain("asuser", args.at(3), e);
            127
        }
    }
}
