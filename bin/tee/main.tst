// tee [-a] FILE...: standard input to standard output and to each FILE
// as well, made or emptied first (appended to with -a), as Unix's tee.
// A FILE that cannot be opened or written is said on standard error and
// left out, and the exit code is then 1.

use trystd::env;
use trystd::env::Args;
use trystd::error;
use trystd::fs;
use trystd::fs::File;
use trystd::io;

// A FILE still written to, and which argument named it.
struct To { arg: Word, file: File }

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut first = 1;
    while first < args.count() && args.at(first).same("-a") {
        first += 1;
    }
    let mut code = 0;
    let mut files: Vec[To] = Vec::new();
    for i in first..args.count() {
        match if first > 1 { fs::append(args.at(i)) } else { fs::create(args.at(i)) } {
            Ok(file) => files.push(To { arg: i, file: file }),
            Err(e) => {
                error::complain("tee", args.at(i), e);
                code = 1;
            }
        }
    }
    match copy(args, files) {
        Ok(whole) => if whole { code } else { 1 },
        Err(_) => 1,
    }
}

// Copy standard input to standard output and to `files`: whether every one
// of them took it all. Err when standard output or input fails.
fn copy(args: Args, sink mut files: Vec[To]) -> Result[bool, Word] {
    let mut whole = true;
    let mut buf: [Tryte; io::COPY_CHUNK] = [0; io::COPY_CHUNK];
    loop {
        let n = match io::read(io::STDIN, inout buf[..]) {
            Ok(n) => n,
            Err(e) => {
                error::failed("tee", e);
                return Err(e);
            }
        };
        if n == 0 {
            return Ok(whole);
        }
        io::write_all(io::STDOUT, buf[..n])?;
        let mut k = 0;
        while k < files.len() {
            match io::write_all(files[k].file.fd(), buf[..n]) {
                Ok(_) => k += 1,
                Err(e) => {
                    error::complain("tee", args.at(files[k].arg), e);
                    files.remove(k); // which closes it
                    whole = false;
                }
            }
        }
    }
}
