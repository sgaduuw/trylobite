//! httpd [-n COUNT] [-p PORT]: serve static files over HTTP/1.1 on PORT
//! (80 if not given), from a document root:
//! `wwwroot` (/var/www if not set), or the root of the vhost whose name
//! the request's host gives, keys of the environment svcd makes of its
//! service file (tryhttp::config). GET and HEAD of a file answer with
//! its bytes, content type and modification time, a 304 if it has not
//! changed since If-Modified-Since; a directory redirects to its name
//! with a slash, which serves its index.html. The file goes out in
//! pieces, so its size is the disk's to bound, not the heap's; the first
//! is read before the head, so a read failing there is answered 503 (out
//! of memory) or 500, not a 200 with no body.
//!
//! Files of at most `cache_file` KiB (256 if not given) are read whole
//! and kept, `cache` KiB of them at most (2048; 0 keeps none), the least
//! recently used dropped to make room: a request for a kept file looks
//! it up and sends it from memory, with no open or read, while its
//! inode, length, mtime and ctime are what they were (#293). With
//! `recheck` set, a kept file looked up less than that many seconds ago
//! is sent with no look-up at all: an edit or a chmod is then seen only
//! once its time is up, for a site that changes only when rebuilt.
//!
//! It says its URL on standard output, which it then closes, so that a
//! pipe can hand it on (`httpd -n 1 | fetch -`), and each request on
//! standard error in the Combined Log Format, `httpd: FROM - - [TIME]
//! "REQUEST LINE" STATUS BYTES "REFERER" "USER-AGENT" host=HOST fwd=FWD`:
//! FROM the address and port of the connection (behind a proxy or NAT,
//! the proxy's or the gateway's), TIME as `15/Jan/2027:08:00:00 +0000`
//! (UTC, when the request came; a bare `-` and no brackets while the
//! clock is unset), BYTES `-` when none were sent, FWD the request's
//! X-Forwarded-For as sent, several lines joined with `, ` (recorded, not
//! trusted: any client can send one), `-` for a REFERER, USER-AGENT, HOST
//! or FWD the request lacks, and every byte of the request line and
//! those four outside printable ASCII, `"` and `\` as \xHH, and the
//! spaces of HOST and FWD, which are not quoted, as \x20.
//! It serves COUNT requests and ends, or for ever. A wrong
//! argument gives the usage and exit code 2; a config that does not
//! hold, a root that is not a directory, or a listen ipd cannot fit
//! (below) says why and exits 1. In
//! Rust, over trystd's net (a TcpListener) and fs, with tryhttp for
//! everything that does no I/O.
//!
//! Several clients at once, in threads: main accepts, gives each
//! connection `timeout` seconds for a write to make progress, and queues
//! it for a pool of `workers` threads (the keys `workers`, 8 if not
//! given, 1 to 24, `timeout`, 10, and `keepalive`, 5, below); one logger
//! thread writes the log lines they queue, so that no worker waits on
//! standard error. A line that finds the log queue full (LOG_LINES) is
//! dropped, not waited for, and counted: the logger says
//! `httpd: N log lines dropped` on standard error, ahead of the next
//! lines it writes, for the N dropped since its last line. With -n, the
//! worker that answers the COUNTth request ends the connection queue;
//! the last worker to stop waits for the logger to write every queued
//! line, then ends the process. Each thread's stack is 16,384 trytes of
//! the heap, so a worker costs about 40,000 with its buffers.
//!
//! The port may hold `min(2 * workers + 1, 20)` connections at once, the
//! served, the queued and one in main's hand: ipd keeps that many
//! entries for it and drops a SYN past them, so a burst of clients cannot
//! fill ipd and lock sshd and telnetd out. 20 is so that with sshd's 4
//! and telnetd's 4 it adds up to the 28 entries ipd will reserve. A
//! listen ipd cannot fit, with others' limits reserved, is refused and
//! httpd says `httpd: no space left` and exits 1. From `workers` 10 on
//! the limit is 20 and the queue holds fewer than the workers would
//! like: a connection then waits in its client's retries.
//!
//! A connection carries requests one after another, pipelined or not,
//! each answered in turn, until the client closes it or a reply says
//! `Connection: close`: after an HTTP/1.0 request, one that asks for it,
//! a refusal (a 400, or a 501 for a Transfer-Encoding), a 408 or a 431,
//! a body too long to pass over (BODY_MAX), or when httpd is ending or a
//! connection is waiting for a worker. A request head has
//! `timeout` seconds in all; a part of one when they run out is logged
//! as a 408 and closed unanswered, silence closed unlogged. A connection
//! that idles `keepalive` seconds after a reply closes, and gives way
//! sooner, within a second, to one that is waiting, or after a second
//! when httpd holds as many connections as its listen limit (accepted
//! and not yet closed: served, queued and in main's hand). Past the
//! limit ipd drops a SYN, so none waits in the queue to be seen: from
//! `workers` 20 on, where the limit is no more than the workers, a new
//! client would otherwise wait out a whole keepalive. A worker waits on
//! an idle connection in slices of one second (IDLE_CHECK), looking for
//! a waiting connection, or httpd full, between them: a timeout of a
//! slice is "look again", never a failure.
#![no_std]

extern crate alloc;

use alloc::collections::VecDeque;
use core::fmt::Write as _;
use tryhttp::{Cache, Config, Request};
use trynum::Word;
use trystd::fs::{self, File, Metadata};
use trystd::net::{self, SocketAddrV4, TcpListener, TcpStream};
use trystd::prelude::*;
use trystd::process::Message;
use trystd::sync::atomic::{AtomicU32, AtomicUsize, Ordering};
use trystd::sync::{Arc, Condvar, Mutex, PoisonError};
use trystd::sys;
use trystd::thread::{self, JoinHandle};
use trystd::time::{Duration, Instant, SystemTime};

trystd::main!(run);

/// The most connections httpd's port may hold: 20, so that with sshd's 4
/// and telnetd's 4 (ipd's default for a listener) it adds up to the 28
/// entries ipd will reserve (its NTCP less UNRESERVED, include/layout.s).
const LISTEN_MAX: usize = (sys::NTCP - sys::UNRESERVED - 2 * sys::LISTEN_DEFAULT) as usize;
const USAGE: &str = "usage: httpd [-n COUNT] [-p PORT]";
/// The most a request head may take, its empty line too.
const HEAD_MAX: usize = 4096;
/// Bytes of a file sent at a time: one TCP segment of a page-sized
/// frame (19,683 less 54 octets of headers). ipd sends each write as it
/// comes, so this is the size of the segments httpd's replies go out in,
/// and every write costs system calls and scheduling whatever its size.
/// Each worker has one, on the heap, allocated once: a thread's stack is
/// a fixed thread::DEFAULT_STACK (16,384) trytes, smaller than this.
const CHUNK: usize = 19_629;
const TEXT: &str = "text/plain; charset=utf-8";
/// Log lines waiting for the logger at most; one more is dropped.
const LOG_LINES: usize = 256;
/// The logger writes once its lines come to this many bytes, so that a
/// full queue of long lines is not copied whole into one more string.
const LOG_BATCH: usize = 4096;
/// The longest request body passed over to keep a connection; a longer
/// one closes it instead.
const BODY_MAX: u64 = 65_536;
/// How often a worker holding an idle connection looks for a waiting
/// one, or httpd full, either of which it then gives way to.
const IDLE_CHECK: Duration = Duration::from_secs(Word::ONE);

/// A queue of at most `bound` items between threads, which can be
/// closed: then no more go in, and takers get what is left, then None.
struct Queue<T> {
    state: Mutex<(VecDeque<T>, bool /* closed */)>,
    bound: usize,
    /// Notified when an item goes in or the queue closes.
    items: Condvar,
    /// Notified when an item comes out or the queue closes.
    room: Condvar,
}

impl<T> Queue<T> {
    fn new(bound: usize) -> Queue<T> {
        Queue {
            state: Mutex::new((VecDeque::with_capacity(bound), false)),
            bound,
            items: Condvar::new(),
            room: Condvar::new(),
        }
    }

    /// Put `item` in, waiting for room: false (and `item` dropped) once
    /// the queue is closed.
    fn push(&self, item: T) -> bool {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let mut state =
            self.room.wait_while(state, |(q, closed)| !*closed && q.len() >= self.bound).unwrap_or_else(PoisonError::into_inner);
        if state.1 {
            return false;
        }
        state.0.push_back(item);
        drop(state);
        self.items.notify_one();
        true
    }

    /// Put `item` in if there is room: given back when the queue is full
    /// or closed.
    fn try_push(&self, item: T) -> Result<(), T> {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if state.1 || state.0.len() >= self.bound {
            return Err(item);
        }
        state.0.push_back(item);
        drop(state);
        self.items.notify_one();
        Ok(())
    }

    /// Take the oldest item, waiting for one: None once the queue is
    /// closed and empty.
    fn pop(&self) -> Option<T> {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let mut state =
            self.items.wait_while(state, |(q, closed)| q.is_empty() && !*closed).unwrap_or_else(PoisonError::into_inner);
        let item = state.0.pop_front();
        drop(state);
        if item.is_some() {
            self.room.notify_one();
        }
        item
    }

    /// Let no more in, and wake every thread waiting on the queue.
    fn close(&self) {
        self.state.lock().unwrap_or_else(PoisonError::into_inner).1 = true;
        self.items.notify_all();
        self.room.notify_all();
    }

    fn is_empty(&self) -> bool {
        self.state.lock().unwrap_or_else(PoisonError::into_inner).0.is_empty()
    }
}

/// The lines for the logger to write, and how many found no room.
struct Log {
    lines: Queue<String>,
    dropped: AtomicU32,
}

impl Log {
    /// Queue a line, `\n` and all, for the logger; never waits, so a
    /// slow standard error stalls no request: a full queue drops it.
    fn line(&self, s: String) {
        if self.lines.try_push(s).is_err() {
            self.dropped.fetch_add(1, Ordering::Relaxed);
        }
    }
}

/// A file's body as the cache keeps it, shared by the workers sending
/// it: a body the cache drops lives on until the last of them is done.
type Body = Arc<Kept>;

/// A file read whole, and what it was when read: what a reply from
/// memory needs, with no look-up (`recheck`).
struct Kept {
    meta: Metadata,
    bytes: Vec<u8>,
}

/// What a file was when its body was read: any change to it moves its
/// ctime (a chmod or chown too), a new file at its path has another
/// inode, and the times are to the nanosecond, so a body is sent again
/// only for the same stamp (#293).
#[derive(Clone, Copy, PartialEq)]
struct Stamp {
    ino: Word,
    len: Word,
    modified: Option<SystemTime>,
    changed: SystemTime,
}

impl Stamp {
    fn of(m: &Metadata) -> Stamp {
        Stamp { ino: m.ino_w(), len: m.len_w(), modified: m.modified().ok(), changed: m.changed() }
    }
}

/// What main, the workers and the logger share.
struct Shared {
    config: Config,
    /// Files' bodies, kept between requests (#293), each sent unchecked
    /// until an instant `recheck` after it was last looked up.
    cache: Mutex<Cache<Stamp, Body, Instant>>,
    /// Accepted connections, for the workers; closed when httpd ends.
    conns: Queue<(TcpStream, SocketAddrV4)>,
    log: Log,
    /// Requests to answer before ending (-n), or None for no end.
    count: Option<u32>,
    /// Requests claimed so far, answered or about to be (-n only).
    claimed: AtomicU32,
    /// Workers not yet stopped.
    running: AtomicU32,
    /// Connections main has accepted and not yet closed: served, queued
    /// or in main's hand.
    held: AtomicUsize,
    /// The port's listen limit (listen_limit).
    limit: usize,
    /// The logger, for the last worker to wait for. Set by main before
    /// any worker starts.
    logger: Mutex<Option<JoinHandle<()>>>,
}

impl Shared {
    /// Take a number for a request about to be answered: false once
    /// COUNT have been taken, so that exactly COUNT are answered however
    /// the workers race.
    fn claim(&self) -> bool {
        self.count.is_none_or(|n| self.claimed.fetch_add(1, Ordering::Relaxed) < n)
    }

    /// Whether every request httpd is to answer has been claimed.
    fn ended(&self) -> bool {
        self.count.is_some_and(|n| self.claimed.load(Ordering::Relaxed) >= n)
    }

    /// Whether httpd holds as many connections as its port may: ipd then
    /// drops the next SYN, so nobody can be seen waiting in the queue.
    fn full(&self) -> bool {
        self.held.load(Ordering::Relaxed) >= self.limit
    }

    /// A connection main accepted has been closed.
    fn closed(&self) {
        self.held.fetch_sub(1, Ordering::Relaxed);
    }
}

/// The most connections the listening port may hold at once, accepted
/// or not (ipd keeps that many entries back for it, so a burst here
/// cannot take every one): `workers` being served, `workers` in the
/// queue, one in main's hand, at most LISTEN_MAX. A listen that would
/// over-commit ipd is refused, and httpd ends, as for any startup error.
fn listen_limit(workers: usize) -> usize {
    (2 * workers + 1).min(LISTEN_MAX)
}

fn run() -> Result<i32, Message> {
    let Some((count, port)) = options() else {
        eprintln!("{USAGE}");
        return Ok(2);
    };
    let vars: Vec<(String, String)> = env::vars().collect();
    let config = tryhttp::config(vars.iter().map(|(k, v)| (k.as_str(), v.as_str())))
        .map_err(|e| Message::new(e.to_string()))?;
    for root in config.roots() {
        match fs::metadata(root) {
            Ok(m) if m.is_dir() => {}
            Ok(_) => return Err(Message::new(format!("{root}: not a directory"))),
            Err(e) => return Err(Message::new(format!("{root}: {e}"))),
        }
    }
    let workers = config.workers;
    let limit = listen_limit(workers);
    let listener = TcpListener::bind_with_limit((net::Ipv4Addr::UNSPECIFIED, port), limit as u32)?;
    println!("http://{}/", listener.local_addr()?);
    io::stdout().flush()?;
    // Standard output is done with, so that whoever reads it sees its end.
    drop(fs::OwnedFd::from_raw(sys::STDOUT));
    if count == Some(0) {
        return Ok(0);
    }

    let timeout = Some(Duration::from_secs(Word::new(config.timeout.into())));
    let shared = Arc::new(Shared {
        conns: Queue::new(workers),
        log: Log { lines: Queue::new(LOG_LINES), dropped: AtomicU32::new(0) },
        count,
        claimed: AtomicU32::new(0),
        running: AtomicU32::new(workers as u32),
        held: AtomicUsize::new(0),
        limit,
        logger: Mutex::new(None),
        cache: Mutex::new(Cache::new(config.cache, config.cache_file)),
        config,
    });
    let theirs = shared.clone();
    let logger = thread::Builder::new().spawn(move || log_lines(&theirs.log))?;
    *shared.logger.lock().unwrap_or_else(PoisonError::into_inner) = Some(logger);
    for _ in 0..workers {
        let theirs = shared.clone();
        // Never joined: the last worker ends the process.
        drop(thread::Builder::new().spawn(move || work(&theirs))?);
    }

    loop {
        let (stream, from) = listener.accept()?;
        shared.held.fetch_add(1, Ordering::Relaxed);
        let limited =
            stream.set_read_timeout(timeout).and_then(|()| stream.set_write_timeout(timeout));
        if let Err(e) = limited {
            drop(stream);
            shared.closed();
            shared.log.line(format!("httpd: {from}: {e}\n"));
        } else if !shared.conns.push((stream, from)) {
            shared.closed(); // dropped by push
            break;
        }
    }
    // Ending (-n). Nothing wakes an accept, so the workers end the
    // process, this thread with it; until then, a connection that comes
    // is closed at once rather than left waiting in ipd.
    loop {
        if listener.accept().is_err() {
            thread::sleep(Duration::from_secs(Word::ONE));
        }
    }
}

/// A worker: serve connections from the queue until it closes. The last
/// worker to stop waits for the logger to write every line, then ends
/// the process.
fn work(shared: &Shared) {
    let mut chunk = vec![0u8; CHUNK];
    let mut head = vec![0u8; HEAD_MAX];
    while let Some((stream, from)) = shared.conns.pop() {
        // Ending: what is still queued is closed unread.
        let served = if shared.ended() {
            drop(stream);
            Ok(())
        } else {
            serve(stream, from, shared, &mut head, &mut chunk)
        };
        shared.closed();
        if let Err(e) = served {
            shared.log.line(format!("httpd: {from}: {e}\n"));
        }
        if shared.ended() {
            shared.conns.close();
        }
    }
    if shared.running.fetch_sub(1, Ordering::AcqRel) == 1 {
        shared.log.lines.close();
        let logger = shared.logger.lock().unwrap_or_else(PoisonError::into_inner).take();
        if let Some(logger) = logger {
            let _ = logger.join();
        }
        process::exit(0);
    }
}

/// The logger: write queued lines to standard error until the queue
/// closes, as many as are queued in one write up to LOG_BATCH bytes,
/// after a count of those dropped since the last.
fn log_lines(log: &Log) {
    let mut err = io::stderr();
    loop {
        let next = log.lines.pop();
        let dropped = log.dropped.swap(0, Ordering::Relaxed);
        if dropped > 0 {
            let _ = err.write_all(format!("httpd: {dropped} log lines dropped\n").as_bytes());
        }
        let Some(mut out) = next else { return };
        // The logger is the only taker, so pop finds the line that
        // is_empty saw, without waiting.
        while out.len() < LOG_BATCH && !log.lines.is_empty() {
            out.push_str(&log.lines.pop().unwrap_or_default());
        }
        let _ = err.write_all(out.as_bytes());
    }
}

/// The arguments: how many requests to serve (None for no end) and the
/// port; None if they make no sense.
fn options() -> Option<(Option<u32>, u16)> {
    let mut args = env::args().skip(1);
    let (mut count, mut port) = (None, 80);
    while let Some(arg) = args.next() {
        match arg {
            "-n" => count = Some(args.next()?.parse().ok()?),
            "-p" => port = args.next()?.parse().ok().filter(|&p| p != 0)?,
            _ => return None,
        }
    }
    Some((count, port))
}

/// How the wait for a request head ended.
enum Arrival {
    /// A whole head, this long.
    Head(usize),
    /// Part of one, and then the client's end: all of it, taken as the
    /// head, as nothing more can come.
    End,
    /// HEAD_MAX bytes and no empty line.
    TooLarge,
    /// Part of one when its time ran out.
    Partial,
    /// Nothing: the client closed or went quiet, or the connection gave
    /// way to a waiting one or to httpd's end.
    Nothing,
}

/// Serve requests on `stream` one after another, each logged, until it
/// closes (the spec's "httpd: a connection"). `head` holds a head as it
/// is read, and any bytes read past it, the start of the next.
fn serve(
    mut stream: TcpStream,
    from: SocketAddrV4,
    shared: &Shared,
    head: &mut [u8],
    chunk: &mut [u8],
) -> io::Result<()> {
    let config = &shared.config;
    let timeout = Duration::from_secs(Word::new(config.timeout.into()));
    let mut len = 0;
    let mut kept = false;
    loop {
        let arrival = read_head(&mut stream, head, &mut len, kept, shared)?;
        let end = match arrival {
            Arrival::Nothing => return Ok(()),
            Arrival::Head(end) => Some(end),
            Arrival::End => Some(len),
            Arrival::TooLarge | Arrival::Partial => None,
        };
        // A claim past COUNT closes the connection unanswered, unlogged.
        if !shared.claim() {
            return Ok(());
        }
        let arrived = SystemTime::now().unix_seconds();
        let parsed = end.map(|end| tryhttp::parse_request(&head[..end]));
        let request = parsed.as_ref().and_then(|p| p.as_ref().ok());
        let first = head[..len].split(|&c| c == b'\n').next().unwrap_or(&[]);
        let first = first.strip_suffix(b"\r").unwrap_or(first);
        let length = request.and_then(|r| r.content_length).unwrap_or(0);
        let mut reply = Reply {
            stream: &mut stream,
            // The close rules: the request's own, a body too big to
            // skip, the client's end, keepalive=0, httpd ending, and a
            // connection waiting for a worker; and the status's
            // (write_head).
            keep: request.is_some_and(|r| r.keep_alive())
                && length <= BODY_MAX
                && !matches!(arrival, Arrival::End)
                && config.keepalive > 0
                && !shared.ended()
                && shared.conns.is_empty(),
            body: first.split(|&c| c == b' ').next() != Some(b"HEAD"),
            status: 0,
            sent: 0,
        };
        let done = match (&arrival, &parsed) {
            // Never answered: the log says why the connection went.
            (Arrival::Partial, _) => {
                reply.status(408);
                Ok(())
            }
            (_, None) => error(&mut reply, 431, Head::default()),
            (_, Some(Err(refusal))) => error(&mut reply, refusal.status(), Head::default()),
            (_, Some(Ok(r))) => {
                let root = config.root_for(host_of(request));
                answer(&mut reply, r, root, shared, chunk)
            }
        };
        let (status, sent, keep) = (reply.status, reply.sent, reply.keep);
        log_request(&shared.log, from, arrived, first, request, status, sent);
        // A failed write ends the connection, logged with what it sent.
        done?;
        if !keep {
            return Ok(());
        }
        let end = end.unwrap_or(len);
        if !skip_body(&mut stream, head, &mut len, end, length, chunk, timeout)? {
            return Ok(());
        }
        kept = true;
    }
}

/// Wait for a request head in `head`, whose first `len` bytes are already
/// read (past the previous request), reading more into it. The first
/// head on a connection has `timeout` in all, a later one `keepalive` for
/// its first byte, read a second at a time to see whether a connection
/// is waiting or httpd ending, either of which ends the wait, as httpd
/// being full does after a second, and then `timeout` from that byte for
/// the rest.
fn read_head(
    stream: &mut TcpStream,
    head: &mut [u8],
    len: &mut usize,
    kept: bool,
    shared: &Shared,
) -> io::Result<Arrival> {
    let timeout = Duration::from_secs(Word::new(shared.config.timeout.into()));
    let idle_until = Instant::now() + Duration::from_secs(Word::new(shared.config.keepalive.into()));
    let mut deadline = (!kept).then(|| Instant::now() + timeout);
    loop {
        if let Some(end) = head_end(&head[..*len]) {
            return Ok(Arrival::Head(end));
        }
        if *len == head.len() {
            return Ok(Arrival::TooLarge);
        }
        if *len > 0 && deadline.is_none() {
            deadline = Some(Instant::now() + timeout);
        }
        let until = match deadline {
            Some(d) => d,
            None if !shared.conns.is_empty() || shared.ended() => return Ok(Arrival::Nothing),
            None => idle_until.min(Instant::now() + IDLE_CHECK),
        };
        match read_by(stream, &mut head[*len..], until)? {
            Some(0) if *len == 0 => return Ok(Arrival::Nothing),
            Some(0) => return Ok(Arrival::End),
            Some(n) => *len += n,
            None if deadline.is_some() && *len > 0 => return Ok(Arrival::Partial),
            None if deadline.is_some() || Instant::now() >= idle_until => {
                return Ok(Arrival::Nothing);
            }
            // A second of idling gone with httpd full: whoever comes next
            // waits in ipd, not the queue, so give way unseen.
            None if shared.full() => return Ok(Arrival::Nothing),
            // A second of idling gone: look at the queue, read again.
            None => {}
        }
    }
}

/// Read into `buf` before `deadline`: Some(bytes read), 0 at the
/// client's end, or None once the deadline has passed. A read that times
/// out (its limit is in ticks, the deadline by the clock, and a busy
/// machine may spend ticks faster) reads again with what is left.
fn read_by(stream: &mut TcpStream, buf: &mut [u8], deadline: Instant) -> io::Result<Option<usize>> {
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Ok(None);
        }
        stream.set_read_timeout(Some(left))?;
        match stream.read(buf) {
            Err(e) if e.kind() == io::ErrorKind::TimedOut => {}
            read => return read.map(Some),
        }
    }
}

/// Pass over a request's body of `length` bytes (at most BODY_MAX), the
/// head ending at `end`: those already in `head[..len]`, then the rest
/// from the stream through `chunk`, within `timeout`. What is past it
/// moves to the start of `head`, for the next request. False when the
/// client ends or stalls first.
fn skip_body(
    stream: &mut TcpStream,
    head: &mut [u8],
    len: &mut usize,
    end: usize,
    length: u64,
    chunk: &mut [u8],
    timeout: Duration,
) -> io::Result<bool> {
    let held = (*len - end).min(length as usize);
    head.copy_within(end + held..*len, 0);
    *len -= end + held;
    let mut left = length as usize - held;
    let deadline = Instant::now() + timeout;
    while left > 0 {
        let want = left.min(chunk.len());
        match read_by(stream, &mut chunk[..want], deadline)? {
            None | Some(0) => return Ok(false),
            Some(n) => left -= n,
        }
    }
    Ok(true)
}

/// The host a request names, if it parsed and names one.
fn host_of<'a>(request: Option<&Request<'a>>) -> Option<&'a str> {
    request.and_then(|r| r.host).filter(|h| !h.is_empty())
}

/// Queue a request's line for the log: `first`, the request line as it
/// came, `request` if it parsed, and the status and bytes of body sent.
fn log_request(
    log: &Log,
    from: SocketAddrV4,
    arrived: i64,
    first: &[u8],
    request: Option<&Request>,
    status: u16,
    sent: u64,
) {
    let mut line = format!("httpd: {from} - - ");
    // `-` for a clock ntpd has not set, as write_head sends no Date.
    if arrived >= tryhttp::CLOCK_SET {
        let _ = write!(line, "[{}]", tryhttp::clf_date(arrived));
    } else {
        line.push('-');
    }
    line.push_str(" \"");
    escape_or_dash(&mut line, first);
    let _ = write!(line, "\" {status} ");
    // CLF's %b: `-` when no byte of body was sent.
    if sent == 0 {
        line.push('-');
    } else {
        let _ = write!(line, "{sent}");
    }
    line.push_str(" \"");
    let (referer, agent) = request.map_or((None, None), |r| (r.referer, r.user_agent));
    escape_or_dash(&mut line, referer.unwrap_or("").as_bytes());
    line.push_str("\" \"");
    escape_or_dash(&mut line, agent.unwrap_or("").as_bytes());
    line.push_str("\" host=");
    escape_unquoted(&mut line, host_of(request).unwrap_or(""));
    line.push_str(" fwd=");
    let fwd = request.map_or(String::new(), |r| r.forwarded_for.join(", "));
    escape_unquoted(&mut line, &fwd);
    line.push('\n');
    log.line(line);
}

/// Where the head in `buf` ends, past its empty line, if it has one.
fn head_end(buf: &[u8]) -> Option<usize> {
    (0..buf.len()).find_map(|i| match &buf[i..] {
        [b'\n', b'\n', ..] => Some(i + 2),
        [b'\n', b'\r', b'\n', ..] => Some(i + 3),
        _ => None,
    })
}

/// `bytes` on the end of a log line, printable ASCII as itself but `"`
/// and `\`, and any other byte as \xHH, so that no client can end the
/// line or its quotes.
fn escape(log: &mut String, bytes: &[u8]) {
    for &b in bytes {
        if (b' '..=b'~').contains(&b) && b != b'"' && b != b'\\' {
            log.push(b as char);
        } else {
            let _ = write!(log, "\\x{b:02x}");
        }
    }
}

/// `bytes` escaped, or `-` for none: a field that is absent or empty.
fn escape_or_dash(log: &mut String, bytes: &[u8]) {
    escape(log, if bytes.is_empty() { b"-" } else { bytes });
}

/// The host or the forwarded-for list, the fields outside quotes:
/// escaped as the others and their spaces too, so that a parser reading
/// up to the next space reads all of it; `-` for none.
fn escape_unquoted(log: &mut String, host: &str) {
    if host.is_empty() {
        log.push('-');
        return;
    }
    for (i, part) in host.as_bytes().split(|&b| b == b' ').enumerate() {
        if i > 0 {
            log.push_str("\\x20");
        }
        escape(log, part);
    }
}

/// Answer a request that parsed, from `root`, a file going out through
/// `chunk`.
fn answer(
    reply: &mut Reply,
    r: &Request,
    root: &str,
    shared: &Shared,
    chunk: &mut [u8],
) -> io::Result<()> {
    let log = &shared.log;
    if r.method != "GET" && r.method != "HEAD" {
        let allow = Head { allow: true, ..Head::default() };
        return error(reply, 405, allow);
    }
    let Ok(names) = tryhttp::clean_path(r.path) else {
        return error(reply, 400, Head::default());
    };
    let mut path = String::from(root);
    for name in &names {
        join(&mut path, name);
    }
    let now = Instant::now();
    if shared.config.recheck != Word::ZERO {
        // Looked up less than `recheck` ago: sent as it was then, without
        // asking fsd. A path that ends in / was a directory's index,
        // which then names the type, as it does after a look-up.
        let mut cache = shared.cache.lock().unwrap_or_else(PoisonError::into_inner);
        let mut kept = cache.fresh(&path, now);
        if kept.is_none() && r.path.ends_with('/') {
            let mut index = path.clone();
            join(&mut index, "index.html");
            kept = cache.fresh(&index, now);
            if kept.is_some() {
                path = index;
            }
        }
        drop(cache);
        if let Some(kept) = kept {
            return send_body(reply, r, &path, &kept.meta, &kept.bytes);
        }
    }
    let until = now + Duration::from_secs(shared.config.recheck);
    let meta = match lookup(&path, log) {
        Ok(m) if m.is_dir() && !r.path.ends_with('/') => {
            let mut location = tryhttp::encode_path(&names, true);
            if let Some(q) = r.query {
                location.push('?');
                location.push_str(&tryhttp::encode_query(q));
            }
            let moved = Head { location: Some(location), ..Head::default() };
            return error(reply, 301, moved);
        }
        Ok(m) if m.is_dir() => {
            join(&mut path, "index.html");
            match lookup(&path, log) {
                Ok(m) if !m.is_dir() => m,
                Ok(_) | Err(404) => return error(reply, 403, Head::default()),
                Err(code) => return error(reply, code, Head::default()),
            }
        }
        Ok(m) => m,
        Err(code) => return error(reply, code, Head::default()),
    };
    let stamp = Stamp::of(&meta);
    let kept =
        shared.cache.lock().unwrap_or_else(PoisonError::into_inner).get(&path, &stamp, until);
    if let Some(kept) = kept {
        // The same file as when it was read: no open, no reads (#293).
        return send_body(reply, r, &path, &meta, &kept.bytes);
    }
    let mut file = match File::open(&path) {
        Ok(file) => file,
        Err(e) => return error(reply, status_of(&e, &path, log), Head::default()),
    };
    let modified = meta.modified()?.unix_seconds();
    let since = r.if_modified_since.and_then(tryhttp::parse_http_date);
    if since.is_some_and(|t| t >= modified) {
        let head = Head { modified: Some(modified), ..Head::default() };
        return write_head(reply, 304, &head);
    }
    // A file the cache may keep is read whole, before the head goes out,
    // and kept if it is still what it was when looked up (its first
    // read failing is answered as below). One the heap has no room for
    // goes out in pieces, as a longer one does.
    let whole = usize::try_from(meta.len()).ok().filter(|&n| {
        reply.body && shared.cache.lock().unwrap_or_else(PoisonError::into_inner).fits(n)
    });
    if let Some(n) = whole {
        let body = match read_whole(&mut file, n) {
            Ok(Some(body)) => Some(body),
            Ok(None) => None,
            Err(e) => return error(reply, status_of(&e, &path, log), Head::default()),
        };
        if let Some(body) = body {
            let body = Body::new(Kept { meta: meta.clone(), bytes: body });
            // Looked up again: a change between the first look and the
            // end of the read moves the ctime, or the inode.
            let whole = body.bytes.len() == n;
            if whole && fs::metadata(&path).is_ok_and(|m| Stamp::of(&m) == stamp) {
                let mut cache = shared.cache.lock().unwrap_or_else(PoisonError::into_inner);
                cache.put(&path, stamp, body.clone(), n, until);
            }
            return send_body(reply, r, &path, &meta, &body.bytes);
        }
    }
    // The file's first piece, read before the head goes out: a read that
    // fails then (fsd short of a page for its window, say) is answered
    // with a status that says so, not a 200 with no body (#233). One that
    // fails later ends the connection short of Content-Length, and the
    // connection's loop logs why.
    let first = if reply.body {
        let want = usize::try_from(meta.len()).map_or(chunk.len(), |n| n.min(chunk.len()));
        match file.read(&mut chunk[..want]) {
            Ok(n) => n,
            Err(e) => return error(reply, status_of(&e, &path, log), Head::default()),
        }
    } else {
        0
    };
    let head = Head {
        content_type: Some(tryhttp::content_type(path.rsplit('/').next().unwrap_or(""))),
        length: Some(meta.len()),
        modified: Some(modified),
        ..Head::default()
    };
    write_head(reply, 200, &head)?;
    if reply.body {
        send_piece(reply, &chunk[..first])?;
        send_file(reply, &mut file, meta.len(), chunk)?;
    }
    Ok(())
}

/// Answer with `body`, the file at `path` read whole: 304 if it has not
/// changed since If-Modified-Since, else 200 and the body, in pieces of
/// CHUNK as a streamed file goes. A body shorter than the file's length
/// ends the connection after it, which tells the client.
fn send_body(
    reply: &mut Reply,
    r: &Request,
    path: &str,
    meta: &Metadata,
    body: &[u8],
) -> io::Result<()> {
    let modified = meta.modified()?.unix_seconds();
    let since = r.if_modified_since.and_then(tryhttp::parse_http_date);
    if since.is_some_and(|t| t >= modified) {
        let head = Head { modified: Some(modified), ..Head::default() };
        return write_head(reply, 304, &head);
    }
    let head = Head {
        content_type: Some(tryhttp::content_type(path.rsplit('/').next().unwrap_or(""))),
        length: Some(meta.len()),
        modified: Some(modified),
        ..Head::default()
    };
    write_head(reply, 200, &head)?;
    if reply.body {
        for piece in body.chunks(CHUNK) {
            send_piece(reply, piece)?;
        }
        if reply.sent < meta.len() {
            reply.keep = false;
        }
    }
    Ok(())
}

/// The file's bytes from where it is to its end or `len` of them, read
/// into a buffer of their own; None when the heap has no room for one.
fn read_whole(file: &mut File, len: usize) -> io::Result<Option<Vec<u8>>> {
    let mut body = Vec::new();
    if body.try_reserve_exact(len).is_err() {
        return Ok(None);
    }
    body.resize(len, 0);
    let mut got = 0;
    while got < len {
        let n = file.read(&mut body[got..])?;
        if n == 0 {
            break;
        }
        got += n;
    }
    body.truncate(got);
    Ok(Some(body))
}

/// `name` added to `path`, after a slash.
fn join(path: &mut String, name: &str) {
    if !path.ends_with('/') {
        path.push('/');
    }
    path.push_str(name);
}

/// What `path` is, or the status to answer when it cannot be looked up.
fn lookup(path: &str, log: &Log) -> Result<Metadata, u16> {
    fs::metadata(path).map_err(|e| status_of(&e, path, log))
}

/// The status for an error looking up, opening or first reading `path`:
/// not there (a name or path too long for any file to have names nothing
/// either), not `_httpd`'s to read, out of memory (503), or anything
/// else (500); those last two are logged.
fn status_of(e: &io::Error, path: &str, log: &Log) -> u16 {
    match e.kind() {
        io::ErrorKind::NotFound | io::ErrorKind::NotADirectory | io::ErrorKind::InvalidFilename => {
            404
        }
        io::ErrorKind::PermissionDenied => 403,
        // fsd short of a page, say: it may pass.
        io::ErrorKind::OutOfMemory => {
            log_path_error(e, path, log);
            503
        }
        _ => {
            log_path_error(e, path, log);
            500
        }
    }
}

/// Log an error with `path`, whose names are the client's: escaped, so
/// that none can end the line or start one of its own.
fn log_path_error(e: &io::Error, path: &str, log: &Log) {
    let mut line = String::from("httpd: ");
    escape(&mut line, path.as_bytes());
    let _ = writeln!(line, ": {e}");
    log.line(line);
}

/// The headers of a reply besides its status line, Date and Connection,
/// each sent if it is set.
#[derive(Default)]
struct Head {
    content_type: Option<&'static str>,
    length: Option<u64>,
    modified: Option<i64>,
    location: Option<String>,
    allow: bool,
}

fn reason(code: u16) -> &'static str {
    match code {
        200 => "OK",
        301 => "Moved Permanently",
        304 => "Not Modified",
        400 => "Bad Request",
        403 => "Forbidden",
        404 => "Not Found",
        405 => "Method Not Allowed",
        408 => "Request Timeout",
        431 => "Request Header Fields Too Large",
        501 => "Not Implemented",
        503 => "Service Unavailable",
        _ => "Internal Server Error",
    }
}

/// A reply going out on a connection, and what the log and the
/// connection's loop learn of it.
struct Reply<'a> {
    stream: &'a mut TcpStream,
    /// Whether the connection carries on after it; when not, the reply
    /// says `Connection: close`.
    keep: bool,
    /// Whether it carries a body: not for HEAD (a refusal's neither).
    body: bool,
    /// Its status, once chosen.
    status: u16,
    /// Bytes of its body sent.
    sent: u64,
}

impl Reply<'_> {
    /// Choose the status; one that leaves the stream out of step with
    /// the client (a refusal, a head too long or too slow) ends the
    /// connection.
    fn status(&mut self, code: u16) {
        self.status = code;
        self.keep &= !matches!(code, 400 | 408 | 431);
    }
}

/// Send a reply whose body is its reason, lowercased (`not found\n`),
/// as text; for HEAD, only its head.
fn error(reply: &mut Reply, code: u16, head: Head) -> io::Result<()> {
    let text = reason(code).to_ascii_lowercase() + "\n";
    let head = Head { content_type: Some(TEXT), length: Some(text.len() as u64), ..head };
    write_head(reply, code, &head)?;
    if reply.body {
        reply.stream.write_all(text.as_bytes())?;
        reply.sent = text.len() as u64;
    }
    Ok(())
}

/// Send the status line and headers, in their order, and the empty line;
/// `Connection: close` when the connection ends after the reply.
fn write_head(reply: &mut Reply, code: u16, head: &Head) -> io::Result<()> {
    reply.status(code);
    let mut s = format!("HTTP/1.1 {code} {}\r\n", reason(code));
    let now = SystemTime::now().unix_seconds();
    // No Date from a clock ntpd has not set (RFC 9110 6.6.1).
    if now >= tryhttp::CLOCK_SET {
        let _ = write!(s, "Date: {}\r\n", tryhttp::http_date(now));
    }
    if let Some(t) = head.content_type {
        let _ = write!(s, "Content-Type: {t}\r\n");
    }
    if let Some(n) = head.length {
        let _ = write!(s, "Content-Length: {n}\r\n");
    }
    if let Some(t) = head.modified {
        let _ = write!(s, "Last-Modified: {}\r\n", tryhttp::http_date(t));
    }
    if let Some(l) = &head.location {
        let _ = write!(s, "Location: {l}\r\n");
    }
    if head.allow {
        s.push_str("Allow: GET, HEAD\r\n");
    }
    if !reply.keep {
        s.push_str("Connection: close\r\n");
    }
    s.push_str("\r\n");
    reply.stream.write_all(s.as_bytes())
}

/// Send `file` until its end or `length` bytes, whichever comes first,
/// `buf` at a time, counting them in `reply.sent`. A file shorter than
/// its length ends the reply early, and the connection with it, which
/// tells the client.
fn send_file(reply: &mut Reply, file: &mut File, length: u64, buf: &mut [u8]) -> io::Result<()> {
    while reply.sent < length {
        let want = (length - reply.sent).min(buf.len() as u64) as usize;
        let n = file.read(&mut buf[..want])?;
        if n == 0 {
            reply.keep = false;
            break;
        }
        send_piece(reply, &buf[..n])?;
    }
    Ok(())
}

/// Send `piece` of the body, counting it in `reply.sent`.
fn send_piece(reply: &mut Reply, piece: &[u8]) -> io::Result<()> {
    reply.stream.write_all(piece)?;
    reply.sent += piece.len() as u64;
    Ok(())
}
