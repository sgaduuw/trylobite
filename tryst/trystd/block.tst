// The disk's blocks as they are on it, for root, through the file server,
// which alone may ask the disk server (docs/kernel.md, The disk).

use fs::fs_server;
use layout::BLOCK_W0;
use layout::BLOCK_WORDS;
use layout::FS_BLOCK;
use layout::PAGE;
use layout::SYS_CALL;
use layout::SYS_WINDOW;
use layout::V_BLOCK;
use sys::tst_sys;

// Whether there is a file server to ask.
pub fn served() -> bool {
    // SAFETY: it names no memory of ours.
    unsafe { fs_server() >= 0 }
}

// Room for one block: a block window of this process (docs/kernel.md, Block
// windows), which it keeps until it ends.
pub struct Window { centre: Word }

// The windows made. No program here has threads.
static mut MADE: Word = 0;

impl Window {
    // One more window, all zeros: a program may have NWIN.
    pub fn new() -> Result[Window, Word] {
        // SAFETY: the call makes a page where nothing is, and refuses a
        // window past the last. MADE is this function's alone.
        unsafe {
            let got = tst_sys(SYS_WINDOW, MADE, 0, 0, 0, 0);
            if got < 0 {
                return Err(got);
            }
            MADE += 1;
            Ok(Window { centre: V_BLOCK + PAGE * (MADE - 1) })
        }
    }

    // Read block `b` into it: E_NOBLOCK if the disk has none such, E_PERM
    // but for root.
    pub fn read(inout self, b: Word) -> Result[(), Word] {
        // SAFETY: the server writes the page around centre, all of it this
        // window's, during the call.
        let got = unsafe { tst_sys(SYS_CALL, fs_server(), FS_BLOCK, b, self.centre, 0) };
        if got != 0 { Err(got) } else { Ok(()) }
    }

    // The block's words.
    pub fn words(self) -> [Word] from self {
        // SAFETY: a window is a page mapped until the process ends, and
        // BLOCK_WORDS words of it start at BLOCK_W0 from its centre. No two
        // Windows are the same one, so only `read` changes them.
        unsafe { builtin::slice((self.centre + BLOCK_W0) as *const Word, BLOCK_WORDS) }
    }
}
