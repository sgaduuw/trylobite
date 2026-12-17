//! svcask OP [WORD]: (OP one digit) call svcd's `svc` with operation OP
//! and say what it replied (a negative one is an error number), then, for
//! status, the buffer's text, for tests/test_svctl.py: svctl only asks
//! what a well-behaved caller would, with a name it has checked, and
//! says only the names of the status.
//!
//! With no WORD the call has no arguments. With one, the call names a
//! buffer: for status (OP 0) a buffer of 4,096 trytes for svcd to fill,
//! for every other operation WORD itself, its trytes, as a service's
//! name. `unmapped` is the exception, a status buffer at USER_TOP, the
//! first tryte past this process's memory, where svcd's copy must fail,
//! `unmapped-name` a name of 10 trytes there (a length svcd reads, so that
//! the copy fails and not the length check), and `long` a name of 300 `a`s,
//! more than a shell line of 240 can type and more than svcd reads.
#![no_std]

use trynum::Word;
use trystd::prelude::*;
use trystd::sys::{self, Server};

trystd::main!(run);

static SVC: Server = Server::new(b"svc\0", sys::SVC_PROTOCOL);

fn run() -> Word {
    // A digit by hand: str::parse needs an overflow check detrytus ll lacks.
    let Some(op) = env::args().nth(1).and_then(|a| a.bytes().next()).filter(u8::is_ascii_digit) else {
        return Word::new(2);
    };
    let op = Word::from(op - b'0');
    let word = env::args().nth(2);
    let mut buf = vec![0u8; 4096];
    let (at, size) = match word {
        None => (Word::ZERO, Word::ZERO),
        Some("unmapped") => (sys::word::USER_TOP, sys::len_w(buf.len())),
        Some("unmapped-name") => (sys::word::USER_TOP, Word::new(10)),
        Some("long") => {
            buf[..300].fill(b'a');
            (sys::len_w(buf.as_mut_ptr() as usize), Word::new(300))
        }
        Some(w) => {
            buf[..w.len()].copy_from_slice(w.as_bytes());
            let size = if op == sys::word::SVC_STATUS { buf.len() } else { w.len() };
            (sys::len_w(buf.as_mut_ptr() as usize), sys::len_w(size))
        }
    };
    let reply = match SVC.call_w(op, &[at, size]) {
        Ok(n) => n,
        Err(e) => Word::new(e.raw_os_error().unwrap_or(0).into()),
    };
    let mut line = Line::new();
    line.str("svcask reply=").emit(reply);
    let mut failed = line.print().is_err();
    if op == sys::word::SVC_STATUS && word.is_some() && reply > Word::ZERO {
        let n = reply.to_usize().unwrap_or(0).min(buf.len());
        failed |= io::stdout().write_all(&buf[..n]).and_then(|()| io::stdout().flush()).is_err();
    }
    Word::from(u8::from(failed))
}
