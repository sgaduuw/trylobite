// zerodev: a null device whose first write takes nothing, answered 0, and
// whose later ones take all they are given (tests/test_tryst_programs.py).

use layout::IO_WRITE;
use layout::PASSED;
use trystd::device;
use trystd::ipc;
use trystd::ipc::Received;

pub fn run(_argc: Word, _argv: Word) -> Word {
    device::register(438).unwrap(); // 0o666
    let mut first = true;
    loop {
        if let Received::Call(who, _, words) = ipc::receive() {
            let op = words[0];
            let answer = if op == PASSED {
                device::give(who, 0)
            } else if op == IO_WRITE && !first {
                words[3]
            } else {
                first = first && op != IO_WRITE;
                0
            };
            ipc::reply(who, answer);
        }
    }
}
