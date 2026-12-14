//! zerod: /dev/zero (#297). A read of it gives zeros, as many as asked
//! (up to a piece at a time); what is written to it is kept nowhere.
//! init starts it from /etc/init's `device zero /sbin/zerod`.
#![no_std]

use trystd::device;
use trystd::io;
use trynum::Word;

trystd::main!(run);

fn run() -> io::Result<()> {
    device::serve(Word::new(0o666), |buf| {
        buf.fill(0);
        buf.len()
    })
}
