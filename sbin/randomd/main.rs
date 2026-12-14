//! randomd: /dev/random (#297). A read of it gives random bytes, a byte
//! (0 to 255) a tryte, from the kernel's entropy source (SYS_RANDOM), as
//! trystd's random does; what is written to it is kept nowhere. init
//! starts it from /etc/init's `device random /sbin/randomd`.
#![no_std]

use trystd::io;
use trynum::Word;
use trystd::{device, random};

trystd::main!(run);

fn run() -> io::Result<()> {
    device::serve(Word::new(0o666), |buf| {
        random::fill(buf);
        buf.len()
    })
}
