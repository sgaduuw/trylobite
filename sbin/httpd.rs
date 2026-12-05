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
#![no_std]

use core::fmt::Write as _;
use tryhttp::{Config, Request};
use trystd::fs::{self, File, Metadata};
use trystd::net::{self, TcpListener, TcpStream};
use trystd::prelude::*;
use trystd::process::Message;
use trystd::time::SystemTime;

trystd::main!(run);

const USAGE: &str = "usage: httpd [-n COUNT] [-p PORT]";
/// The most a request head may take, its empty line too.
const HEAD_MAX: usize = 4096;
/// Bytes of a file sent at a time: one TCP segment of a page-sized
/// frame (19,683 less 54 octets of headers). ipd sends each write as it
/// comes, so this is the size of the segments httpd's replies go out in,
/// and every write costs system calls and scheduling whatever its size.
/// The buffer is on main's stack, which grows as it is reached.
const CHUNK: usize = 19_629;
const TEXT: &str = "text/plain; charset=utf-8";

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

    let mut served = 0;
    while count.is_none_or(|n| served < n) {
        let (stream, from) = listener.accept()?;
        if let Err(e) = serve(stream, from, &config) {
            eprintln!("httpd: {from}: {e}");
        }
        served += 1;
    }
    Ok(0)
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

/// Answer one request on `stream`, and log it.
fn serve(mut stream: TcpStream, from: net::SocketAddrV4, config: &Config) -> io::Result<()> {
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
    let parsed = end.map(|end| tryhttp::parse_request(&head[..end]));
    let request = parsed.as_ref().and_then(|p| p.as_ref().ok());
    let host = request.and_then(|r| r.host).filter(|h| !h.is_empty());
    let (status, sent) = match &parsed {
        None => error(&mut stream, 431, true, Head::default())?,
        Some(Err(refusal)) => error(&mut stream, refusal.status(), true, Head::default())?,
        Some(Ok(r)) => answer(&mut stream, r, config.root_for(host))?,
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
    eprint!("{log}");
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

/// Answer a request that parsed, from `root`: its status and the bytes
/// of body sent.
fn answer(stream: &mut TcpStream, r: &Request, root: &str) -> io::Result<(u16, u64)> {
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
    let meta = match lookup(&path) {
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
            match lookup(&path) {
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
        Err(e) => return error(stream, status_of(&e, &path), get, Head::default()),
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
    let sent = if get { send_file(stream, &mut file, meta.len())? } else { 0 };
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
fn lookup(path: &str) -> Result<Metadata, u16> {
    fs::metadata(path).map_err(|e| status_of(&e, path))
}

/// The status for an error looking up or opening `path`: not there (a
/// name or path too long for any file to have names nothing either),
/// not `_httpd`'s to read, or anything else, which is logged.
fn status_of(e: &io::Error, path: &str) -> u16 {
    match e.kind() {
        io::ErrorKind::NotFound | io::ErrorKind::NotADirectory | io::ErrorKind::InvalidFilename => {
            404
        }
        io::ErrorKind::PermissionDenied => 403,
        _ => {
            // The path's names are the client's: escaped, so that none
            // can end the line or start one of its own.
            let mut log = String::from("httpd: ");
            escape(&mut log, path.as_bytes());
            let _ = writeln!(log, ": {e}");
            eprint!("{log}");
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

/// Send `file` until its end or `length` bytes, whichever comes first, a
/// buffer at a time: the bytes sent. A file shorter than its length ends
/// the reply early, and the closed connection tells the client.
fn send_file(stream: &mut TcpStream, file: &mut File, length: u64) -> io::Result<u64> {
    let mut buf = [0u8; CHUNK];
    let mut sent = 0;
    while sent < length {
        let want = (length - sent).min(CHUNK as u64) as usize;
        let n = file.read(&mut buf[..want])?;
        if n == 0 {
            break;
        }
        stream.write_all(&buf[..n])?;
        sent += n as u64;
    }
    Ok(sent)
}
