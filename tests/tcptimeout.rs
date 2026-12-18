//! tcptimeout: IO_TIMEOUT, a connection's time limits, on a looped link
//! (docs/kernel.md, The network). A read with a limit that sees no data
//! times out and leaves the connection as it was; a write with a limit
//! whose peer stops reading answers how much went in, then times out,
//! while one whose peer keeps reading goes on past its limit, as each
//! part that goes in starts the wait again; a negative limit, or
//! IO_TIMEOUT to a server that does not know it, is refused; and a limit
//! taken away waits for ever again. One line per check, then ok.
//!
//! A limit counts ticks of the time CSR, a microsecond each by
//! convention but steps of the machine (trystd's time), which ipd's own
//! work spends too: sending one window of segments takes about a million
//! ticks on this link, so a limit shorter than that can pass before ipd
//! sees an acknowledgement that is already on its way.
#![no_std]

use trynum::{DWord, Word};
use trystd::net::{TcpListener, TcpStream};
use trystd::prelude::*;
use trystd::sys::{self, word};
use trystd::time::Duration;

trystd::main!(run);

const AT: &str = "10.0.0.2:7072";
/// More than the two rings of a looped connection hold, the writer's
/// and the reader's (ipd's TBUF each), so the write waits.
const BIG: usize = 400_000;
/// Partial writes after the first before one must time out.
const TRIES: usize = 4;
/// The write limit while the peer reads: well over the ticks ipd spends
/// sending a window (about 1,000,000 before ISA 0.15's block copies,
/// less since).
const DRAIN_LIMIT: Duration = Duration::from_secs(Word::new(2));
/// What the reader takes at a time, and the ticks it waits after each:
/// a quarter of DRAIN_LIMIT, so each part of the write goes in well
/// within the limit. The write ends only once all but what the two
/// rings hold has been read, at least 12 pieces and their pauses, some
/// 6,000,000 ticks (6,350,000 measured), three limits, however fast ipd
/// moves them. Ticks, as the limit counts.
const PIECE: usize = 19_683;
const PACE: Word = Word::new(500_000);

/// A check that did not come out as it should: the program fails.
fn wrong(what: &str) -> io::Error {
    esayln!("tcptimeout: ", what);
    io::Error::from_raw_w(word::E_INVAL)
}

/// A connection to the listener, and its accepted end.
fn pair(listener: &TcpListener) -> io::Result<(TcpStream, TcpStream)> {
    let client = TcpStream::connect(AT)?;
    let (server, _) = listener.accept()?;
    Ok((client, server))
}

fn timed_out<T>(r: &io::Result<T>) -> bool {
    matches!(r, Err(e) if e.kind() == io::ErrorKind::TimedOut)
}

/// IO_TIMEOUT on descriptor `fd` itself, as the kernel takes it.
fn raw_timeout(fd: Word, read: Word, write: Word) -> Word {
    sys::call_w(word::SYS_IOCALL, &[fd, word::IO_TIMEOUT, read, write])
}

fn run() -> io::Result<()> {
    let listener = TcpListener::bind(AT)?;
    let (mut client, mut server) = pair(&listener)?;
    let mut b = [0u8; 1];

    // read: nothing comes in time; what comes later is still read.
    let limit = Some(Duration::from_millis(Word::new(200)));
    client.set_read_timeout(limit)?;
    if client.read_timeout()? != limit || client.write_timeout()?.is_some() {
        return Err(wrong("read_timeout"));
    }
    if !timed_out(&client.read(&mut b)) {
        return Err(wrong("read did not time out"));
    }
    sayln!("read timed out");
    server.write_all(b"x")?;
    if client.read(&mut b)? != 1 {
        return Err(wrong("read after"));
    }
    sayln!("read after: ", &b);

    // write: the peer never reads, so some goes in, then none. How much
    // each write gets in depends on how far the writer's ring has drained
    // into the reader's when its limit passes (a lost segment waits an
    // RTO), so writes go on, each partial, until one times out: the two
    // rings hold less than BIG, so a few do.
    let (mut writer, _deaf) = pair(&listener)?;
    writer.set_write_timeout(Some(Duration::from_millis(Word::new(300))))?;
    let big = vec![0u8; BIG];
    let partial = |r: io::Result<usize>| matches!(r, Ok(n) if 0 < n && n < BIG);
    if !partial(writer.write(&big)) {
        return Err(wrong("write was not partial"));
    }
    sayln!("write partial");
    let mut tries = 0;
    loop {
        let r = writer.write(&big);
        if timed_out(&r) {
            break;
        }
        tries += 1;
        if !partial(r) || tries == TRIES {
            return Err(wrong("write did not time out"));
        }
    }
    sayln!("write timed out");

    // drain: the peer reads all it gets, a piece at a time with a pause
    // after each, so the write goes on for several limits, every part
    // that goes in starting the wait again. The pauses, not ipd's speed,
    // make it last; one that ended within a single limit would show
    // nothing.
    let (mut writer, reader) = pair(&listener)?;
    writer.set_write_timeout(Some(DRAIN_LIMIT))?;
    let drain = thread::spawn(move || -> io::Result<usize> {
        let (mut reader, mut got) = (reader, 0);
        let mut buf = vec![0u8; PIECE];
        loop {
            match reader.read(&mut buf)? {
                0 => return Ok(got),
                n => got += n,
            }
            thread::sleep_ticks_w(PACE);
        }
    });
    let start = sys::ticks_w();
    if writer.write(&big)? != BIG {
        return Err(wrong("write to a reader stopped"));
    }
    if sys::ticks_w() - start <= DWord::from(DRAIN_LIMIT.as_secs()) * DWord::from(Word::new(1_000_000)) {
        return Err(wrong("write to a reader within one limit"));
    }
    drop(writer);
    if drain.join()?? != BIG {
        return Err(wrong("reader got less"));
    }
    sayln!("write drained");

    // raw: a negative limit, and a server that does not take IO_TIMEOUT.
    if raw_timeout(client.as_fd().raw_w(), Word::new(-1), Word::ZERO) != word::E_INVAL {
        return Err(wrong("negative limit taken"));
    }
    sayln!("negative refused");
    let file = fs::File::open("/bin/tcptimeout")?;
    if raw_timeout(file.as_fd().raw_w(), Word::new(1_000), Word::ZERO) != word::E_INVAL {
        return Err(wrong("file took IO_TIMEOUT"));
    }
    sayln!("file refused");

    // none: the read limit taken away, a read waits past it.
    client.set_read_timeout(None)?;
    if client.read_timeout()?.is_some() {
        return Err(wrong("read_timeout after None"));
    }
    let late = thread::spawn(move || -> io::Result<TcpStream> {
        thread::sleep(Duration::from_millis(Word::new(500)));
        server.write_all(b"y")?;
        Ok(server)
    });
    if client.read(&mut b)? != 1 || b[0] != b'y' {
        return Err(wrong("read after None"));
    }
    sayln!("none waits");
    late.join()??;

    sayln!("ok");
    Ok(())
}
