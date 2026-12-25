// randomd: /dev/random. A read of it gives random bytes, 0 to 255 a tryte,
// from the kernel's entropy pool; what is written to it is kept nowhere.
// init starts it from /etc/init's `device random /sbin/randomd`.

use trystd::device;
use trystd::error;
use trystd::random;

pub fn run(_argc: Word, _argv: Word) -> Word {
    error::failed("randomd", device::serve(fn(buf) {
        random::fill(inout buf);
        buf.len()
    }));
    1
}
