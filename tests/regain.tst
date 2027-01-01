// regain: whether an id of root's this process still has lets it be root
// again, as a saved one would.

use layout::KEEP_ID;
use layout::SYS_SETGID;
use layout::SYS_SETUID;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

pub fn run(_argc: Word, _argv: Word) -> Word {
    // SAFETY: neither call names memory.
    let gid = unsafe { tst_sys(SYS_SETGID, KEEP_ID, 0, KEEP_ID, 0, 0) } == 0;
    let uid = unsafe { tst_sys(SYS_SETUID, KEEP_ID, 0, KEEP_ID, 0, 0) } == 0;
    println("gid {}, uid {}", if gid { "kept" } else { "gone" }, if uid { "kept" } else { "gone" });
    0
}
