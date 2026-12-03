//! svcask OP [text]: (OP one digit) call svcd's `svc` with operation OP
//! and no arguments, or with a buffer of 4,096 trytes when `text` is
//! given, and say what it replied (a negative one is an error number),
//! then the buffer's text, for tests/test_svctl.py: svctl only asks what
//! a well-behaved caller would, and says only the names of the status.
#![no_std]

use trystd::prelude::*;
use trystd::sys::{self, Server};

trystd::main!(run);

static SVC: Server = Server::new(b"svc\0", sys::SVC_PROTOCOL);

fn run() -> i32 {
    // A digit by hand: str::parse needs an overflow check detrytus ll lacks.
    let Some(op) = env::args().nth(1).and_then(|a| a.bytes().next()).filter(u8::is_ascii_digit) else {
        return 2;
    };
    let op = (op - b'0') as i32;
    let mut buf = vec![0u8; 4096];
    let ask = env::args().nth(2).is_some();
    let reply = match SVC.call(op, &[buf.as_mut_ptr() as i32 * ask as i32, buf.len() as i32 * ask as i32]) {
        Ok(n) => n,
        Err(e) => e.raw_os_error().unwrap_or(0),
    };
    let mut line = Line::new();
    line.str("svcask reply=").num(reply as i64);
    let mut failed = line.print().is_err();
    if ask && reply > 0 {
        let n = (reply as usize).min(buf.len());
        failed |= io::stdout().write_all(&buf[..n]).and_then(|()| io::stdout().flush()).is_err();
    }
    failed as i32
}
