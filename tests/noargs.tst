// noargs: run printenv with no arguments at all, not even its name, as
// no shell does, for tests/test_tryst_programs.py. Exit as it does.

use layout::FS_SPAWN;
use layout::SYS_CALL;
use trystd::process;
use trystd::process::End;

// lib/fs.s, and lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;
extern fn fs_server() -> Word;

pub fn run(_argc: Word, _argv: Word) -> Word {
    let path = "/bin/printenv\0";
    // SAFETY: the server reads the path, a static string ended by a 0, and no
    // tryte of the arguments, of which there are none.
    let pid = unsafe {
        tst_sys(SYS_CALL, fs_server(), FS_SPAWN, builtin::addr(path[0]) as Word, 0, 0)
    };
    match process::wait(pid, false) {
        Ok(End::Exited(code)) => code,
        _ => 1,
    }
}
