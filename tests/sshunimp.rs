//! sshunimp USER PASSWORD: sign in to sbin/sshd on this machine
//! (10.0.0.2) with a password, send two messages it does not know, and
//! say the number each SSH_MSG_UNIMPLEMENTED it answers names
//! (tests/test_ssh.py). RFC 4253 11.4: the sequence number of the packet
//! refused, not its message type (#259).
#![no_std]

extern crate alloc;

use alloc::sync::Arc;
use trynum::Word;
use trystd::net::{Ipv4Addr, SocketAddrV4, TcpStream};
use trystd::prelude::*;
use tryssh::msg::*;
use tryssh::transport::{self, Receiver, Session};
use tryssh::wire::{Reader, Writer};

trystd::main!(run);

const STACK: usize = 177_147;
/// Message types sshd does not know: from the range RFC 4250 4.1.2 keeps
/// for local extensions, and far from the sequence numbers they get.
const UNKNOWN: [u8; 2] = [199, 198];

fn run() -> Word {
    thread::with_stack(STACK, main_stack)
}

fn main_stack() -> Word {
    match try_it() {
        Ok(()) => Word::ZERO,
        Err(e) => {
            Line::new().str("sshunimp: ").error(&e).eprint();
            Word::new(1)
        }
    }
}

fn try_it() -> io::Result<()> {
    let mut args = env::args().skip(1);
    let (Some(user), Some(password)) = (args.next(), args.next()) else {
        return Err(transport::error("usage: sshunimp USER PASSWORD"));
    };
    let to = SocketAddrV4::new_w(Ipv4Addr::new(10, 0, 0, 2), Word::new(22)).ok_or(transport::error("bad port"))?;
    let stream = TcpStream::connect(to)?;
    let (Session { mut tx, mut rx, .. }, _) = transport::client(Arc::new(stream))?;
    let mut w = Writer::msg(SERVICE_REQUEST);
    w.string(b"ssh-userauth");
    tx.send(&w.0)?;
    if rx.next()?[0] != SERVICE_ACCEPT {
        return Err(transport::error("no user authentication"));
    }
    let mut w = Writer::msg(USERAUTH_REQUEST);
    w.string(user.as_bytes()).string(b"ssh-connection").string(b"password").bool(false);
    w.string(password.as_bytes());
    tx.send(&w.0)?;
    loop {
        match rx.next()?[0] {
            USERAUTH_SUCCESS => break,
            EXT_INFO | USERAUTH_BANNER => {}
            _ => return Err(transport::error("not signed in")),
        }
    }
    for t in UNKNOWN {
        tx.send(&[t])?;
        let seq = unimplemented(&mut rx)?;
        sayln!("type ", Word::from(t), " unimplemented ", seq);
    }
    transport::disconnect(&mut tx, DISCONNECT_BY_APPLICATION, "done");
    Ok(())
}

/// The number the next SSH_MSG_UNIMPLEMENTED names: `next` drops them, so
/// read packets as they come.
fn unimplemented(rx: &mut Receiver) -> io::Result<usize> {
    loop {
        let p = rx.packet()?;
        if p.first() == Some(&UNIMPLEMENTED) {
            return Ok(Reader::new(&p[1..]).u32()?.to_usize());
        }
    }
}
