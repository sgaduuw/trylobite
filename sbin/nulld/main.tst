// nulld: /dev/null. What is written to it is taken whole and kept nowhere;
// a read of it is at its end at once. init starts it from /etc/init's
// `device null /sbin/nulld`.

use trystd::device;
use trystd::error;

pub fn run(_argc: Word, _argv: Word) -> Word {
    error::failed("nulld", device::serve(fn(_) 0));
    1
}
