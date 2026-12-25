// zerod: /dev/zero. A read of it gives zeros, as many as asked up to a
// piece at a time; what is written to it is kept nowhere. init starts it
// from /etc/init's `device zero /sbin/zerod`.

use trystd::device;
use trystd::error;

pub fn run(_argc: Word, _argv: Word) -> Word {
    // The buffer is zeros, and nothing writes to it.
    error::failed("zerod", device::serve(fn(buf) buf.len()));
    1
}
