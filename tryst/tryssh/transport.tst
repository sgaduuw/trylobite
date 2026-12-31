// SSH's transport (RFC 4253) once a connection is there: the version lines,
// and binary packets both ways, which the ciphers that kex sets protect.
//
// A peer that asks to exchange keys again (OpenSSH does after a gigabyte)
// is told goodbye: rekeying is not done yet.

use cipher::Cipher;
use cipher::LENGTH;
use cipher::TAG;
use fault::Fault;
use msg::DEBUG;
use msg::DISCONNECT;
use msg::IGNORE;
use msg::KEXINIT;
use msg::UNIMPLEMENTED;
use octets::field;
use octets::u32::U32;
use trystd::io;
use trystd::random;
use wire::Message;

// The longest packet taken: RFC 4253 asks for 35,000 octets at least.
const MAX_PACKET: Word = 65536;
// The longest line taken before and as a version, and how many before it.
const MAX_LINE: Word = 255;
const MAX_LINES: Word = 64;
// How much to ask the connection for at a time, and to grow the room for it.
const CHUNK: Word = 2187;

fn call(e: Word) -> Fault { Fault::Call(e) }

// Our half of a connection: packets out, on descriptor `fd`, which is to be
// open for as long as this is used.
pub struct Sender { fd: Word, seq: U32, cipher: Option[Cipher] }

impl Sender {
    pub fn new(fd: Word) -> Sender { Sender { fd: fd, seq: U32::wrap(0), cipher: None } }

    // Encrypt from the next packet on, counting from 0 again if `strict`.
    pub fn protect(inout self, sink cipher: Cipher, strict: bool) {
        self.cipher = Some(cipher);
        if strict {
            self.seq = U32::wrap(0);
        }
    }

    pub fn send(inout self, payload: [Tryte]) -> Result[(), Fault] {
        // The padding, 4 octets or more, makes what is encrypted together
        // whole blocks of 8: all of the packet but its length, or, before
        // there is a cipher, with it.
        let covered = 1 + payload.len() + if self.cipher.is_some() { 0 } else { LENGTH };
        let mut pad = 8 - covered % 8;
        if pad < 4 {
            pad += 8;
        }
        let mut padding: [Tryte; 11] = [0; 11];
        random::fill(inout padding[..pad]);
        let mut packet = Message::new();
        packet.u32(1 + payload.len() + pad);
        packet.octet(pad as Tryte);
        packet.raw(payload);
        packet.raw(padding[..pad]);
        if let Some(c) = self.cipher {
            c.seal(self.seq, inout packet.octets);
        }
        self.seq = self.seq.wrapping_add(U32::wrap(1));
        io::write_all(self.fd, packet.octets[..]).map_err(call)
    }

    // Say goodbye with a reason (RFC 4253, 11.1), as well as we can.
    pub fn disconnect(inout self, code: Word, why: [Tryte]) {
        let mut m = Message::of(DISCONNECT);
        m.u32(code);
        m.string(why);
        m.string("");
        let _ = self.send(m.octets[..]);
    }
}

// The peer's half: packets in, each decrypted where it was read.
pub struct Receiver {
    fd: Word,
    seq: U32,
    cipher: Option[Cipher],
    buf: Vec[Tryte],
    // What of buf has been read and not yet used.
    start: Word,
    end: Word,
    // Where in buf the last message is.
    from_: Word,
    to: Word,
}

impl Receiver {
    pub fn new(fd: Word) -> Receiver {
        Receiver {
            fd: fd,
            seq: U32::wrap(0),
            cipher: None,
            buf: Vec::new(),
            start: 0,
            end: 0,
            from_: 0,
            to: 0,
        }
    }

    // As the Sender's.
    pub fn protect(inout self, sink cipher: Cipher, strict: bool) {
        self.cipher = Some(cipher);
        if strict {
            self.seq = U32::wrap(0);
        }
    }

    // Have `n` octets from `start` on.
    fn fill(inout self, n: Word) -> Result[(), Fault] {
        if self.end - self.start >= n {
            return Ok(());
        }
        // To the front of the buffer, for room for the rest.
        let had = self.end - self.start;
        if self.start > 0 {
            for i in 0..had {
                self.buf[i] = self.buf[self.start + i];
            }
            self.start = 0;
            self.end = had;
        }
        while self.buf.len() < n + CHUNK {
            let more: [Tryte; CHUNK] = [0; CHUNK];
            self.buf.append(more[..]);
        }
        while self.end < n {
            let got = io::read(self.fd, inout self.buf[self.end..]).map_err(call)?;
            if got == 0 {
                return Err(Fault::Closed);
            }
            self.end += got;
        }
        Ok(())
    }

    // The peer's version line, without its CR LF. Lines before it that do not
    // start "SSH-" are passed over, as RFC 4253 lets a server send them.
    pub fn version(inout self) -> Result[Vec[Tryte], Fault] {
        for _ in 0..MAX_LINES {
            let mut line: Vec[Tryte] = Vec::new();
            loop {
                self.fill(1)?;
                let t = self.buf[self.start];
                self.start += 1;
                if t == '\n' {
                    break;
                }
                if line.len() < MAX_LINE {
                    line.push(t);
                }
            }
            if line.last().is_some_and(fn(t) t as Word == 13) {
                line.pop();
            }
            if starts(line[..], "SSH-") {
                if starts(line[..], "SSH-2.0-") || starts(line[..], "SSH-1.99-") {
                    return Ok(line);
                }
                return Err(Fault::because("peer does not speak SSH 2"));
            }
        }
        Err(Fault::because("no SSH version line"))
    }

    // Wait for the next message, whatever it is: its type. `message` is then
    // all of it.
    pub fn packet(inout self) -> Result[Tryte, Fault] {
        let tag = if self.cipher.is_some() { TAG } else { 0 };
        self.fill(LENGTH)?;
        let mut four: [Tryte; LENGTH] = [0; LENGTH];
        for i in 0..LENGTH {
            four[i] = self.buf[self.start + i];
        }
        if let Some(c) = self.cipher {
            c.length(self.seq, inout four[..]);
        }
        let length = field::get_n(four[..], 0, LENGTH).word();
        if length < 5 || length > MAX_PACKET {
            return Err(Fault::because("bad packet length"));
        }
        let whole = LENGTH + length + tag;
        self.fill(whole)?;
        let at = self.start;
        if let Some(c) = self.cipher {
            if !c.open(self.seq, inout self.buf[at..at + whole]) {
                return Err(Fault::because("packet authentication failed"));
            }
        }
        self.start += whole;
        self.seq = self.seq.wrapping_add(U32::wrap(1));
        // The padding's length, the message, the padding: a message has its
        // type at least.
        let pad = self.buf[at + LENGTH] as Word;
        if pad + 2 > length {
            return Err(Fault::malformed());
        }
        self.from_ = at + LENGTH + 1;
        self.to = at + LENGTH + length - pad;
        Ok(self.buf[self.from_])
    }

    // The message that `packet` or `next` waited for last, its type first.
    pub fn message(self) -> [Tryte] from self { self.buf[self.from_..self.to] }

    // Its sequence number, as RFC 4253 11.4's SSH_MSG_UNIMPLEMENTED names
    // it: counted from the last NEWKEYS, which restarts the numbers.
    pub fn last_seq(self) -> Word { self.seq.wrapping_sub(U32::wrap(1)).word() }

    // The same as `packet` for the next message that matters: IGNORE, DEBUG
    // and UNIMPLEMENTED are dropped, DISCONNECT is a fault, and so is another
    // KEXINIT, which asks for new keys.
    pub fn next(inout self) -> Result[Tryte, Fault] {
        loop {
            match self.packet()? {
                IGNORE | DEBUG | UNIMPLEMENTED => {}
                DISCONNECT => return Err(Fault::because("disconnected by peer")),
                KEXINIT => {
                    return Err(Fault::because("peer wants to exchange keys again (not supported)"));
                }
                kind => return Ok(kind),
            }
        }
    }
}

fn starts(s: [Tryte], with: [Tryte]) -> bool {
    s.len() >= with.len() && s[..with.len()].same(with)
}
