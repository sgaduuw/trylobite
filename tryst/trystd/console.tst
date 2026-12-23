// The console server (servers/consd/consd.s): a descriptor for the
// console, for a program whose standard input is something else, and its
// foreground. As crates/trystd's console has it.

use layout::CN_FOREGROUND;
use layout::CN_OPEN;
use layout::CONSOLE_PROTOCOL;
use layout::E_NOPROC;
use layout::LOOKUP_NOW;
use layout::NO_FOREGROUND;
use layout::SYS_CALL;
use layout::SYS_LOOKUP;
use sys::tst_sys;
use sys::tst_sys2;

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

// The console server's call `op`, neither of which takes an address.
fn call(op: Word, a: Word) -> Result[Word, Word] {
    let name = "console\0";
    let mut version: [Word; 2] = [0; 2];
    // SAFETY: the kernel reads the string, which is static and ends with a
    // 0, and the rest of its answer goes to both words of version, which is
    // this call's alone. The console server's call names no memory.
    let got = unsafe {
        let at = builtin::addr(name[0]) as Word;
        let pid = tst_sys2(SYS_LOOKUP, at, LOOKUP_NOW, 0, builtin::addr_mut(version[0]) as Word);
        if pid < 0 || version[0] != CONSOLE_PROTOCOL {
            return Err(E_NOPROC);
        }
        tst_sys(SYS_CALL, pid, op, a, 0, 0)
    };
    if got < 0 { Err(got) } else { Ok(got) }
}
