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
//! fill ipd and lock sshd out. 20 is so that with sshd's 4 and 4 left
//! spare (for `nc -l`, or a daemon to come) it adds up to the 28 entries
//! ipd will reserve. A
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
//! connection is waiting for a worker (one no idle worker is woken
//! for). A request head has
//! `timeout` seconds in all; a part of one when they run out is logged
//! as a 408 and closed unanswered, silence closed unlogged. A connection
//! that idles `keepalive` seconds after a reply closes, and gives way
//! sooner, within a second, to one that is waiting (a request its
//! client has sent already is answered first), or after a second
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

use tryhttp::{Cache, Config, Request, Ring};
use trynum::{DWord, Word};
use trystd::fs::{self, File, Metadata};
use trystd::net::{self, SocketAddrV4, TcpListener, TcpStream};
use trystd::prelude::*;
use trystd::process::Message;
use trystd::sync::atomic::{AtomicUsize, Ordering};
use trystd::sync::{Arc, Condvar, Mutex, PoisonError};
use trystd::sys::{self, index, word};
use trystd::thread::{self, JoinHandle};
use trystd::time::{Duration, Instant, SystemTime};

trystd::main!(run);

/// The most connections httpd's port may hold: 20, so that with sshd's 4
/// and 4 spare (each ipd's default for a listener, for `nc -l` or a
/// daemon to come) it adds up to the 28 entries ipd will reserve (its
/// NTCP less UNRESERVED, include/layout.s).
const LISTEN_MAX: usize =
    index::NTCP - index::UNRESERVED - index::LISTEN_DEFAULT /* sshd */ - index::LISTEN_DEFAULT /* spare */;
const USAGE: &str = "usage: httpd [-n COUNT] [-p PORT]";
/// The most a request head may take, its empty line too.
const HEAD_MAX: usize = 4096;
/// Bytes of a file sent at a time: one TCP segment of a page-sized
/// frame (19,683 less 54 octets of headers). ipd sends each write as it
/// comes, so this is the size of the segments httpd's replies go out in,
/// and every write costs system calls and scheduling whatever its size:
/// so a piece is filled (`fill`) before it is sent, where a read alone
/// would leave the last 54 bytes of each block a segment of their own.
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
const BODY_MAX: Word = Word::new(65_536);
/// How often a worker holding an idle connection looks for a waiting
/// one, or httpd full, either of which it then gives way to.
const IDLE_CHECK: Duration = Duration::from_secs(Word::ONE);

/// A queue of at most `bound` items between threads, which can be
/// closed: then no more go in, and takers get what is left, then None.
struct Queue<T> {
    /// The items, whether closed, and how many takers are in `pop`:
    /// waiting, or woken and not yet back with the lock.
    state: Mutex<(Ring<T>, bool /* closed */, usize /* takers */)>,
    /// Notified when an item goes in or the queue closes.
    items: Condvar,
    /// Notified when an item comes out or the queue closes.
    room: Condvar,
}

impl<T> Queue<T> {
    fn new(bound: usize) -> Queue<T> {
        Queue {
            state: Mutex::new((Ring::new(bound), false, 0)),
            items: Condvar::new(),
            room: Condvar::new(),
        }
    }

    /// Put `item` in, waiting for room: false (and `item` dropped) once
    /// the queue is closed.
    fn push(&self, item: T) -> bool {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        let mut state =
            self.room.wait_while(state, |(q, closed, _)| !*closed && q.len() == q.capacity()).unwrap_or_else(PoisonError::into_inner);
        // Waited for room: push_back takes it.
        if state.1 || state.0.push_back(item).is_err() {
            return false;
        }
        drop(state);
        self.items.notify_one();
        true
    }

    /// Put `item` in if there is room: given back when the queue is full
    /// or closed.
    fn try_push(&self, item: T) -> Result<(), T> {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if state.1 {
            return Err(item);
        }
        state.0.push_back(item)?;
        drop(state);
        self.items.notify_one();
        Ok(())
    }

    /// Take the oldest item, waiting for one: None once the queue is
    /// closed and empty.
    fn pop(&self) -> Option<T> {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.2 += 1;
        let mut state =
            self.items.wait_while(state, |(q, closed, _)| q.is_empty() && !*closed).unwrap_or_else(PoisonError::into_inner);
        state.2 -= 1;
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

    /// Whether an item waits that no taker in `pop` will take: more
    /// items than takers. An item that `push` has woken a taker for is
    /// still in the queue until that taker runs (on one hart, maybe not
    /// before another thread looks), so the queue not being empty is not
    /// enough to say a connection waits for a worker (trylobite #317).
    fn waiting(&self) -> bool {
        let state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.0.len() > state.2
    }
}

/// The lines for the logger to write, and how many found no room.
struct Log {
    lines: Queue<Vec<u8>>,
    dropped: AtomicUsize,
}

impl Log {
    /// Queue a line, `\n` and all, for the logger; never waits, so a
    /// slow standard error stalls no request: a full queue drops it.
    fn line(&self, s: Vec<u8>) {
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
        Stamp { ino: m.ino(), len: m.len(), modified: m.modified().ok(), changed: m.changed() }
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
    count: Option<usize>,
    /// Requests claimed so far, answered or about to be (-n only).
    claimed: AtomicUsize,
    /// Workers not yet stopped.
    running: AtomicUsize,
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

fn run() -> Result<Word, Message> {
    let Some((count, at)) = options() else {
        esayln!(USAGE);
        return Ok(Word::new(2));
    };
    let vars: Vec<(String, String)> = env::vars().collect();
    let config = tryhttp::config(vars.iter().map(|(k, v)| (k.as_str(), v.as_str()))).map_err(|e| {
        let mut why = Vec::new();
        e.write_message(&mut |b: &[u8]| why.extend_from_slice(b));
        Message::new(String::from_utf8(why).unwrap_or_default())
    })?;
    for root in config.roots() {
        match fs::metadata(root) {
            Ok(m) if m.is_dir() => {}
            Ok(_) => return Err(Message::new([root, ": not a directory"].concat())),
            Err(e) => return Err(Message::new([root, ": ", e.description()].concat())),
        }
    }
    let workers = config.workers;
    let limit = listen_limit(workers);
    let listener = TcpListener::bind_with_limit(at, sys::len(limit))?;
    let mut url = Vec::from(&b"http://"[..]);
    put_addr(&mut url, listener.local_addr()?);
    url.extend_from_slice(b"/\n");
    io::stdout().write_all(&url)?;
    io::stdout().flush()?;
    // Standard output is done with, so that whoever reads it sees its end.
    drop(fs::OwnedFd::from_raw(word::STDOUT));
    if count == Some(0) {
        return Ok(Word::ZERO);
    }

    let timeout = Some(Duration::from_secs(config.timeout()));
    let shared = Arc::new(Shared {
        conns: Queue::new(workers),
        log: Log { lines: Queue::new(LOG_LINES), dropped: AtomicUsize::new(0) },
        count,
        claimed: AtomicUsize::new(0),
        running: AtomicUsize::new(workers),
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
            log_error(&shared.log, from, &e);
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
            log_error(&shared.log, from, &e);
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
        process::exit(Word::ZERO);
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
            esayln!("httpd: ", dropped, " log lines dropped");
        }
        let Some(mut out) = next else { return };
        // The logger is the only taker, so pop finds the line that
        // is_empty saw, without waiting.
        while out.len() < LOG_BATCH && !log.lines.is_empty() {
            out.extend_from_slice(&log.lines.pop().unwrap_or_default());
        }
        let _ = err.write_all(&out);
    }
}

/// The arguments: how many requests to serve (None for no end) and the
/// address to listen on; None if they make no sense.
fn options() -> Option<(Option<usize>, SocketAddrV4)> {
    let mut args = env::args().skip(1);
    let (mut count, mut port) = (None, Word::new(80));
    while let Some(arg) = args.next() {
        match arg {
            "-n" => count = Some(args.next()?.parse().ok()?),
            "-p" => port = port_of(args.next()?)?,
            _ => return None,
        }
    }
    Some((count, SocketAddrV4::new(net::Ipv4Addr::UNSPECIFIED, port)?))
}

/// A port: digits, 1 to 65,535.
fn port_of(s: &str) -> Option<Word> {
    if s.is_empty() || s.len() > 5 || !s.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let n = s.bytes().fold(Word::ZERO, |n, b| n * Word::new(10) + Word::from(b - b'0'));
    (Word::ONE..=Word::new(65_535)).contains(&n).then_some(n)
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
    let timeout = Duration::from_secs(config.timeout());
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
        let length = request.and_then(|r| r.content_length()).unwrap_or(DWord::ZERO);
        let mut reply = Reply {
            stream: &mut stream,
            // The close rules: the request's own, a body too big to
            // skip, the client's end, keepalive=0, httpd ending, and a
            // connection waiting for a worker; and the status's
            // (write_head).
            keep: request.is_some_and(|r| r.keep_alive())
                && length <= DWord::from(BODY_MAX)
                && !matches!(arrival, Arrival::End)
                && config.keepalive() > Word::ZERO
                && !shared.ended()
                && !shared.conns.waiting(),
            body: first.split(|&c| c == b' ').next() != Some(b"HEAD"),
            status: Word::ZERO,
            sent: Word::ZERO,
        };
        let done = match (&arrival, &parsed) {
            // Never answered: the log says why the connection went.
            (Arrival::Partial, _) => {
                reply.status(TIMEOUT);
                Ok(())
            }
            (_, None) => error(&mut reply, TOO_LARGE, Head::default()),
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
        // Kept, so at most BODY_MAX, a word.
        let Some(length) = length.to_word() else {
            return Ok(());
        };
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
/// is waiting or httpd ending, either of which ends the wait (a waiting
/// one only once no byte has come), as httpd being full does after a
/// second, and then `timeout` from that byte for the rest.
fn read_head(
    stream: &mut TcpStream,
    head: &mut [u8],
    len: &mut usize,
    kept: bool,
    shared: &Shared,
) -> io::Result<Arrival> {
    let timeout = Duration::from_secs(shared.config.timeout());
    let idle_until = Instant::now() + Duration::from_secs(shared.config.keepalive());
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
            // Ending: nothing read now could be claimed.
            None if shared.ended() => return Ok(Arrival::Nothing),
            // Give way, but not over a request that has come already:
            // its client sent it on a kept connection (#317).
            None if shared.conns.waiting() => match look(stream, &mut head[*len..])? {
                Some(n) if n > 0 => {
                    *len += n;
                    continue;
                }
                _ => return Ok(Arrival::Nothing),
            },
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

/// What `stream` has for `buf` already, without waiting for more:
/// None if nothing has come, Some(0) at the client's end.
fn look(stream: &mut TcpStream, buf: &mut [u8]) -> io::Result<Option<usize>> {
    // The shortest wait a read takes, a microsecond: no wait at all is
    // no limit to set_read_timeout.
    stream.set_read_timeout(Some(Duration::from_micros(Word::ONE)))?;
    match stream.read(buf) {
        Err(e) if e.kind() == io::ErrorKind::TimedOut => Ok(None),
        read => read.map(Some),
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
    length: Word,
    chunk: &mut [u8],
    timeout: Duration,
) -> io::Result<bool> {
    // At most BODY_MAX, which a usize holds.
    let length = length.to_usize().unwrap_or(0);
    let held = (*len - end).min(length);
    head.copy_within(end + held..*len, 0);
    *len -= end + held;
    let mut left = length - held;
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
    arrived: Word,
    first: &[u8],
    request: Option<&Request>,
    status: Word,
    sent: Word,
) {
    let mut line = Vec::from(&b"httpd: "[..]);
    put_addr(&mut line, from);
    line.extend_from_slice(b" - - ");
    // `-` for a clock ntpd has not set, as write_head sends no Date.
    if arrived >= tryhttp::CLOCK_SET {
        line.push(b'[');
        tryhttp::clf_date(arrived, &mut |b: &[u8]| line.extend_from_slice(b));
        line.push(b']');
    } else {
        line.push(b'-');
    }
    line.extend_from_slice(b" \"");
    escape_or_dash(&mut line, first);
    line.extend_from_slice(b"\" ");
    put_decimal(&mut line, status);
    line.push(b' ');
    // CLF's %b: `-` when no byte of body was sent.
    if sent == Word::ZERO {
        line.push(b'-');
    } else {
        put_decimal(&mut line, sent);
    }
    line.extend_from_slice(b" \"");
    let (referer, agent) = request.map_or((None, None), |r| (r.referer, r.user_agent));
    escape_or_dash(&mut line, referer.unwrap_or("").as_bytes());
    line.extend_from_slice(b"\" \"");
    escape_or_dash(&mut line, agent.unwrap_or("").as_bytes());
    line.extend_from_slice(b"\" host=");
    escape_unquoted(&mut line, host_of(request).unwrap_or(""));
    line.extend_from_slice(b" fwd=");
    let fwd = request.map_or(String::new(), |r| r.forwarded_for.join(", "));
    escape_unquoted(&mut line, &fwd);
    line.push(b'\n');
    log.line(line);
}

/// Queue `httpd: FROM: WHY` for the log: a connection that failed.
fn log_error(log: &Log, from: SocketAddrV4, e: &io::Error) {
    let mut line = Vec::from(&b"httpd: "[..]);
    put_addr(&mut line, from);
    line.extend_from_slice(b": ");
    line.extend_from_slice(e.description().as_bytes());
    line.push(b'\n');
    log.line(line);
}

/// `a` as a.b.c.d:PORT, on the end of `out`.
fn put_addr(out: &mut Vec<u8>, a: SocketAddrV4) {
    out.extend_from_slice(Line::new().ip(*a.ip()).str(":").emit(a.port()).as_bytes());
}

/// `n` in decimal, on the end of `out`.
fn put_decimal(out: &mut Vec<u8>, n: Word) {
    n.write_decimal(&mut |digits: &[u8]| out.extend_from_slice(digits));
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
fn escape(log: &mut Vec<u8>, bytes: &[u8]) {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    for &b in bytes {
        if (b' '..=b'~').contains(&b) && b != b'"' && b != b'\\' {
            log.push(b);
        } else {
            log.extend_from_slice(&[b'\\', b'x', HEX[usize::from(b >> 4)], HEX[usize::from(b & 15)]]);
        }
    }
}

/// `bytes` escaped, or `-` for none: a field that is absent or empty.
fn escape_or_dash(log: &mut Vec<u8>, bytes: &[u8]) {
    escape(log, if bytes.is_empty() { b"-" } else { bytes });
}

/// The host or the forwarded-for list, the fields outside quotes:
/// escaped as the others and their spaces too, so that a parser reading
/// up to the next space reads all of it; `-` for none.
fn escape_unquoted(log: &mut Vec<u8>, host: &str) {
    if host.is_empty() {
        log.push(b'-');
        return;
    }
    for (i, part) in host.as_bytes().split(|&b| b == b' ').enumerate() {
        if i > 0 {
            log.extend_from_slice(b"\\x20");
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
        return error(reply, NOT_ALLOWED, allow);
    }
    let Ok(names) = tryhttp::clean_path(r.path) else {
        return error(reply, BAD_REQUEST, Head::default());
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
            return error(reply, MOVED, moved);
        }
        Ok(m) if m.is_dir() => {
            join(&mut path, "index.html");
            match lookup(&path, log) {
                Ok(m) if !m.is_dir() => m,
                Ok(_) => return error(reply, FORBIDDEN, Head::default()),
                Err(code) if code == NOT_FOUND => return error(reply, FORBIDDEN, Head::default()),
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
        return write_head(reply, NOT_MODIFIED, &head);
    }
    // A file the cache may keep is read whole, before the head goes out,
    // and kept if it is still what it was when looked up (its first
    // read failing is answered as below). One the heap has no room for
    // goes out in pieces, as a longer one does.
    let whole = meta.len().to_usize().filter(|&n| {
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
    // connection's loop logs why. One read fills it: the file's first
    // block is longer than it.
    let first = if reply.body {
        let want = meta.len().to_usize().map_or(chunk.len(), |n| n.min(chunk.len()));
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
    write_head(reply, OK, &head)?;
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
        return write_head(reply, NOT_MODIFIED, &head);
    }
    let head = Head {
        content_type: Some(tryhttp::content_type(path.rsplit('/').next().unwrap_or(""))),
        length: Some(meta.len()),
        modified: Some(modified),
        ..Head::default()
    };
    write_head(reply, OK, &head)?;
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
    let got = fill(file, &mut body)?;
    body.truncate(got);
    Ok(Some(body))
}

/// Read into `buf` until it is full or the file ends: how many bytes.
/// One read stops at the end of a block of the file (fsd).
fn fill(file: &mut File, buf: &mut [u8]) -> io::Result<usize> {
    let mut got = 0;
    while got < buf.len() {
        let n = file.read(&mut buf[got..])?;
        if n == 0 {
            break;
        }
        got += n;
    }
    Ok(got)
}

/// `name` added to `path`, after a slash.
fn join(path: &mut String, name: &str) {
    if !path.ends_with('/') {
        path.push('/');
    }
    path.push_str(name);
}

/// What `path` is, or the status to answer when it cannot be looked up.
fn lookup(path: &str, log: &Log) -> Result<Metadata, Word> {
    fs::metadata(path).map_err(|e| status_of(&e, path, log))
}

/// The status for an error looking up, opening or first reading `path`:
/// not there (a name or path too long for any file to have names nothing
/// either), not `_httpd`'s to read, out of memory (503), or anything
/// else (500); those last two are logged.
fn status_of(e: &io::Error, path: &str, log: &Log) -> Word {
    match e.kind() {
        io::ErrorKind::NotFound | io::ErrorKind::NotADirectory | io::ErrorKind::InvalidFilename => {
            NOT_FOUND
        }
        io::ErrorKind::PermissionDenied => FORBIDDEN,
        // fsd short of a page, say: it may pass.
        io::ErrorKind::OutOfMemory => {
            log_path_error(e, path, log);
            UNAVAILABLE
        }
        _ => {
            log_path_error(e, path, log);
            SERVER_ERROR
        }
    }
}

/// Log an error with `path`, whose names are the client's: escaped, so
/// that none can end the line or start one of its own.
fn log_path_error(e: &io::Error, path: &str, log: &Log) {
    let mut line = Vec::from(&b"httpd: "[..]);
    escape(&mut line, path.as_bytes());
    line.extend_from_slice(b": ");
    line.extend_from_slice(e.description().as_bytes());
    line.push(b'\n');
    log.line(line);
}

/// The headers of a reply besides its status line, Date and Connection,
/// each sent if it is set.
#[derive(Default)]
struct Head {
    content_type: Option<&'static str>,
    length: Option<Word>,
    modified: Option<Word>,
    location: Option<String>,
    allow: bool,
}

const OK: Word = Word::new(200);
const MOVED: Word = Word::new(301);
const NOT_MODIFIED: Word = Word::new(304);
const BAD_REQUEST: Word = Word::new(400);
const FORBIDDEN: Word = Word::new(403);
const NOT_FOUND: Word = Word::new(404);
const NOT_ALLOWED: Word = Word::new(405);
const TIMEOUT: Word = Word::new(408);
const TOO_LARGE: Word = Word::new(431);
const SERVER_ERROR: Word = Word::new(500);
const UNAVAILABLE: Word = Word::new(503);

/// Each status and its reason; tryhttp's refusals give 501 too.
const REASONS: [(Word, &str); 12] = [
    (OK, "OK"),
    (MOVED, "Moved Permanently"),
    (NOT_MODIFIED, "Not Modified"),
    (BAD_REQUEST, "Bad Request"),
    (FORBIDDEN, "Forbidden"),
    (NOT_FOUND, "Not Found"),
    (NOT_ALLOWED, "Method Not Allowed"),
    (TIMEOUT, "Request Timeout"),
    (TOO_LARGE, "Request Header Fields Too Large"),
    (SERVER_ERROR, "Internal Server Error"),
    (Word::new(501), "Not Implemented"),
    (UNAVAILABLE, "Service Unavailable"),
];

fn reason(code: Word) -> &'static str {
    REASONS.iter().find(|(c, _)| *c == code).map_or("Internal Server Error", |(_, r)| r)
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
    status: Word,
    /// Bytes of its body sent.
    sent: Word,
}

impl Reply<'_> {
    /// Choose the status; one that leaves the stream out of step with
    /// the client (a refusal, a head too long or too slow) ends the
    /// connection.
    fn status(&mut self, code: Word) {
        self.status = code;
        self.keep &= ![BAD_REQUEST, TIMEOUT, TOO_LARGE].contains(&code);
    }
}

/// Send a reply whose body is its reason, lowercased (`not found\n`),
/// as text; for HEAD, only its head.
fn error(reply: &mut Reply, code: Word, head: Head) -> io::Result<()> {
    let text = reason(code).to_ascii_lowercase() + "\n";
    let head = Head { content_type: Some(TEXT), length: Some(sys::len(text.len())), ..head };
    write_head(reply, code, &head)?;
    if reply.body {
        reply.stream.write_all(text.as_bytes())?;
        reply.sent = sys::len(text.len());
    }
    Ok(())
}

/// Send the status line and headers, in their order, and the empty line;
/// `Connection: close` when the connection ends after the reply.
fn write_head(reply: &mut Reply, code: Word, head: &Head) -> io::Result<()> {
    reply.status(code);
    let mut s = Vec::from(&b"HTTP/1.1 "[..]);
    put_decimal(&mut s, code);
    s.push(b' ');
    s.extend_from_slice(reason(code).as_bytes());
    s.extend_from_slice(b"\r\n");
    let mut date = |s: &mut Vec<u8>, name: &[u8], t: Word| {
        s.extend_from_slice(name);
        tryhttp::http_date(t, &mut |b: &[u8]| s.extend_from_slice(b));
        s.extend_from_slice(b"\r\n");
    };
    let now = SystemTime::now().unix_seconds();
    // No Date from a clock ntpd has not set (RFC 9110 6.6.1).
    if now >= tryhttp::CLOCK_SET {
        date(&mut s, b"Date: ", now);
    }
    if let Some(t) = head.content_type {
        s.extend_from_slice(b"Content-Type: ");
        s.extend_from_slice(t.as_bytes());
        s.extend_from_slice(b"\r\n");
    }
    if let Some(n) = head.length {
        s.extend_from_slice(b"Content-Length: ");
        put_decimal(&mut s, n);
        s.extend_from_slice(b"\r\n");
    }
    if let Some(t) = head.modified {
        date(&mut s, b"Last-Modified: ", t);
    }
    if let Some(l) = &head.location {
        s.extend_from_slice(b"Location: ");
        s.extend_from_slice(l.as_bytes());
        s.extend_from_slice(b"\r\n");
    }
    if head.allow {
        s.extend_from_slice(b"Allow: GET, HEAD\r\n");
    }
    if !reply.keep {
        s.extend_from_slice(b"Connection: close\r\n");
    }
    s.extend_from_slice(b"\r\n");
    reply.stream.write_all(&s)
}

/// Send `file` until its end or `length` bytes, whichever comes first,
/// `buf` at a time, counting them in `reply.sent`. A file shorter than
/// its length ends the reply early, and the connection with it, which
/// tells the client.
fn send_file(reply: &mut Reply, file: &mut File, length: Word, buf: &mut [u8]) -> io::Result<()> {
    while reply.sent < length {
        let want = (length - reply.sent).to_usize().map_or(buf.len(), |n| n.min(buf.len()));
        let n = fill(file, &mut buf[..want])?;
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
    reply.sent = reply.sent + sys::len(piece.len());
    Ok(())
}
