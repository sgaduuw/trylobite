// upper: copy standard input to standard output with a to z made A to
// Z, until the input ends; exit with 0, or with 1 if output fails. A
// filter, for the end of a pipe: hello | upper.

use trystd::io;

fn copy() -> Result[(), Word] {
    let mut buf: [Tryte; io::CHUNK] = [0; io::CHUNK];
    loop {
        let n = io::read(io::STDIN, inout buf[..])?;
        if n == 0 {
            return Ok(());
        }
        for i in 0..n {
            let t = buf[i];
            if t >= 'a' && t <= 'z' {
                buf[i] = t - ('a' - 'A');
            }
        }
        io::write_all(io::STDOUT, buf[0..n])?;
    }
}

pub fn run(argc: Word, argv: Word) -> Word {
    if copy().is_ok() { 0 } else { 1 }
}
