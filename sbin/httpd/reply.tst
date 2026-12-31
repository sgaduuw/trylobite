// A reply as it goes out: its status line, its headers and its body.

use ascii;
use date;
use status;
use status::BAD_REQUEST;
use status::TIMEOUT;
use status::TOO_LARGE;
use trystd::io;
use trystd::time;

pub struct Reply {
    pub fd: Word, // the connection's, which outlives this
    // Whether the connection carries on after it; the reply says if not.
    pub keep: bool,
    pub body: bool,   // whether it may have one: not for HEAD
    pub status: Word, // 0 until it is known
    pub sent: Word,   // trytes of its body
}

// End a header's line.
fn end(inout out: String) {
    out.push(13);
    out.push(10);
}

pub fn header(inout out: String, name: [Tryte], value: [Tryte]) {
    write(inout out, "{}: {}", name, value);
    end(inout out);
}

pub fn date_header(inout out: String, name: [Tryte], secs: Word) {
    write(inout out, "{}: ", name);
    date::write_http(inout out, secs);
    end(inout out);
}

impl Reply {
    // Settle on `code`. One that leaves httpd out of step with the client, a
    // head refused, too long or too slow, ends the connection.
    pub fn set_status(inout self, code: Word) {
        self.status = code;
        if code == BAD_REQUEST || code == TIMEOUT || code == TOO_LARGE {
            self.keep = false;
        }
    }

    // The start of a head with status `code`.
    pub fn begin(inout self, code: Word) -> String {
        self.set_status(code);
        let mut out = format("HTTP/1.1 {} {}", code, status::reason(code)[..]);
        end(inout out);
        let now = time::now();
        // None from a clock ntpd has not set (RFC 9110 6.6.1).
        if now >= date::CLOCK_SET {
            date_header(inout out, "Date", now);
        }
        out
    }

    // End the head and send it.
    pub fn send_head(inout self, sink mut out: String) -> Result[(), Word] {
        if !self.keep {
            header(inout out, "Connection", "close");
        }
        end(inout out);
        io::write_all(self.fd, out[..])
    }

    // Send a piece of the body.
    pub fn send(inout self, piece: [Tryte]) -> Result[(), Word] {
        io::write_all(self.fd, piece)?;
        self.sent += piece.len();
        Ok(())
    }

    // Send a whole reply that is no file: its body is its reason in lower
    // case, a line of text.
    pub fn error(inout self, code: Word) -> Result[(), Word] { self.error_with(code, "", "") }

    // The same with one more header.
    pub fn error_with(inout self, code: Word, name: [Tryte], value: [Tryte]) -> Result[(), Word] {
        let mut text = String::new();
        for t in status::reason(code)[..] {
            text.push(ascii::lower(t) as Word);
        }
        text.push(10);
        let mut out = self.begin(code);
        header(inout out, "Content-Type", "text/plain; charset=utf-8");
        header(inout out, "Content-Length", format("{}", text.len())[..]);
        if name.len() > 0 {
            header(inout out, name, value);
        }
        self.send_head(out)?;
        if self.body { self.send(text[..]) } else { Ok(()) }
    }
}
