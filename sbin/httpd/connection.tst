// A connection: the requests it carries, one after another.

use access;
use answer;
use answer::ROOM;
use conns::Caller;
use reply::Reply;
use request;
use request::Request;
use shared::Shared;
use status::TIMEOUT;
use status::TOO_LARGE;
use layout::E_TIMEDOUT;
use trystd::io;
use trystd::net::Connection;
use trystd::text::Span;
use trystd::time;

// The most a request's head may take, its empty line too.
const HEAD_MAX: Word = 4096;
// The longest body passed over to keep a connection; a longer one closes it.
const BODY_MAX: Word = 65536;
const SECOND: DWord = 1000000000; // in uptime_nanos's nanoseconds

// How the wait for a head ended.
enum Arrival {
    Head(Word), // a whole one, this long
    Cut,        // the client ended in it: what came is taken for a whole one
    TooLarge,   // HEAD_MAX, and no empty line
    Slow,       // its time ran out in it
    // The client closed or said nothing, or the connection gives way to one
    // that waits or to httpd's end.
    Nothing,
}

// A worker's buffers, used for one connection after another.
pub struct Worker {
    head: Vec[Tryte],
    len: Word, // how much of head has come, the next request's start too
    room: Vec[Tryte],
}

fn zeros(n: Word) -> Vec[Tryte] {
    let some: [Tryte; 243] = [0; 243];
    let mut v: Vec[Tryte] = Vec::new();
    v.try_reserve(n);
    while v.len() < n {
        v.append(some[..(n - v.len()).min(some.len())]);
    }
    v
}

impl Worker {
    pub fn new() -> Worker { Worker { head: zeros(HEAD_MAX), len: 0, room: zeros(ROOM) } }

    // Serve and log the requests of `caller` until its connection is done, or
    // the error that ended it.
    pub fn serve(inout self, caller: Caller, shared: Shared) -> Result[(), Word] {
        self.len = 0;
        let mut kept = false;
        loop {
            let arrival = self.read_head(caller.stream, kept, shared)?;
            let end = match arrival {
                Arrival::Head(end) => end,
                Arrival::Nothing => return Ok(()),
                _ => self.len,
            };
            // One past the count is closed unanswered and unlogged.
            if !shared.claim() {
                return Ok(());
            }
            let arrived = time::now();
            let (keep, length) = self.reply(caller, arrival, end, arrived, shared)?;
            if !keep || !self.skip_body(caller.stream, end, length, shared)? {
                return Ok(());
            }
            kept = true;
        }
    }

    // Answer what came in head[..end] and log it: whether the connection
    // carries on, and then the length of the request's body, which is still to
    // be read.
    fn reply(
        inout self, caller: Caller, arrival: Arrival, end: Word, arrived: Word, shared: Shared,
    ) -> Result[(bool, Word), Word] {
        let head = self.head[..end];
        let mut asked: Option[Request] = None;
        let mut refused = 0;
        match arrival {
            Arrival::TooLarge => refused = TOO_LARGE,
            Arrival::Slow => refused = TIMEOUT,
            _ => match request::parse(head) {
                Ok(r) => asked = Some(r),
                Err(code) => refused = code,
            },
        }
        let cut = match arrival {
            Arrival::Cut => true,
            _ => false,
        };
        let first = request::first_line(head).of(head);
        let keep = asked.is_some_and(fn(r) r.keep && r.length <= BODY_MAX as DWord) && !cut
            && shared.config.keepalive > 0 && !shared.has_ended() && !shared.conns.has_waiting();
        let mut reply = Reply {
            fd: caller.stream.fd(),
            keep: keep,
            body: !(first.same("HEAD") || first.len() > 4 && first[..5].same("HEAD ")),
            status: 0,
            sent: 0,
        };
        let done = respond(inout reply, head, asked, refused, shared, inout self.room[..]);
        shared.log.line(access::line(caller.from_, arrived, head, asked, reply)[..]);
        done?;
        Ok((reply.keep, if reply.keep { asked.map(fn(r) r.length as Word).unwrap_or(0) } else { 0 }))
    }

    // Wait for a request's head. The first of a connection has `timeout` in
    // all. A later one has `keepalive` for its first tryte, waited for a second
    // at a time to see whether the connection is to give way, and `timeout`
    // from then on for the rest.
    fn read_head(inout self, stream: Connection, kept: bool, shared: Shared) -> Result[Arrival, Word] {
        let began = time::uptime_nanos();
        let timeout = shared.config.timeout as DWord * SECOND;
        let idle_until = began + shared.config.keepalive as DWord * SECOND;
        let mut deadline: Option[DWord] = if kept { None } else { Some(began + timeout) };
        loop {
            if let Some(end) = head_end(self.head[..self.len]) {
                return Ok(Arrival::Head(end));
            }
            if self.len == HEAD_MAX {
                return Ok(Arrival::TooLarge);
            }
            let now = time::uptime_nanos();
            if self.len > 0 && deadline.is_none() {
                deadline = Some(now + timeout);
            }
            let mut until = idle_until.min(now + SECOND);
            let mut give_way = false;
            if let Some(d) = deadline {
                until = d;
            } else {
                // Nothing read now could be claimed.
                if shared.has_ended() {
                    return Ok(Arrival::Nothing);
                }
                // But a request that has come already is answered first: its
                // client sent it on a connection that was kept (#317).
                give_way = shared.conns.has_waiting();
            }
            let buf = self.len;
            let got = if give_way {
                look(stream, inout self.head[buf..], shared)?
            } else {
                read_by(stream, inout self.head[buf..], until, shared)?
            };
            match got {
                Some(0) => return Ok(if self.len == 0 { Arrival::Nothing } else { Arrival::Cut }),
                Some(n) => self.len += n,
                None => {
                    if deadline.is_some() && self.len > 0 {
                        return Ok(Arrival::Slow);
                    }
                    // Or a second went by with httpd full: who comes next waits
                    // in ipd and not in line, so is not seen.
                    if give_way || deadline.is_some() || time::uptime_nanos() >= idle_until
                        || shared.is_full()
                    {
                        return Ok(Arrival::Nothing);
                    }
                }
            }
        }
    }

    // Pass over a body of `length`, at most BODY_MAX, after the head that ends
    // at `end`, within `timeout`, and move what came past it to the start for
    // the next request: false if the client ends or stalls first.
    fn skip_body(inout self, stream: Connection, end: Word, length: Word, shared: Shared) -> Result[bool, Word] {
        let past = end + length.min(self.len - end);
        if past < self.len {
            // SAFETY: both ends are in head, and `copy` moves down over itself.
            unsafe { builtin::copy(builtin::addr_mut(self.head[0]), builtin::addr(self.head[past]), self.len - past); }
        }
        self.len -= past;
        let mut left = length - (past - end);
        let deadline = time::uptime_nanos() + shared.config.timeout as DWord * SECOND;
        while left > 0 {
            match read_by(stream, inout self.room[..left.min(ROOM)], deadline, shared)? {
                None | Some(0) => return Ok(false),
                Some(n) => left -= n,
            }
        }
        Ok(true)
    }
}

// Answer the request `asked`, parsed from `head`, or what was `refused`.
fn respond(
    inout reply: Reply, head: [Tryte], asked: Option[Request], refused: Word, shared: Shared, inout room: [Tryte],
) -> Result[(), Word] {
    if let Some(r) = asked {
        let host = r.host.unwrap_or(Span { start: 0, end: 0 }).of(head);
        return answer::answer(inout reply, head, r, shared.config.root_for(host), shared, inout room);
    }
    if refused == TIMEOUT {
        // Logged, to say why the connection went, and not sent.
        reply.set_status(TIMEOUT);
        return Ok(());
    }
    reply.error(refused)
}

// Read into `buf` until `deadline`: how much, 0 at the client's end, or None
// once it is past. A read whose time runs out reads again with what is left:
// its limit is in ticks, which a busy machine may spend faster than its clock.
fn read_by(stream: Connection, inout buf: [Tryte], deadline: DWord, shared: Shared) -> Result[Option[Word], Word] {
    loop {
        let left = deadline - time::uptime_nanos();
        if left <= 0 {
            return Ok(None);
        }
        if let Some(n) = read_within(stream, inout buf, ((left + 999) / 1000) as Word, shared)? {
            return Ok(Some(n));
        }
    }
}

// The same for what has come already: the shortest limit there is.
fn look(stream: Connection, inout buf: [Tryte], shared: Shared) -> Result[Option[Word], Word] {
    read_within(stream, inout buf, 1, shared)
}

// One read with a limit of `ticks`: None when it ran out. Each sets the limit
// of the writes after it too, `timeout`, as the two are set together.
fn read_within(stream: Connection, inout buf: [Tryte], ticks: Word, shared: Shared) -> Result[Option[Word], Word] {
    stream.set_limits(ticks, shared.config.timeout * 1000000)?;
    match io::read(stream.fd(), inout buf) {
        Ok(n) => Ok(Some(n)),
        Err(e) => if e == E_TIMEDOUT { Ok(None) } else { Err(e) },
    }
}

// Where the head in `s` ends, past its empty line, if that has come.
fn head_end(s: [Tryte]) -> Option[Word] {
    let mut at = 0;
    while let Some(n) = s[at..].position(fn(t) t == '\n') {
        at += n + 1;
        let next = if at < s.len() && s[at] as Word == 13 { at + 1 } else { at };
        if next < s.len() && s[next] == '\n' {
            return Some(next + 1);
        }
    }
    None
}
