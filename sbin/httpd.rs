//! httpd [-n COUNT] [-p PORT]: serve static files over HTTP/1.0 on PORT
//! (80 if not given), one request a connection, from a document root:
//! `wwwroot` (/var/www if not set), or the root of the vhost whose name
//! the request's host gives, keys of the environment svcd makes of its
//! service file (tryhttp::config). GET and HEAD of a file answer with
//! its bytes, content type and modification time, a 304 if it has not
//! changed since If-Modified-Since; a directory redirects to its name
//! with a slash, which serves its index.html. The file goes out in
//! pieces, so its size is the disk's to bound, not the heap's.
//!
//! It says its URL on standard output, which it then closes, so that a
//! pipe can hand it on (`httpd -n 1 | fetch -`), and each request on
//! standard error in the Combined Log Format, `httpd: FROM - - [TIME]
//! "REQUEST LINE" STATUS BYTES "REFERER" "USER-AGENT" host=HOST`: FROM
//! the client's address and port, TIME as `15/Jan/2027:08:00:00 +0000`
//! (UTC, when the request came; a bare `-` and no brackets while the
//! clock is unset), BYTES `-` when none were sent, `-` for a REFERER,
//! USER-AGENT or HOST the request lacks, and every byte of the request
//! line and those three outside printable ASCII, `"` and `\` as \xHH.
//! It serves COUNT requests and ends, or for ever. A wrong
//! argument gives the usage and exit code 2; a config that does not
//! hold, or a root that is not a directory, says why and exits 1. In
//! Rust, over trystd's net (a TcpListener) and fs, with tryhttp for
//! everything that does no I/O.
//!
//! Several clients at once: main accepts, gives each connection
//! `timeout` seconds for a read or a write to make progress, and queues
//! it for a pool of `workers` threads; one logger thread writes the log
//! lines they queue, so that no worker waits on standard error, and a
//! line that finds the log queue full is dropped and counted instead.
//! With -n, the worker that answers the COUNTth request ends the
//! connection queue; the last worker to stop waits for the logger to
//! write every queued line, then ends the process.
#![no_std]

extern crate alloc;

use alloc::collections::VecDeque;
use core::fmt::Write as _;
use tryhttp::{Config, Request};
use trystd::fs::{self, File, Metadata};
use trystd::net::{self, SocketAddrV4, TcpListener, TcpStream};
use trystd::prelude::*;
use trystd::process::Message;
use trystd::sync::atomic::{AtomicU32, Ordering};
use trystd::sync::{Arc, Condvar, Mutex};
use trystd::thread::{self, JoinHandle};
use trystd::time::{Duration, SystemTime};

trystd::main!(run);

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
        let state = self.state.lock().unwrap();
        let mut state =
            self.room.wait_while(state, |(q, closed)| !*closed && q.len() >= self.bound).unwrap();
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
        let mut state = self.state.lock().unwrap();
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
        let state = self.state.lock().unwrap();
        let mut state =
            self.items.wait_while(state, |(q, closed)| q.is_empty() && !*closed).unwrap();
        let item = state.0.pop_front();
        drop(state);
        if item.is_some() {
            self.room.notify_one();
        }
        item
    }

    /// Let no more in, and wake every thread waiting on the queue.
    fn close(&self) {
        self.state.lock().unwrap().1 = true;
        self.items.notify_all();
        self.room.notify_all();
    }

    fn is_empty(&self) -> bool {
        self.state.lock().unwrap().0.is_empty()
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

/// What main, the workers and the logger share.
struct Shared {
    config: Config,
    /// Accepted connections, for the workers; closed when httpd ends.
    conns: Queue<(TcpStream, SocketAddrV4)>,
    log: Log,
    /// Requests to answer before ending (-n), or None for no end.
    count: Option<u32>,
    /// Requests claimed so far, answered or about to be (-n only).
    claimed: AtomicU32,
    /// Workers not yet stopped.
    running: AtomicU32,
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
    let listener = TcpListener::bind((net::Ipv4Addr::UNSPECIFIED, port))?;
    println!("http://{}/", listener.local_addr()?);
    io::stdout().flush()?;
    // Standard output is done with, so that whoever reads it sees its end.
    drop(fs::OwnedFd::from_raw(trystd::sys::STDOUT));
    if count == Some(0) {
        return Ok(0);
    }

    let timeout = Some(Duration::from_secs(config.timeout.into()));
    let workers = config.workers;
    let shared = Arc::new(Shared {
        conns: Queue::new(workers),
        log: Log { lines: Queue::new(LOG_LINES), dropped: AtomicU32::new(0) },
        count,
        claimed: AtomicU32::new(0),
        running: AtomicU32::new(workers as u32),
        logger: Mutex::new(None),
        config,
    });
    let theirs = shared.clone();
    let logger = thread::Builder::new().spawn(move || log_lines(&theirs.log))?;
    *shared.logger.lock().unwrap() = Some(logger);
    for _ in 0..workers {
        let theirs = shared.clone();
        // Never joined: the last worker ends the process.
        drop(thread::Builder::new().spawn(move || work(&theirs))?);
    }

    loop {
        let (stream, from) = listener.accept()?;
        let limited =
            stream.set_read_timeout(timeout).and_then(|()| stream.set_write_timeout(timeout));
        if let Err(e) = limited {
            shared.log.line(format!("httpd: {from}: {e}\n"));
        } else if !shared.conns.push((stream, from)) {
            break;
        }
    }
    // Ending (-n). Nothing wakes an accept, so the workers end the
    // process, this thread with it; until then, a connection that comes
    // is closed at once rather than left waiting in ipd.
    loop {
        if listener.accept().is_err() {
            thread::sleep(Duration::from_secs(1));
        }
    }
}

/// A worker: serve connections from the queue until it closes. The last
/// worker to stop waits for the logger to write every line, then ends
/// the process.
fn work(shared: &Shared) {
    let mut chunk = vec![0u8; CHUNK];
    while let Some((stream, from)) = shared.conns.pop() {
        if let Err(e) = serve(stream, from, shared, &mut chunk) {
            shared.log.line(format!("httpd: {from}: {e}\n"));
        }
        if shared.ended() {
            shared.conns.close();
        }
    }
    if shared.running.fetch_sub(1, Ordering::AcqRel) == 1 {
        shared.log.lines.close();
        let logger = shared.logger.lock().unwrap().take();
        if let Some(logger) = logger {
            let _ = logger.join();
        }
        process::exit(0);
    }
}

/// The logger: write queued lines to standard error until the queue
/// closes, as many as are queued in one write, after a count of those
/// dropped since the last.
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
        for _ in 1..LOG_LINES {
            if log.lines.is_empty() {
                break;
            }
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

/// Answer one request on `stream`, and log it; or, once httpd has
/// answered COUNT, close it unanswered and unlogged.
fn serve(
    mut stream: TcpStream,
    from: SocketAddrV4,
    shared: &Shared,
    chunk: &mut [u8],
) -> io::Result<()> {
    let arrived = SystemTime::now().unix_seconds();
    // The request head, up to its empty line or the client's end.
    let mut head = vec![0u8; HEAD_MAX];
    let mut len = 0;
    let end = loop {
        if let Some(end) = head_end(&head[..len]) {
            break Some(end);
        }
        if len == HEAD_MAX {
            break None;
        }
        match stream.read(&mut head[len..])? {
            0 => break Some(len),
            n => len += n,
        }
    };
    if !shared.claim() {
        return Ok(());
    }
    let parsed = end.map(|end| tryhttp::parse_request(&head[..end]));
    let request = parsed.as_ref().and_then(|p| p.as_ref().ok());
    let host = request.and_then(|r| r.host).filter(|h| !h.is_empty());
    let (status, sent) = match &parsed {
        None => error(&mut stream, 431, true, Head::default())?,
        Some(Err(refusal)) => error(&mut stream, refusal.status(), true, Head::default())?,
        Some(Ok(r)) => {
            let root = shared.config.root_for(host);
            answer(&mut stream, r, root, &shared.log, chunk)?
        }
    };

    let first = head[..len].split(|&c| c == b'\n').next().unwrap_or(&[]);
    let mut log = format!("httpd: {from} - - ");
    // `-` for a clock ntpd has not set, as write_head sends no Date.
    if arrived >= tryhttp::CLOCK_SET {
        let _ = write!(log, "[{}]", tryhttp::clf_date(arrived));
    } else {
        log.push('-');
    }
    log.push_str(" \"");
    escape_or_dash(&mut log, first.strip_suffix(b"\r").unwrap_or(first));
    let _ = write!(log, "\" {status} ");
    // CLF's %b: `-` when no byte of body was sent.
    if sent == 0 {
        log.push('-');
    } else {
        let _ = write!(log, "{sent}");
    }
    log.push_str(" \"");
    let (referer, agent) = request.map_or((None, None), |r| (r.referer, r.user_agent));
    escape_or_dash(&mut log, referer.unwrap_or("").as_bytes());
    log.push_str("\" \"");
    escape_or_dash(&mut log, agent.unwrap_or("").as_bytes());
    log.push_str("\" host=");
    escape_host(&mut log, host.unwrap_or(""));
    log.push('\n');
    shared.log.line(log);
    Ok(())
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

/// The host, the one field outside quotes: escaped as the others and
/// its spaces too, so that a parser reading up to the next space reads
/// all of it; `-` for none.
fn escape_host(log: &mut String, host: &str) {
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
/// `chunk`: its status and the bytes of body sent.
fn answer(
    stream: &mut TcpStream,
    r: &Request,
    root: &str,
    log: &Log,
    chunk: &mut [u8],
) -> io::Result<(u16, u64)> {
    let get = r.method == "GET";
    if !get && r.method != "HEAD" {
        let allow = Head { allow: true, ..Head::default() };
        return error(stream, 405, true, allow);
    }
    let Ok(names) = tryhttp::clean_path(r.path) else {
        return error(stream, 400, get, Head::default());
    };
    let mut path = String::from(root);
    for name in &names {
        join(&mut path, name);
    }
    let meta = match lookup(&path, log) {
        Ok(m) if m.is_dir() && !r.path.ends_with('/') => {
            let mut location = tryhttp::encode_path(&names, true);
            if let Some(q) = r.query {
                location.push('?');
                location.push_str(&tryhttp::encode_query(q));
            }
            let moved = Head { location: Some(location), ..Head::default() };
            return error(stream, 301, get, moved);
        }
        Ok(m) if m.is_dir() => {
            join(&mut path, "index.html");
            match lookup(&path, log) {
                Ok(m) if !m.is_dir() => m,
                Ok(_) | Err(404) => return error(stream, 403, get, Head::default()),
                Err(code) => return error(stream, code, get, Head::default()),
            }
        }
        Ok(m) => m,
        Err(code) => return error(stream, code, get, Head::default()),
    };
    let mut file = match File::open(&path) {
        Ok(file) => file,
        Err(e) => return error(stream, status_of(&e, &path, log), get, Head::default()),
    };
    let modified = meta.modified()?.unix_seconds();
    let since = r.if_modified_since.and_then(tryhttp::parse_http_date);
    if since.is_some_and(|t| t >= modified) {
        let head = Head { modified: Some(modified), ..Head::default() };
        write_head(stream, 304, &head)?;
        return Ok((304, 0));
    }
    let head = Head {
        content_type: Some(tryhttp::content_type(path.rsplit('/').next().unwrap_or(""))),
        length: Some(meta.len()),
        modified: Some(modified),
        ..Head::default()
    };
    write_head(stream, 200, &head)?;
    let sent = if get { send_file(stream, &mut file, meta.len(), chunk)? } else { 0 };
    Ok((200, sent))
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

/// The status for an error looking up or opening `path`: not there (a
/// name or path too long for any file to have names nothing either),
/// not `_httpd`'s to read, or anything else, which is logged.
fn status_of(e: &io::Error, path: &str, log: &Log) -> u16 {
    match e.kind() {
        io::ErrorKind::NotFound | io::ErrorKind::NotADirectory | io::ErrorKind::InvalidFilename => {
            404
        }
        io::ErrorKind::PermissionDenied => 403,
        _ => {
            // The path's names are the client's: escaped, so that none
            // can end the line or start one of its own.
            let mut line = String::from("httpd: ");
            escape(&mut line, path.as_bytes());
            let _ = writeln!(line, ": {e}");
            log.line(line);
            500
        }
    }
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
        431 => "Request Header Fields Too Large",
        501 => "Not Implemented",
        _ => "Internal Server Error",
    }
}

/// Send a reply whose body is its reason, lowercased (`not found\n`),
/// as text, if `body` (not for HEAD): its status and the bytes of body
/// sent.
fn error(stream: &mut TcpStream, code: u16, body: bool, head: Head) -> io::Result<(u16, u64)> {
    let text = reason(code).to_ascii_lowercase() + "\n";
    let head = Head { content_type: Some(TEXT), length: Some(text.len() as u64), ..head };
    write_head(stream, code, &head)?;
    if !body {
        return Ok((code, 0));
    }
    stream.write_all(text.as_bytes())?;
    Ok((code, text.len() as u64))
}

/// Send the status line and headers, in their order, and the empty line.
fn write_head(stream: &mut TcpStream, code: u16, head: &Head) -> io::Result<()> {
    let mut s = format!("HTTP/1.0 {code} {}\r\n", reason(code));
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
    s.push_str("Connection: close\r\n\r\n");
    stream.write_all(s.as_bytes())
}

/// Send `file` until its end or `length` bytes, whichever comes first,
/// `buf` at a time: the bytes sent. A file shorter than its length ends
/// the reply early, and the closed connection tells the client.
fn send_file(
    stream: &mut TcpStream,
    file: &mut File,
    length: u64,
    buf: &mut [u8],
) -> io::Result<u64> {
    let mut sent = 0;
    while sent < length {
        let want = (length - sent).min(buf.len() as u64) as usize;
        let n = file.read(&mut buf[..want])?;
        if n == 0 {
            break;
        }
        stream.write_all(&buf[..n])?;
        sent += n as u64;
    }
    Ok(sent)
}
