// bighole FILE: make FILE 123,456,789 trytes, all but the last a hole,
// for tests/test_ls.py.

use layout::IO_LSEEK;
use layout::SEEK_SET;
use layout::SYS_IOCALL;
use trystd::env;
use trystd::fs;
use trystd::io;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

pub fn run(argc: Word, argv: Word) -> Word {
    let file = fs::create(env::args(argc, argv).at(1)).unwrap();
    // SAFETY: the call names no memory.
    let at = unsafe { tst_sys(SYS_IOCALL, file.fd(), IO_LSEEK, 123456788, SEEK_SET, 0) };
    if at == 123456788 && io::write_all(file.fd(), "x").is_ok() { 0 } else { 1 }
}
