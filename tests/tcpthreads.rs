//! tcpthreads: threads of one process each waiting in a TCP read at
//! once, on a looped link. ipd keeps one held call per calling thread
//! (held.rs), so three reads wait together and are answered, in the
//! reverse of the order they began, each its own. First three client
//! threads read what main, accepting, writes to their connections; then
//! three server threads read accepted connections that main, the client
//! side, writes to. Three connections at a time: each takes two of ipd's
//! TCP entries.
#![no_std]

use trystd::net::{TcpListener, TcpStream};
use trystd::prelude::*;

trystd::main!(run);

const PORT: u16 = 7070;
const ADDR: &str = "10.0.0.2";
const N: usize = 3;

fn text(i: usize) -> String {
    format!("to {i}\n")
}

/// Read the whole of one message, up to the newline.
fn line(s: &mut TcpStream) -> io::Result<String> {
    let mut got = Vec::new();
    let mut b = [0u8; 1];
    while s.read(&mut b)? == 1 {
        got.push(b[0]);
        if b[0] == b'\n' {
            break;
        }
    }
    String::from_utf8(got).map_err(|_| io::Error::from_raw(trystd::sys::E_INVAL))
}

/// Print what the threads read, in thread order, then ok.
fn report(texts: &[String]) {
    for t in texts {
        print!("{t}");
    }
    println!("ok");
}

fn run() -> io::Result<()> {
    let listener = TcpListener::bind((ADDR, PORT))?;

    // Clients wait in reads, main accepts and answers.
    let mut clients = Vec::new();
    for i in 1..=N {
        clients.push(thread::spawn(move || -> io::Result<String> {
            let mut s = TcpStream::connect((ADDR, PORT))?;
            // Who this is, as the accepts come in no order of ours.
            s.write_all(format!("{i}\n").as_bytes())?;
            let got = line(&mut s)?;
            if got != text(i) {
                return Err(io::Error::from_raw(trystd::sys::E_INVAL));
            }
            Ok(got)
        }));
    }
    let mut accepted = Vec::new();
    for _ in 0..N {
        let (mut s, _) = listener.accept()?;
        let who: usize = line(&mut s)?
            .trim_end()
            .parse()
            .map_err(|_| io::Error::from_raw(trystd::sys::E_INVAL))?;
        accepted.push((who, s));
    }
    for (who, s) in accepted.iter_mut().rev() {
        s.write_all(text(*who).as_bytes())?;
    }
    let mut texts = Vec::new();
    for c in clients {
        texts.push(c.join()??);
    }
    report(&texts);
    drop(accepted);

    // Servers wait in reads, main, the client side, answers. Connects
    // and accepts go one at a time, so the Nth of each are a pair.
    let mut mine = Vec::new();
    let mut servers = Vec::new();
    for i in 1..=N {
        mine.push(TcpStream::connect((ADDR, PORT))?);
        let (mut s, _) = listener.accept()?;
        servers.push(thread::spawn(move || -> io::Result<String> {
            let got = line(&mut s)?;
            if got != text(i) {
                return Err(io::Error::from_raw(trystd::sys::E_INVAL));
            }
            Ok(got)
        }));
    }
    for (i, s) in mine.iter_mut().enumerate().rev() {
        s.write_all(text(i + 1).as_bytes())?;
    }
    let mut texts = Vec::new();
    for s in servers {
        texts.push(s.join()??);
    }
    report(&texts);
    Ok(())
}
