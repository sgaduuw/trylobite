// tstrandom: random bytes from the kernel's entropy pool, for
// tests/test_random.py: a draw ("first"), then, after a line of input
// and over a second (when the pool reseeds, taking up the interrupts
// that line brought), another ("second"), and 1,024 bytes ("many") to
// look at as a whole. Each is a name and the hex of its bytes.

use trystd::io;
use trystd::io::Out;
use trystd::random;
use trystd::time;

fn draw(name: [Tryte], inout bytes: [Tryte]) {
    random::fill(inout bytes);
    let mut out = Out::to(io::STDOUT);
    out.str(name);
    out.put(' ');
    for b in bytes {
        let digits = "0123456789abcdef";
        out.put(digits[b as Word / 16]);
        out.put(digits[b as Word % 16]);
    }
    out.line().unwrap();
}

pub fn run(_argc: Word, _argv: Word) -> Word {
    let mut few: [Tryte; 16] = [0; 16];
    let mut many: [Tryte; 1024] = [0; 1024];
    draw("first", inout few[..]);
    io::read(io::STDIN, inout many[..]).unwrap(); // a line, as the console gives them
    time::sleep_nanos(1100000000);
    draw("second", inout few[..]);
    draw("many", inout many[..]);
    0
}
