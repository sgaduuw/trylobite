//! tcpmany: more connections at once than ipd used to hold (eight
//! entries). Six loopback connections from one process, all accepted
//! before any is closed: twelve entries, since each is two. A byte goes
//! over each and comes back.
#![no_std]

use trystd::net::{TcpListener, TcpStream};
use trystd::prelude::*;

trystd::main!(run);

const PORT: u16 = 7071;
const ADDR: &str = "10.0.0.2";
const N: usize = 6;

fn bad() -> io::Error {
    io::Error::from_raw(trystd::sys::E_INVAL)
}

fn run() -> io::Result<()> {
    let listener = TcpListener::bind_with_limit((ADDR, PORT), N as u32)?;
    let mut mine = Vec::new();
    let mut theirs = Vec::new();
    // Connects and accepts go one at a time, so the Nth of each are a pair.
    for _ in 0..N {
        mine.push(TcpStream::connect((ADDR, PORT))?);
        let (s, _) = listener.accept()?;
        theirs.push(s);
    }
    // All twelve are open: a byte each way over every pair.
    for (i, (c, s)) in mine.iter_mut().zip(theirs.iter_mut()).enumerate() {
        let b = b'a' + i as u8;
        c.write_all(&[b])?;
        let mut got = [0u8; 1];
        if s.read(&mut got)? != 1 || got[0] != b {
            return Err(bad());
        }
        s.write_all(&got)?;
        let mut back = [0u8; 1];
        if c.read(&mut back)? != 1 || back[0] != b {
            return Err(bad());
        }
    }
    println!("ok {N}");
    Ok(())
}
