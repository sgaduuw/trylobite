// The answer to a request that parsed: a file, sent whole from memory or in
// pieces from the disk, or why there is none.

use body::Body;
use cache;
use date;
use escape;
use log::Log;
use mime;
use path;
use reply;
use reply::Reply;
use request::Request;
use shared::Shared;
use status::BAD_REQUEST;
use status::FORBIDDEN;
use status::MOVED;
use status::NOT_ALLOWED;
use status::NOT_FOUND;
use status::NOT_MODIFIED;
use status::OK;
use status::SERVER_ERROR;
use status::UNAVAILABLE;
use layout::E_ACCES;
use layout::E_NAMETOOLONG;
use layout::E_NOENT;
use layout::E_NOMEM;
use layout::E_NOTDIR;
use layout::E_PERM;
use layout::PAGE;
use trystd::error;
use trystd::fs;
use trystd::fs::Stat;
use trystd::io;
use trystd::time;

// Trytes of a file sent at a time: one TCP segment of a frame a page long,
// less 54 octets of headers. ipd sends each write as it comes, and each costs
// calls whatever its size.
const PIECE: Word = 19629;
// A worker's room for them: a block, as a read stops at the end of one.
pub const ROOM: Word = PAGE;

// Answer `r`, parsed from `head`, from the document root `root`, the file
// going through `room`.
pub fn answer(
    inout reply: Reply, head: [Tryte], r: Request, root: [Tryte], shared: Shared, inout room: [Tryte],
) -> Result[(), Word] {
    let method = r.method.of(head);
    if !method.same("GET") && !method.same("HEAD") {
        return reply.error_with(NOT_ALLOWED, "Allow", "GET, HEAD");
    }
    let names = match path::clean(r.path.of(head)) {
        Some(names) => names,
        None => return reply.error(BAD_REQUEST),
    };
    // A root that ends in a slash has it once.
    let mut at = Vec::of(if root[root.len() - 1] == '/' { root[..root.len() - 1] } else { root });
    at.append(names[..]);
    let now = time::uptime_nanos();
    let recheck = shared.config.recheck;
    if recheck > 0 {
        // Looked up less than `recheck` ago, it goes out as it was then,
        // without asking fsd.
        let mut kept = shared.cache.with(fn(inout c) c.fresh(at[..], now));
        if kept.is_none() && r.names_directory(head) {
            let whole = at.len();
            at.append("/index.html");
            kept = shared.cache.with(fn(inout c) c.fresh(at[..], now));
            if kept.is_none() {
                at.truncate(whole);
            }
        }
        if let Some(body) = kept {
            return send_body(inout reply, head, r, at[..], body);
        }
    }
    // Nothing is left of the root `/` alone.
    let mut stat = match look_up(if at.is_empty() { "/" } else { at[..] }, shared.log) {
        Ok(stat) => stat,
        Err(code) => return reply.error(code),
    };
    if stat.is_dir() {
        if !r.names_directory(head) {
            let mut to = String::new();
            path::encode(inout to, names[..]);
            to.append("/");
            if let Some(query) = r.query {
                to.append("?");
                path::encode_query(inout to, query.of(head));
            }
            return reply.error_with(MOVED, "Location", to[..]);
        }
        at.append("/index.html");
        stat = match look_up(at[..], shared.log) {
            Ok(stat) => stat,
            Err(code) => return reply.error(if code == NOT_FOUND { FORBIDDEN } else { code }),
        };
        if stat.is_dir() {
            return reply.error(FORBIDDEN);
        }
    }
    let until = now + recheck as DWord * 1000000000;
    if let Some(body) = shared.cache.with(fn(inout c) c.get(at[..], stat, until)) {
        // The file it was when it was read: no open, and no reads (#293).
        return send_body(inout reply, head, r, at[..], body);
    }
    let file = match fs::open(at[..]) {
        Ok(file) => file,
        Err(e) => return reply.error(status_of(e, at[..], shared.log)),
    };
    if is_current(head, r, stat) {
        return send_not_modified(inout reply, stat);
    }
    if reply.body && shared.cache.with(fn(inout c) c.fits(stat.size)) {
        match read_whole(file.fd(), stat.size, inout room) {
            Ok(Some(bytes)) => {
                let body = Body::new(stat, bytes);
                // Kept if it is still what it was before the read: a change
                // since then moves its ctime, or its inode.
                let same = fs::stat(at[..]).map(fn(new) cache::unchanged(new, stat)).unwrap_or(false);
                if same && body.len() == stat.size {
                    shared.cache.with(fn(inout c) c.put(at[..], body.share(), until));
                }
                return send_body(inout reply, head, r, at[..], body);
            }
            Ok(None) => {} // no memory for it: in pieces then
            Err(e) => return reply.error(status_of(e, at[..], shared.log)),
        }
    }
    // The first piece is read before the head goes out, so that a read that
    // fails, fsd being short of a page, say, has a status that says so (#233).
    // One read fills it: a block is longer.
    let mut n = 0;
    if reply.body && stat.size > 0 {
        n = match io::read(file.fd(), inout room[..stat.size.min(PIECE)]) {
            Ok(n) => n,
            Err(e) => return reply.error(status_of(e, at[..], shared.log)),
        };
    }
    send_ok_head(inout reply, at[..], stat)?;
    if !reply.body {
        return Ok(());
    }
    // Then as many as there are, each filled, where a read alone would leave
    // the end of a block a segment of its own.
    while n > 0 {
        reply.send(room[..n])?;
        n = fill(file.fd(), inout room[..(stat.size - reply.sent).min(PIECE)])?;
    }
    end_early(inout reply, stat);
    Ok(())
}

// Send `body`, the file at `path`, or say that it is what the client has.
fn send_body(inout reply: Reply, head: [Tryte], r: Request, path: [Tryte], body: Body) -> Result[(), Word] {
    if is_current(head, r, body.stat()) {
        return send_not_modified(inout reply, body.stat());
    }
    send_ok_head(inout reply, path, body.stat())?;
    if !reply.body {
        return Ok(());
    }
    let bytes = body.bytes();
    while reply.sent < bytes.len() {
        reply.send(bytes[reply.sent..(reply.sent + PIECE).min(bytes.len())])?;
    }
    end_early(inout reply, body.stat());
    Ok(())
}

// A file that was shorter than its length by the time it was read ends the
// connection too, which tells the client.
fn end_early(inout reply: Reply, stat: Stat) {
    if reply.sent < stat.size {
        reply.keep = false;
    }
}

// Whether the client has this file: it has not changed since
// If-Modified-Since.
fn is_current(head: [Tryte], r: Request, stat: Stat) -> bool {
    r.since.and_then(fn(s) date::parse(s.of(head))).is_some_and(fn(t) t >= stat.mtime.secs)
}

fn send_not_modified(inout reply: Reply, stat: Stat) -> Result[(), Word] {
    let mut out = reply.begin(NOT_MODIFIED);
    reply::date_header(inout out, "Last-Modified", stat.mtime.secs);
    reply.send_head(out)
}

fn send_ok_head(inout reply: Reply, path: [Tryte], stat: Stat) -> Result[(), Word] {
    let mut out = reply.begin(OK);
    reply::header(inout out, "Content-Type", mime::type_of(path)[..]);
    reply::header(inout out, "Content-Length", format("{}", stat.size)[..]);
    reply::date_header(inout out, "Last-Modified", stat.mtime.secs);
    reply.send_head(out)
}

// What `fd` has, `size` trytes at most, or None if there is no memory for
// them.
fn read_whole(fd: Word, size: Word, inout room: [Tryte]) -> Result[Option[Vec[Tryte]], Word] {
    let mut bytes: Vec[Tryte] = Vec::new();
    if !bytes.try_reserve(size) {
        return Ok(None);
    }
    while bytes.len() < size {
        let want = (size - bytes.len()).min(room.len());
        let n = io::read(fd, inout room[..want])?;
        if n == 0 {
            break;
        }
        bytes.append(room[..n]);
    }
    Ok(Some(bytes))
}

// Read into `buf` until it is full or the file ends: how much.
fn fill(fd: Word, inout buf: [Tryte]) -> Result[Word, Word] {
    let mut got = 0;
    while got < buf.len() {
        let n = io::read(fd, inout buf[got..])?;
        if n == 0 {
            break;
        }
        got += n;
    }
    Ok(got)
}

// What is at `path`, or the status that says why it cannot be looked up.
fn look_up(path: [Tryte], log: Log) -> Result[Stat, Word] {
    fs::stat(path).map_err(fn(e) status_of(e, path, log))
}

// The status for error `code` of looking up, opening or first reading `path`.
// A name too long for any file is one that is not there. What is not the
// client's doing is logged, the path escaped, as its names are the client's.
fn status_of(code: Word, path: [Tryte], log: Log) -> Word {
    if code == E_NOENT || code == E_NOTDIR || code == E_NAMETOOLONG {
        return NOT_FOUND;
    }
    if code == E_PERM || code == E_ACCES {
        return FORBIDDEN;
    }
    let mut line = String::of("httpd: ");
    escape::quoted(inout line, path);
    line.append(": ");
    error::say(inout line, code);
    line.append("\n");
    log.line(line[..]);
    if code == E_NOMEM { UNAVAILABLE } else { SERVER_ERROR }
}
