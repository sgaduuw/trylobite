// The console server (servers/consd/consd.s): a descriptor for the
// console, for a program whose standard input is something else, and its
// foreground. As crates/trystd's console has it.

use layout::CN_FOREGROUND;
use layout::CN_KEYS;
use layout::CN_OPEN;
use layout::CONSOLE_PROTOCOL;
use layout::NO_FOREGROUND;
use layout::SYS_CALL;
use sys::server;
use sys::tst_sys;

// A new descriptor for the console, open until the program ends.
pub fn open() -> Result[Word, Word] {
    call(CN_OPEN, 0)
}

// Give the console to nobody, so that Ctrl-C and Ctrl-Z reach whoever
// reads it as keys.
pub fn free_keys() -> Result[(), Word] {
    call(CN_FOREGROUND, NO_FOREGROUND)?;
    Ok(())
}

// Give the console to the group of `pid`, a child: Ctrl-C ends it and
// Ctrl-Z stops it.
pub fn set_foreground(pid: Word) -> Result[(), Word] {
    call(CN_FOREGROUND, pid)?;
    Ok(())
}

// Give it to the group of `pid`, with Ctrl-C and Ctrl-Z as keys: a shell
// at its prompt.
pub fn set_foreground_keys(pid: Word) -> Result[(), Word] {
    call(CN_KEYS, pid)?;
    Ok(())
}

// The console server's call `op`, none of which takes an address.
fn call(op: Word, a: Word) -> Result[Word, Word] {
    let pid = server("console\0", CONSOLE_PROTOCOL)?;
    // SAFETY: the call names no memory.
    let got = unsafe { tst_sys(SYS_CALL, pid, op, a, 0, 0) };
    if got < 0 { Err(got) } else { Ok(got) }
}
