//! rcaller: whose call a server has received (tests/test_rust_sys.py). It
//! registers a name and runs itself as `rcaller call`, which calls it from
//! its first thread and then from a second one, and says of each call
//! whether `from` and `process` are that child's number.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::process::Command;
use trystd::sys::{self, Received};
use trystd::thread;

trystd::main!(run);

const NAME: &[u8] = b"rcaller\0";

fn run() -> io::Result<()> {
    if env::args().nth(1).is_some() {
        return call();
    }
    sys::register(NAME, Word::ONE)?;
    let mut child = Command::new("/bin/rcaller").arg("call").spawn()?;
    let mut calls = 0;
    while calls < 2 {
        let Received::Call { from, process, .. } = sys::receive() else { continue };
        sayln!("from ", Word::from(from == child.id()), " process ", Word::from(process == child.id()));
        sys::reply(from, Word::ZERO)?;
        calls += 1;
    }
    child.wait().map(|_| ())
}

/// Call the server from this thread, then from another.
fn call() -> io::Result<()> {
    static SERVER: sys::Server = sys::Server::new(NAME, 1);
    SERVER.call(Word::ZERO, &[])?;
    thread::Builder::new().spawn(|| SERVER.call(Word::ZERO, &[]).map(|_| ()))?.join()?
}
