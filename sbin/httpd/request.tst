// A request's head: its first line and the few headers httpd reads, each as
// where it is in the head.

use ascii;
use ascii::trim;
use status::BAD_REQUEST;
use status::NOT_IMPLEMENTED;
use trystd::text;
use trystd::text::Span;
use utf8;

// The largest Content-Length taken: 2^64 - 1.
const LENGTH_MAX: DWord = 18446744073709551615;

pub struct Request {
    pub method: Span,
    // As it came, still encoded; empty when the target is a host alone.
    pub path: Span,
    pub query: Option[Span],     // without its ?
    pub host: Option[Span],      // the target's own if it has one, else the header
    pub since: Option[Span],     // If-Modified-Since
    pub referer: Option[Span],
    pub agent: Option[Span],
    // Every X-Forwarded-For, for the log: a proxy may add a line of its own,
    // and HTTP reads several as one list. Any client can send one, so none is
    // trusted.
    pub forwarded: Vec[Span],
    // Whether the connection may carry another request after this one.
    pub keep: bool,
    pub length: DWord, // of its body
}

impl Request {
    // Whether its path ends in a slash, `head` being what it was parsed from.
    pub fn names_directory(self, head: [Tryte]) -> bool {
        self.path.start == self.path.end || head[self.path.end - 1] == '/'
    }
}

// The next line of `head`, as text::next_line has it, but without its return
// too if the client ended there.
fn next_line(head: [Tryte], inout at: Word) -> Option[Span] {
    let mut line = text::next_line(head, inout at)?;
    if line.start < line.end && line.end == head.len() && head[line.end - 1] as Word == 13 {
        line.end -= 1;
    }
    Some(line)
}

// The first line of what came, for the log.
pub fn first_line(head: [Tryte]) -> Span {
    let mut at = 0;
    next_line(head, inout at).unwrap_or(Span { start: 0, end: 0 })
}

// The request `head` makes, up to and with its empty line, or the status that
// refuses it.
pub fn parse(head: [Tryte]) -> Result[Request, Word] {
    if !utf8::is_utf8(head) {
        return Err(BAD_REQUEST);
    }
    let mut at = 0;
    let line = next_line(head, inout at).ok_or(BAD_REQUEST)?;
    let (asked, modern) = first(head, line).ok_or(BAD_REQUEST)?;
    let mut r = asked;
    let named = r.host.is_some();
    let mut hosts = 0;
    let mut close = false;
    let mut encoded = false;
    let mut length: Option[DWord] = None;
    let mut bad_length = false;
    while let Some(l) = next_line(head, inout at) {
        if l.start == l.end {
            break;
        }
        // Space in a header's name, before its colon or as a folded line
        // (RFC 9112 5.1 and 5.2), is refused: another reader may see a
        // different header there, a Content-Length that this one would skip.
        if ascii::is_blank(head[l.start]) {
            return Err(BAD_REQUEST);
        }
        let colon = match l.of(head).position(fn(t) t == ':') {
            Some(i) => l.start + i,
            None => continue,
        };
        let name = head[l.start..colon];
        if name.any(fn(t) ascii::is_blank(t)) {
            return Err(BAD_REQUEST);
        }
        let value = trim(head, Span { start: colon + 1, end: l.end });
        if ascii::is(name, "host") {
            hosts += 1;
            if !named {
                r.host = Some(value);
            }
        } else if ascii::is(name, "if-modified-since") {
            keep_first(inout r.since, value);
        } else if ascii::is(name, "referer") {
            keep_first(inout r.referer, value);
        } else if ascii::is(name, "user-agent") {
            keep_first(inout r.agent, value);
        } else if ascii::is(name, "x-forwarded-for") {
            r.forwarded.push(value);
        } else if ascii::is(name, "connection") {
            close = close || lists_close(head, value);
        } else if ascii::is(name, "transfer-encoding") {
            encoded = true;
        } else if ascii::is(name, "content-length") {
            match parse_length(value.of(head)) {
                Some(n) => {
                    bad_length = bad_length || length.unwrap_or(n) != n;
                    length = Some(n);
                }
                None => bad_length = true,
            }
        }
    }
    // httpd takes no chunked bodies.
    if encoded && length.is_none() && !bad_length {
        return Err(NOT_IMPLEMENTED);
    }
    if encoded || bad_length || hosts > 1 || (hosts == 0 && modern) {
        return Err(BAD_REQUEST);
    }
    r.keep = modern && !close;
    r.length = length.unwrap_or(0);
    Ok(r)
}

fn keep_first(inout to: Option[Span], value: Span) {
    if to.is_none() {
        to = Some(value);
    }
}

// The first line, METHOD TARGET HTTP/1.x with one space between, and whether
// its version is past 1.0: any other than that is taken as 1.1 (RFC 9110 2.5).
fn first(head: [Tryte], line: Span) -> Option[(Request, bool)] {
    let one = line.start + line.of(head).position(fn(t) t == ' ')?;
    let two = one + 1 + head[one + 1..line.end].position(fn(t) t == ' ')?;
    let version = head[two + 1..line.end];
    if one == line.start || version.len() != 8 || !version[..7].same("HTTP/1.") {
        return None;
    }
    let minor = version[7];
    if minor < '0' || minor > '9' {
        return None;
    }
    let mut target = Span { start: one + 1, end: two };
    let mut host: Option[Span] = None;
    if target.start == target.end {
        return None;
    }
    if head[target.start] != '/' {
        // http://HOST and then the path, if there is one.
        if two - target.start < 7 || !ascii::is(head[target.start..target.start + 7], "http://") {
            return None;
        }
        target.start += 7;
        let n = target.of(head).position(fn(t) t == '/' || t == '?' || t == '#');
        let end = target.start + n.unwrap_or(two - target.start);
        if end == target.start {
            return None;
        }
        host = Some(Span { start: target.start, end: end });
        target.start = end;
    }
    // Without its fragment.
    if let Some(n) = target.of(head).position(fn(t) t == '#') {
        target.end = target.start + n;
    }
    let mut query: Option[Span] = None;
    if let Some(n) = target.of(head).position(fn(t) t == '?') {
        query = Some(Span { start: target.start + n + 1, end: target.end });
        target.end = target.start + n;
    }
    Some((Request {
        method: Span { start: line.start, end: one },
        path: target,
        query: query,
        host: host,
        since: None,
        referer: None,
        agent: None,
        forwarded: Vec::new(),
        keep: false,
        length: 0,
    }, minor != '0'))
}

// Whether a Connection header's list has `close`.
fn lists_close(head: [Tryte], value: Span) -> bool {
    let mut at = value.start;
    while at < value.end {
        let end = at + head[at..value.end].position(fn(t) t == ',').unwrap_or(value.end - at);
        if ascii::is(trim(head, Span { start: at, end: end }).of(head), "close") {
            return true;
        }
        at = end + 1;
    }
    false
}

// Digits only.
fn parse_length(s: [Tryte]) -> Option[DWord] {
    if s.len() == 0 {
        return None;
    }
    let mut n: DWord = 0;
    for t in s {
        if t < '0' || t > '9' {
            return None;
        }
        n = n * 10 + (t as Word - '0') as DWord;
        if n > LENGTH_MAX {
            return None;
        }
    }
    Some(n)
}
