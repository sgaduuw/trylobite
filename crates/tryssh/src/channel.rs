//! The sending side of one session channel (RFC 4254), shared by the
//! threads that send on it: data within the window the peer gives, in
//! pieces no bigger than the packets it takes, and the window we give
//! back as we use what it sends.

use alloc::vec::Vec;
use trynum::{B32, Word};
use trystd::io;
use trystd::sync::{Condvar, Mutex};

use crate::msg::*;
use crate::transport::Sender;
use crate::wire::Writer;

/// The window we give: how much the peer may send before we say more.
pub const WINDOW: usize = 1 << 20;
/// The largest data packet we take.
pub const MAX_DATA: usize = 32_768;

/// What sending threads share: the transport's sending half, and the
/// peer's channel number, window and packet size.
pub struct Link {
    tx: Mutex<Sender>,
    state: Mutex<Window>,
    more: Condvar,
}

struct Window {
    remote: B32,
    /// How much the peer lets us send: a Word, as adjusts may take it
    /// past what a uint32 holds.
    space: Word,
    max: usize,
    closed: bool,
    /// What the peer sent since we last gave it more window.
    used: usize,
}

impl Link {
    pub fn new(tx: Sender) -> Link {
        Link {
            tx: Mutex::new(tx),
            state: Mutex::new(Window { remote: B32::default(), space: Word::ZERO, max: 0, closed: false, used: 0 }),
            more: Condvar::new(),
        }
    }

    /// Send a message as it is.
    pub fn send(&self, payload: &[u8]) -> io::Result<()> {
        self.tx.lock().unwrap_or_else(|e| e.into_inner()).send(payload)
    }

    /// The channel is open: the peer's number for it, its window and
    /// largest packet.
    pub fn opened(&self, remote: B32, window: B32, max: B32) {
        let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        s.remote = remote;
        s.space = word(window);
        s.max = max.to_usize().clamp(1, MAX_DATA);
        drop(s);
        self.more.notify_all();
    }

    /// The peer's number for the channel.
    pub fn remote(&self) -> B32 {
        self.state.lock().unwrap_or_else(|e| e.into_inner()).remote
    }

    /// The peer gave `n` more bytes of window.
    pub fn adjust(&self, n: B32) {
        let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        s.space = s.space.checked_add(word(n)).unwrap_or(Word::MAX);
        drop(s);
        self.more.notify_all();
    }

    /// The channel is closed: senders waiting for window give up.
    pub fn close(&self) {
        self.state.lock().unwrap_or_else(|e| e.into_inner()).closed = true;
        self.more.notify_all();
    }

    /// Send `data` on the channel, as standard error when `stderr`,
    /// waiting for window as needed.
    pub fn data(&self, data: &[u8], stderr: bool) -> io::Result<()> {
        let mut rest = data;
        while !rest.is_empty() {
            let (remote, n) = {
                let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
                while s.space == Word::ZERO && !s.closed {
                    s = self.more.wait(s).unwrap_or_else(|e| e.into_inner());
                }
                if s.closed {
                    return Err(io::Error::new(io::ErrorKind::BrokenPipe, "channel closed"));
                }
                // space past a usize is more than rest can be.
                let n = rest.len().min(s.space.to_usize().unwrap_or(usize::MAX)).min(s.max);
                s.space -= Word::from_usize(n).unwrap_or_default(); // n <= space
                (s.remote, n)
            };
            let mut w = Writer::msg(if stderr { CHANNEL_EXTENDED_DATA } else { CHANNEL_DATA });
            w.u32(remote);
            if stderr {
                w.u32(EXTENDED_STDERR);
            }
            w.string(&rest[..n]);
            self.send(&w.0)?;
            rest = &rest[n..];
        }
        Ok(())
    }

    /// We took `n` bytes the peer sent: give the window back once half
    /// of it is used.
    pub fn consumed(&self, n: usize) -> io::Result<()> {
        let (remote, give) = {
            let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
            s.used = s.used.saturating_add(n);
            if s.used < WINDOW / 2 {
                return Ok(());
            }
            (s.remote, core::mem::take(&mut s.used))
        };
        let mut w = Writer::msg(CHANNEL_WINDOW_ADJUST);
        w.u32(remote).count(give);
        self.send(&w.0)
    }

    /// A message with only the peer's channel number: EOF or CLOSE.
    pub fn simple(&self, kind: u8) -> io::Result<()> {
        let mut w = Writer::msg(kind);
        w.u32(self.remote());
        self.send(&w.0)
    }

    /// A channel request (RFC 4254, 6): its type, whether a reply is
    /// wanted, and what follows.
    pub fn request(&self, kind: &[u8], want_reply: bool, rest: &[u8]) -> io::Result<()> {
        let mut w = Writer::msg(CHANNEL_REQUEST);
        w.u32(self.remote()).string(kind).bool(want_reply).raw(rest);
        self.send(&w.0)
    }
}

/// A message's channel data: (channel, is standard error, the bytes).
pub fn parse_data(p: &[u8]) -> io::Result<(B32, bool, Vec<u8>)> {
    let mut r = crate::wire::Reader::new(&p[1..]);
    let channel = r.u32()?;
    let stderr = p[0] == CHANNEL_EXTENDED_DATA;
    if stderr {
        r.u32()?;
    }
    Ok((channel, stderr, r.string()?.to_vec()))
}

/// An exit code as exit-status's uint32 (RFC 4254, 6.10): a negative one
/// as an i32's two's complement, as it went before, and one no i32 holds
/// as 1, as `process::exit_w` exits it.
pub fn status_of(code: Word) -> B32 {
    let code = if code >= -I32_TOP && code < I32_TOP { code } else { Word::ONE };
    let unsigned = if code < Word::ZERO { code + U32_SPAN } else { code };
    crate::wire::b32(unsigned.to_usize().unwrap_or(1))
}

/// exit-status's uint32 as the exit code it was.
pub fn code_of(status: B32) -> Word {
    let w = word(status);
    if w >= I32_TOP { w - U32_SPAN } else { w }
}

const I32_TOP: Word = Word::new(1 << 31);
const U32_SPAN: Word = Word::new(1 << 32);

/// A uint32 as a Word, which always holds it.
fn word(b: B32) -> Word {
    Word::from_usize(b.to_usize()).unwrap_or_default()
}
