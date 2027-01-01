// dirgrab PREFIX COUNT NAME: as whoever runs it, try to make each of
// PREFIX0/NAME to PREFIX<COUNT-1>/NAME (a file in a directory that may
// not be there yet, or may be private) with read and
// write, one directory after another as tar makes them, hammering each
// until its directory exists, and counting the refusals that came while
// it did. Many paths, many directories to be caught in the
// one instant between a mkdir and its chmod. Once it holds one it
// waits for /done, reads what is in it through the descriptor and says
// `dirgrab: read N`; when /done appears first it says `dirgrab: refused,
// tries N`. How tests/test_permissions.py checks that tar x makes a
// private directory private as it makes it: a file planted in it then
// is the one tar writes a private member into.

use layout::FS_OPEN;
use layout::MODE_OPEN;
use layout::O_CREAT;
use layout::O_RDWR;
use layout::SYS_CALL;
use trystd::env;
use trystd::fs;
use trystd::io;

// lib/fs.s, and lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;
extern fn fs_server() -> Word;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let prefix = args.at(1);
    let count = parse_word(args.at(2)).unwrap();
    let mut tries = 0;
    // Follow the extraction: hammer the open for one directory's file until
    // the directory is there (made, or refused to us), then the next, so
    // that the attempt is always already waiting when tar makes it.
    for n in 0..count {
        let dir = format("{}{}", prefix, n);
        let path = format("{}/{}\0", dir, args.at(3));
        loop {
            // SAFETY: path is a string ended by a 0, alive for the call.
            let fd = unsafe {
                let at = builtin::addr(path[0]) as Word;
                tst_sys(SYS_CALL, fs_server(), FS_OPEN, at, O_RDWR + O_CREAT, MODE_OPEN)
            };
            if fd >= 0 {
                while fs::stat("/done").is_err() {}
                let mut text: Vec[Tryte] = Vec::new();
                let _ = io::read_to_end(fd, inout text);
                println("dirgrab: read {}", text.len());
                return 0;
            }
            if fs::stat(dir[..]).is_ok() {
                tries += 1;
                break;
            }
        }
    }
    while fs::stat("/done").is_err() {}
    println("dirgrab: refused, tries {}", tries);
    0
}
