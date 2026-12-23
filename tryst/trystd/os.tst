// What the kernel reports about the machine, as crates/trystd's os has it.

use io::Out;
use layout::SI_FREE;
use layout::SI_HARTS;
use layout::SI_PAGES;
use layout::SI_PROCS;
use layout::SI_RELEASE;
use layout::SI_TIME;
use layout::SI_TIMEH;
use layout::SYSINFO;
use layout::SYS_INFO;
use layout::SYS_LOG;
use sys::length;
use sys::tst_sys;
use sys::tst_sys2;

// The machine as it is at one moment.
pub struct Info { words: [Word; SYSINFO / 3] }

pub fn info() -> Info {
    let mut w: [Word; SYSINFO / 3] = [0; SYSINFO / 3];
    // SAFETY: the kernel writes SYSINFO trytes, from the first of the word
    // at this address: all of w, which is this call's alone. It fails
    // only for a bad address.
    unsafe { tst_sys(SYS_INFO, builtin::addr_mut(w[0]) as Word, 0, 0, 0, 0) };
    Info { words: w }
}

impl Info {
    // Ticks since boot.
    pub fn time(self) -> DWord {
        // The high word counts 3^27s.
        self.words[SI_TIMEH / 3] as DWord * 7625597484987 + self.words[SI_TIME / 3] as DWord
    }

    // Pages of memory the kernel uses, and those of them free.
    pub fn pages(self) -> Word { self.words[SI_PAGES / 3] }
    pub fn free_pages(self) -> Word { self.words[SI_FREE / 3] }

    // Processes there are, zombies and threads included.
    pub fn processes(self) -> Word { self.words[SI_PROCS / 3] }

    pub fn harts(self) -> Word { self.words[SI_HARTS / 3] }

    // The kernel's version, such as 0.1.0.
    pub fn release(self) -> [Tryte] from self {
        // SAFETY: the kernel left a string there, of at most RELEASE_MAX code
        // points and its 0, all within words.
        unsafe {
            let at = builtin::addr(self.words[0]) as Word + SI_RELEASE;
            builtin::slice(at as *const Tryte, length(at))
        }
    }
}

// Read the kernel's log into `buf`, which is not empty, from the `start`th
// code point it ever printed (the oldest it keeps, if that one is gone):
// how many it gave, 0 once it has given all, and where the next read
// starts.
pub fn read_log(inout buf: [Tryte], start: Word) -> Result[(Word, Word), Word] {
    let most = buf.len();
    let mut more: [Word; 2] = [0; 2];
    // SAFETY: the kernel writes at most that many trytes from buf's first,
    // and the rest of its answer goes to both words of more; both are this
    // call's alone.
    let n = unsafe {
        let to = builtin::addr_mut(buf[0]) as Word;
        tst_sys2(SYS_LOG, to, most, start, builtin::addr_mut(more[0]) as Word)
    };
    if n < 0 { Err(n) } else { Ok((n, more[0])) }
}
