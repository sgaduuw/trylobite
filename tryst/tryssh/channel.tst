// The sending side of one session channel (RFC 4254), which threads share:
// data within the window the peer gives, in pieces no bigger than the
// packets it takes, and the window we give back as we use what it sends.

use fault::Fault;
use msg::CHANNEL_DATA;
use msg::CHANNEL_EXTENDED_DATA;
use msg::CHANNEL_REQUEST;
use msg::CHANNEL_WINDOW_ADJUST;
use msg::GLOBAL_REQUEST;
use msg::REQUEST_FAILURE;
use octets::u32::SIZE;
use transport::Sender;
use trystd::net;
use trystd::sync::Condvar;
use trystd::sync::Mutex;
use trystd::text::Span;
use wire::Message;
use wire::Reader;
use wire::as_octets;

// The window we give: how much the peer may send before we say more.
pub const WINDOW: Word = 1048576;
// The largest data packet we take.
pub const MAX_DATA: Word = 32768;

struct Window {
    remote: Word, // the peer's number for the channel
    space: Word,  // how much the peer lets us send
    most: Word,   // and in one packet
    closed: bool,
    used: Word,   // what the peer sent since we last gave it more window
}

pub struct Link { tx: Mutex[Sender], window: Mutex[Window], more: Condvar }

impl Link {
    pub fn new(sink tx: Sender) -> Link {
        Link {
            tx: Mutex::new(tx),
            window: Mutex::new(Window { remote: 0, space: 0, most: 0, closed: false, used: 0 }),
            more: Condvar::new(),
        }
    }

    // Send a message as it is.
    pub fn send(self, payload: [Tryte]) -> Result[(), Fault] {
        let sent: Result[(), Fault] = self.tx.with(fn(inout tx) tx.send(payload));
        sent
    }

    // The channel is open: the peer's number for it, its window and its
    // largest packet.
    pub fn opened(self, remote: Word, window: Word, most: Word) {
        self.window.with(fn(inout w) {
            w.remote = remote;
            w.space = window;
            w.most = most.max(1).min(MAX_DATA);
        });
        self.more.notify_all();
    }

    pub fn remote(self) -> Word { self.window.with(fn(inout w) w.remote) }

    // The peer gave `n` more of window, which never gets past 2^32 - 1
    // (RFC 4254, 5.2), whatever it says.
    pub fn adjust(self, n: Word) {
        self.window.with(fn(inout w) { w.space = (w.space + n).min(SIZE - 1); });
        self.more.notify_all();
    }

    // The channel is closed: who waits for window gives up.
    pub fn close(self) {
        self.window.with(fn(inout w) { w.closed = true; });
        self.more.notify_all();
    }

    // Send `data` on the channel, as `as_octets` has it, waiting for window
    // as needed.
    pub fn data(self, data: [Tryte]) -> Result[(), Fault] {
        if !net::are_octets(data) {
            return self.data(as_octets(data)[..]);
        }
        let mut at = 0;
        while at < data.len() {
            let left = data.len() - at;
            // How much may go now: none once the channel is closed.
            let n: Word = self.window.wait(self.more, fn(inout w) {
                if w.closed {
                    return Some(0);
                }
                if w.space == 0 {
                    return None;
                }
                let n = left.min(w.space).min(w.most);
                w.space -= n;
                Some(n)
            });
            if n == 0 {
                return Err(Fault::because("channel closed"));
            }
            let mut m = Message::of(CHANNEL_DATA);
            m.u32(self.remote());
            m.string(data[at..at + n]);
            self.send(m.octets[..])?;
            at += n;
        }
        Ok(())
    }

    // We took `n` octets the peer sent: give the window back once half of
    // it is used.
    pub fn consumed(self, n: Word) -> Result[(), Fault] {
        let give: Word = self.window.with(fn(inout w) {
            w.used += n;
            if w.used < WINDOW / 2 { 0 } else { replace(inout w.used, 0) }
        });
        if give == 0 {
            return Ok(());
        }
        let mut m = Message::of(CHANNEL_WINDOW_ADJUST);
        m.u32(self.remote());
        m.u32(give);
        self.send(m.octets[..])
    }

    // A message with only the peer's number for the channel, such as EOF or
    // CLOSE.
    pub fn simple(self, kind: Tryte) -> Result[(), Fault] {
        let mut m = Message::of(kind);
        m.u32(self.remote());
        self.send(m.octets[..])
    }

    // Deal with message `m` if either side would in the same way, more
    // window or a global request, which is refused: whether it was one.
    pub fn passed(self, m: [Tryte]) -> Result[bool, Fault] {
        let mut r = Reader::new(m, 1);
        match m[0] {
            CHANNEL_WINDOW_ADJUST => {
                let _ours = r.u32()?;
                self.adjust(r.u32()?);
            }
            GLOBAL_REQUEST => {
                let _name = r.string()?;
                if r.flag()? {
                    self.send([REQUEST_FAILURE][..])?;
                }
            }
            _ => return Ok(false),
        }
        Ok(true)
    }

    // A channel request (RFC 4254, 6): its type, whether a reply is wanted,
    // and what follows.
    pub fn request(self, kind: [Tryte], want_reply: bool, rest: [Tryte]) -> Result[(), Fault] {
        let mut m = Message::of(CHANNEL_REQUEST);
        m.u32(self.remote());
        m.string(kind);
        m.flag(want_reply);
        m.raw(rest);
        self.send(m.octets[..])
    }
}

// Where the data of message `m`, CHANNEL_DATA or CHANNEL_EXTENDED_DATA, is.
pub fn data_of(m: [Tryte]) -> Result[Span, Fault] {
    let mut r = Reader::new(m, 1);
    let _ours = r.u32()?;
    if m[0] == CHANNEL_EXTENDED_DATA {
        let _kind = r.u32()?; // standard error, the only one there is
    }
    r.string()
}

const I32_TOP: Word = 2147483648;

// An exit code as exit-status's uint32 (RFC 4254, 6.10): a negative one as
// an i32's two's complement, and one no i32 holds as 1.
pub fn status_of(code: Word) -> Word {
    if code < -I32_TOP || code >= I32_TOP {
        return 1;
    }
    if code < 0 { code + SIZE } else { code }
}

// exit-status's uint32 as the exit code it was.
pub fn code_of(status: Word) -> Word {
    if status >= I32_TOP { status - SIZE } else { status }
}
