// A device of /dev, served by a program of its own (docs/filesystem.md,
// Devices): sbin/nulld, sbin/zerod and sbin/randomd by `serve`, and sbin/logd,
// which answers its calls itself.
//
// init starts the program with a grant for its one name at DEV_FD, with
// which it registers. The file server checks an open of the name and passes
// it here, and the opener gets a descriptor whose reads and writes are calls
// to this process.

use ipc;
use ipc::Received;
use layout::DEV_FD;
use layout::E_BADF;
use layout::E_INVAL;
use layout::E_PERM;
use layout::FS_PROTOCOL;
use layout::IO_MKDEV;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::PASSED;
use layout::SYS_CLOSE;
use layout::SYS_GIVE;
use layout::SYS_IOCALL;
use sys::server;
use sys::tst_sys;

// Trytes a read gives at most: a caller wanting more reads again, as for a
// pipe.
const PIECE: Word = 243;
// The device's one handle.
const HANDLE: Word = 0;
const MODE: Word = 438; // 0o666, to read and write by anyone

// Serve the device for ever: a read with what `fill` puts at the start of
// the buffer it is given, which is not empty, zeros at first and as `fill`
// left it after, and how much, 0 for the end; a write by taking it all and
// keeping nothing. Comes back only if the device cannot be registered, with
// why.
pub fn serve[F: FnMut(inout [Tryte]) -> Word](inout fill: F) -> Word {
    let fs = match register(MODE) {
        Ok(fs) => fs,
        Err(e) => return e,
    };
    let mut piece: [Tryte; PIECE] = [0; PIECE];
    loop {
        // A notice says that a descriptor closed, which changes nothing here.
        if let Received::Call(who, _, words) = ipc::receive() {
            let handle = words[1];
            let size = words[3];
            if words[0] == PASSED {
                // Only the file server has checked who opens it.
                ipc::reply(who, if handle == fs { give(who, HANDLE) } else { E_PERM });
            } else if handle != HANDLE {
                ipc::reply(who, E_BADF);
            } else if words[0] == IO_WRITE && size >= 0 {
                ipc::reply(who, size);
            } else if words[0] == IO_READ {
                let want = size.max(0).min(PIECE);
                let n = if want == 0 { 0 } else { fill(inout piece[..want]) };
                if n == 0 {
                    ipc::reply(who, 0);
                } else {
                    ipc::reply_text(who, piece[..n], words[2], n);
                }
            } else {
                ipc::reply(who, E_INVAL);
            }
        }
    }
}

// Register the device with the file server, to be opened by whom the
// permission bits `mode` let: that server's process number, whose passed opens
// (PASSED) alone are to be taken, as it has checked them.
pub fn register(mode: Word) -> Result[Word, Word] {
    // SAFETY: neither call names memory. Nothing else has DEV_FD, and the
    // grant is of no more use.
    let got = unsafe { tst_sys(SYS_IOCALL, DEV_FD, IO_MKDEV, mode, 0, 0) };
    if got < 0 {
        return Err(got);
    }
    unsafe { tst_sys(SYS_CLOSE, DEV_FD, 0, 0, 0, 0) };
    server("fs\0", FS_PROTOCOL)
}

// Give process `who`, whose call this is, a descriptor for `handle` of the
// device: its number, or an error.
pub fn give(who: Word, handle: Word) -> Word {
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_GIVE, who, handle, 0, 0, 0) }
}
