//! The sending side of one session channel (RFC 4254), shared by the
//! threads that send on it: data within the window the peer gives, in
//! pieces no bigger than the packets it takes, and the window we give
//! back as we use what it sends.

use alloc::vec::Vec;
use trystd::io;
use trystd::sync::{Condvar, Mutex};

use crate::msg::*;
use crate::transport::Sender;
use crate::wire::Writer;

/// The window we give: how much the peer may send before we say more.
pub const WINDOW: u32 = 1 << 20;
/// The largest data packet we take.
pub const MAX_DATA: u32 = 32_768;

/// What sending threads share: the transport's sending half, and the
/// peer's channel number, window and packet size.
pub struct Link {
    tx: Mutex<Sender>,
    state: Mutex<Window>,
    more: Condvar,
}

struct Window {
    remote: u32,
    space: u64,
    max: u32,
    closed: bool,
    /// What the peer sent since we last gave it more window.
    used: u32,
}

impl Link {
    pub fn new(tx: Sender) -> Link {
        Link {
            tx: Mutex::new(tx),
            state: Mutex::new(Window { remote: 0, space: 0, max: 0, closed: false, used: 0 }),
            more: Condvar::new(),
        }
    }

    /// Send a message as it is.
    pub fn send(&self, payload: &[u8]) -> io::Result<()> {
        self.tx.lock().unwrap_or_else(|e| e.into_inner()).send(payload)
    }

    /// The channel is open: the peer's number for it, its window and
    /// largest packet.
    pub fn opened(&self, remote: u32, window: u32, max: u32) {
        let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        s.remote = remote;
        s.space = window as u64;
        s.max = max.clamp(1, MAX_DATA);
        drop(s);
        self.more.notify_all();
    }

    /// The peer's number for the channel.
    pub fn remote(&self) -> u32 {
        self.state.lock().unwrap_or_else(|e| e.into_inner()).remote
    }

    /// The peer gave `n` more bytes of window.
    pub fn adjust(&self, n: u32) {
        self.state.lock().unwrap_or_else(|e| e.into_inner()).space += n as u64;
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
                while s.space == 0 && !s.closed {
                    s = self.more.wait(s).unwrap_or_else(|e| e.into_inner());
                }
                if s.closed {
                    return Err(io::Error::new(io::ErrorKind::BrokenPipe, "channel closed"));
                }
                let n = (rest.len() as u64).min(s.space).min(s.max as u64) as usize;
                s.space -= n as u64;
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
            s.used = s.used.saturating_add(n as u32);
            if s.used < WINDOW / 2 {
                return Ok(());
            }
            (s.remote, core::mem::take(&mut s.used))
        };
        let mut w = Writer::msg(CHANNEL_WINDOW_ADJUST);
        w.u32(remote).u32(give);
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
pub fn parse_data(p: &[u8]) -> io::Result<(u32, bool, Vec<u8>)> {
    let mut r = crate::wire::Reader::new(&p[1..]);
    let channel = r.u32()?;
    let stderr = p[0] == CHANNEL_EXTENDED_DATA;
    if stderr {
        r.u32()?;
    }
    Ok((channel, stderr, r.string()?.to_vec()))
}
