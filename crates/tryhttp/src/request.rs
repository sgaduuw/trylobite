//! A request head: the request line and the few headers httpd reads.
use alloc::string::String;
use alloc::vec::Vec;
use trynum::{DWord, Word};

/// The protocol version a request speaks. Any `HTTP/1.x` other than
/// `HTTP/1.0` is taken as 1.1 (RFC 9110 2.5).
#[cfg_attr(test, derive(Debug))]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Version {
    Http10,
    Http11,
}

/// Why a request head is not served; each is answered with
/// [`Refusal::status`].
#[cfg_attr(test, derive(Debug))]
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// Not `METHOD TARGET HTTP/1.x`, or a target httpd does not take.
    Malformed,
    /// Whitespace in a header's name, before its colon or as a folded
    /// line (RFC 9112 5.1 and 5.2): another reader may see a different
    /// header there, a Content-Length this one would skip.
    SpaceInName,
    /// HTTP/1.1 without a `Host` header.
    NoHost,
    TwoHosts,
    /// A `Content-Length` that is not digits, or two that differ.
    BadLength,
    LengthAndEncoding,
    /// A `Transfer-Encoding`: httpd takes no chunked bodies.
    Encoding,
}

impl Refusal {
    pub fn status(&self) -> u16 {
        match self {
            Self::Encoding => 501,
            _ => 400,
        }
    }

    /// `status` as a word, which replaces it in #223.
    pub fn status_w(&self) -> Word {
        match self {
            Self::Encoding => Word::new(501),
            _ => Word::new(400),
        }
    }

    /// The refusal in words, for a log.
    pub fn message(&self) -> &'static str {
        match self {
            Self::Malformed => "malformed request",
            Self::SpaceInName => "whitespace in a header name",
            Self::NoHost => "HTTP/1.1 request without Host",
            Self::TwoHosts => "two Host headers",
            Self::BadLength => "bad Content-Length",
            Self::LengthAndEncoding => "Content-Length with Transfer-Encoding",
            Self::Encoding => "Transfer-Encoding not implemented",
        }
    }
}

/// A parsed request head, borrowing from the bytes it was parsed from.
#[cfg_attr(test, derive(Debug))]
#[derive(PartialEq, Eq)]
pub struct Request<'a> {
    pub method: &'a str,
    /// Starts with `/`, still percent-encoded.
    pub path: &'a str,
    /// Without the `?`.
    pub query: Option<&'a str>,
    /// From the absolute-form target when there was one, else the `Host`
    /// header. Raw: see [`normalise_host`].
    pub host: Option<&'a str>,
    pub if_modified_since: Option<&'a str>,
    /// The `Referer` header, for the log.
    pub referer: Option<&'a str>,
    /// The `User-Agent` header, for the log.
    pub user_agent: Option<&'a str>,
    /// Every `X-Forwarded-For` header, in order, for the log: a proxy may
    /// add a line of its own rather than append to the list, and HTTP
    /// reads several as one list joined with `, `. Recorded, not trusted:
    /// any client can send one.
    pub forwarded_for: Vec<&'a str>,
    /// The request line as received, for the log.
    pub line: &'a str,
    pub version: Version,
    /// A `Connection` header lists the `close` token.
    pub close: bool,
    pub content_length: Option<u64>,
}

impl Request<'_> {
    /// `content_length` as a double word, which holds every `u64`; it
    /// replaces the field in #223.
    pub fn content_length_w(&self) -> Option<DWord> {
        self.content_length.map(|n| DWord::new(n.into()))
    }

    /// Whether the connection may carry another request after this one.
    pub fn keep_alive(&self) -> bool {
        self.version == Version::Http11 && !self.close
    }
}

fn parse_version(v: &str) -> Option<Version> {
    match v.strip_prefix("HTTP/")?.as_bytes() {
        b"1.0" => Some(Version::Http10),
        [b'1', b'.', d] if d.is_ascii_digit() => Some(Version::Http11),
        _ => None,
    }
}

/// A `Content-Length` value: digits only, and fits a `u64`. Summed by
/// hand: `str::parse` needs `llvm.umul.with.overflow`, which detrytus
/// does not compile.
fn parse_length(v: &str) -> Option<u64> {
    if v.is_empty() {
        return None;
    }
    let mut n: u64 = 0;
    for c in v.bytes() {
        let d = u64::from(c.checked_sub(b'0').filter(|d| *d <= 9)?);
        if n > (u64::MAX - d) / 10 {
            return None;
        }
        n = n * 10 + d;
    }
    Some(n)
}

/// Splits a target after its authority (or at its start) into path and
/// query, dropping the fragment. An empty path becomes `/`.
fn split_target(rest: &str) -> (&str, Option<&str>) {
    let rest = rest.split('#').next().unwrap_or("");
    let (path, query) = match rest.split_once('?') {
        Some((p, q)) => (p, Some(q)),
        None => (rest, None),
    };
    (if path.is_empty() { "/" } else { path }, query)
}

/// Path, query and the host an absolute-form target carries.
type Target<'a> = (&'a str, Option<&'a str>, Option<&'a str>);

fn parse_target(target: &str) -> Option<Target<'_>> {
    if target.starts_with('/') {
        let (path, query) = split_target(target);
        return Some((path, query, None));
    }
    let scheme = target.get(..7)?;
    if !scheme.eq_ignore_ascii_case("http://") {
        return None;
    }
    let rest = &target[7..];
    let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let (authority, tail) = rest.split_at(end);
    if authority.is_empty() {
        return None;
    }
    let (path, query) = split_target(tail);
    Some((path, query, Some(authority)))
}

/// Parses everything up to and including the empty line, or says why
/// not: see [`Refusal`] for the checks, in the order they are made.
pub fn parse_request(head: &[u8]) -> Result<Request<'_>, Refusal> {
    let text = core::str::from_utf8(head).map_err(|_| Refusal::Malformed)?;
    let mut lines = text.split('\n').map(|l| l.strip_suffix('\r').unwrap_or(l));
    let line = lines.next().unwrap_or("");
    let mut words = line.split(' ');
    let (Some(method), Some(target), Some(version), None) =
        (words.next(), words.next(), words.next(), words.next())
    else {
        return Err(Refusal::Malformed);
    };
    let version = parse_version(version).ok_or(Refusal::Malformed)?;
    if method.is_empty() {
        return Err(Refusal::Malformed);
    }
    let (path, query, absolute_host) = parse_target(target).ok_or(Refusal::Malformed)?;
    let (mut host, mut hosts, mut if_modified_since) = (None, 0, None);
    let (mut referer, mut user_agent) = (None, None);
    let mut forwarded_for = Vec::new();
    let (mut close, mut encoding) = (false, false);
    // The one Content-Length so far, and whether any was unusable or
    // differed from another.
    let (mut length, mut bad_length) = (None, false);
    for l in lines.take_while(|l| !l.is_empty()) {
        // A folded line, whether or not it has a colon.
        if l.starts_with([' ', '\t']) {
            return Err(Refusal::SpaceInName);
        }
        let Some((name, value)) = l.split_once(':') else {
            continue;
        };
        if name.contains([' ', '\t']) {
            return Err(Refusal::SpaceInName);
        }
        let value = value.trim_matches([' ', '\t']);
        if name.eq_ignore_ascii_case("host") {
            hosts += 1;
            host = host.or(Some(value));
        } else if name.eq_ignore_ascii_case("if-modified-since") && if_modified_since.is_none() {
            if_modified_since = Some(value);
        } else if name.eq_ignore_ascii_case("referer") && referer.is_none() {
            referer = Some(value);
        } else if name.eq_ignore_ascii_case("user-agent") && user_agent.is_none() {
            user_agent = Some(value);
        } else if name.eq_ignore_ascii_case("x-forwarded-for") {
            forwarded_for.push(value);
        } else if name.eq_ignore_ascii_case("connection") {
            close |= value
                .split(',')
                .any(|t| t.trim_matches([' ', '\t']).eq_ignore_ascii_case("close"));
        } else if name.eq_ignore_ascii_case("transfer-encoding") {
            encoding = true;
        } else if name.eq_ignore_ascii_case("content-length") {
            match (parse_length(value), length) {
                (None, _) => bad_length = true,
                (Some(n), Some(m)) if n != m => bad_length = true,
                (Some(n), _) => length = Some(n),
            }
        }
    }
    if encoding {
        let both = length.is_some() || bad_length;
        return Err(if both {
            Refusal::LengthAndEncoding
        } else {
            Refusal::Encoding
        });
    }
    if bad_length {
        return Err(Refusal::BadLength);
    }
    if hosts > 1 {
        return Err(Refusal::TwoHosts);
    }
    if hosts == 0 && version == Version::Http11 {
        return Err(Refusal::NoHost);
    }
    Ok(Request {
        method,
        path,
        query,
        host: absolute_host.or(host),
        if_modified_since,
        referer,
        user_agent,
        forwarded_for,
        line,
        version,
        close,
        content_length: length,
    })
}

/// A host name to compare against a vhost: no `:port`, one trailing `.`
/// dropped, ASCII lowercase.
pub fn normalise_host(host: &str) -> String {
    let name = host.split(':').next().unwrap_or("");
    name.strip_suffix('.').unwrap_or(name).to_ascii_lowercase()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn origin() {
        let r = parse_request(b"GET /a/b?x=1#f HTTP/1.1\r\nhost: Ex.NL:80\r\nIF-MODIFIED-SINCE:  Sun, 06 Nov 1994 08:49:37 GMT \r\n\r\n").unwrap();
        assert_eq!(
            (r.method, r.path, r.query, r.host),
            ("GET", "/a/b", Some("x=1"), Some("Ex.NL:80"))
        );
        assert_eq!(r.if_modified_since, Some("Sun, 06 Nov 1994 08:49:37 GMT"));
        assert_eq!(r.line, "GET /a/b?x=1#f HTTP/1.1");
    }
    #[test]
    fn referer_and_user_agent() {
        let r = parse_request(
            b"GET / HTTP/1.0\r\nreferer:  http://a.test/x \r\nUSER-AGENT:\tcurl/8.7.1\r\n\r\n",
        )
        .unwrap();
        assert_eq!(r.referer, Some("http://a.test/x"));
        assert_eq!(r.user_agent, Some("curl/8.7.1"));
        let r = parse_request(b"GET / HTTP/1.0\r\nReferer: one\r\nreferer: two\r\nUser-Agent: a\r\nuser-agent: b\r\n\r\n").unwrap();
        assert_eq!((r.referer, r.user_agent), (Some("one"), Some("a")));
        let r = parse_request(b"GET / HTTP/1.0\r\nReferrer: x\r\n\r\n").unwrap();
        assert_eq!((r.referer, r.user_agent), (None, None));
        let r = parse_request(b"GET / HTTP/1.0\r\nUser-Agent:\r\n\r\n").unwrap();
        assert_eq!(r.user_agent, Some(""));
    }
    #[test]
    fn forwarded_for_keeps_every_line_in_order() {
        let r = parse_request(b"GET / HTTP/1.0\r\nx-forwarded-for:  a, b \r\nX-Forwarded-For:c\r\n\r\n").unwrap();
        assert_eq!(r.forwarded_for, ["a, b", "c"]);
        let r = parse_request(b"GET / HTTP/1.0\r\nForwarded: for=a\r\n\r\n").unwrap();
        assert!(r.forwarded_for.is_empty());
    }
    #[test]
    fn absolute_overrides_host() {
        let r = parse_request(b"GET http://a.test:8080 HTTP/1.0\nHost: b.test\n\n").unwrap();
        assert_eq!((r.path, r.host), ("/", Some("a.test:8080")));
    }
    #[test]
    fn refused() {
        for h in [
            &b"GET\r\n\r\n"[..],
            b"GET * HTTP/1.1\r\n\r\n",
            b"GET a.test:80 HTTP/1.1\r\n\r\n",
            b"GET rel HTTP/1.0\r\n\r\n",
            b"GET / HTTP/1.0 x\r\n\r\n",
            b"GET / FTP/1.0\r\n\r\n",
            b"\xff / HTTP/1.0\r\n\r\n",
        ] {
            assert_eq!(parse_request(h).unwrap_err(), Refusal::Malformed, "{h:?}");
        }
    }
    fn ok(h: &[u8]) -> Request<'_> {
        parse_request(h).unwrap()
    }
    fn no(h: &[u8]) -> Refusal {
        parse_request(h).unwrap_err()
    }
    #[test]
    fn versions() {
        let r = ok(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n");
        assert_eq!(r.version, Version::Http11);
        assert!(r.keep_alive());
        let r = ok(b"GET / HTTP/1.0\r\n\r\n");
        assert_eq!(r.version, Version::Http10);
        assert!(!r.keep_alive());
        assert_eq!(
            ok(b"GET / HTTP/1.7\r\nHost: a\r\n\r\n").version,
            Version::Http11
        );
        assert_eq!(no(b"GET / HTTP/2.0\r\nHost: a\r\n\r\n"), Refusal::Malformed);
        assert_eq!(
            no(b"GET / HTTP/1.1x\r\nHost: a\r\n\r\n"),
            Refusal::Malformed
        );
    }
    #[test]
    fn host_required_on_http11() {
        assert_eq!(no(b"GET / HTTP/1.1\r\n\r\n"), Refusal::NoHost);
        assert_eq!(no(b"GET http://a.test/ HTTP/1.1\r\n\r\n"), Refusal::NoHost);
        assert_eq!(
            no(b"GET / HTTP/1.1\r\nHost: a\r\nhost: b\r\n\r\n"),
            Refusal::TwoHosts
        );
        let r = ok(b"GET http://a.test/ HTTP/1.1\r\nHost: b.test\r\n\r\n");
        assert_eq!(r.host, Some("a.test"));
    }
    #[test]
    fn connection_close() {
        for (v, close) in [
            ("connection: Close", true),
            ("Connection: keep-alive, close", true),
            ("Connection: keep-alive", false),
            ("Connection: closed", false),
        ] {
            let h = alloc::format!("GET / HTTP/1.1\r\nHost: a\r\n{v}\r\n\r\n");
            let r = ok(h.as_bytes());
            assert_eq!(r.close, close, "{v}");
            assert_eq!(r.keep_alive(), !close, "{v}");
        }
    }
    #[test]
    fn content_length() {
        let with = |v: &str| alloc::format!("POST / HTTP/1.1\r\nHost: a\r\n{v}\r\n\r\n");
        let len = |v: &str| parse_request(with(v).as_bytes()).map(|r| r.content_length);
        assert_eq!(len("Content-Length: 12"), Ok(Some(12)));
        assert_eq!(
            len("Content-Length: 12\r\nContent-Length: 12"),
            Ok(Some(12))
        );
        assert_eq!(len("X: y"), Ok(None));
        assert_eq!(
            len("Content-Length: 18446744073709551615"),
            Ok(Some(u64::MAX))
        );
        assert_eq!(
            len("Content-Length: 18446744073709551616"),
            Err(Refusal::BadLength)
        );
        for bad in [
            "Content-Length: 12\r\nContent-Length: 13",
            "Content-Length: abc",
            "Content-Length: -1",
            "Content-Length: +5",
            "Content-Length:",
            "Content-Length: 99999999999999999999",
        ] {
            assert_eq!(len(bad), Err(Refusal::BadLength), "{bad}");
        }
    }
    #[test]
    fn transfer_encoding() {
        let e = no(b"POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\n\r\n");
        assert_eq!((e, e.status()), (Refusal::Encoding, 501));
        let e = no(
            b"POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\nContent-Length: 5\r\n\r\n",
        );
        assert_eq!((e, e.status()), (Refusal::LengthAndEncoding, 400));
        assert_eq!(Refusal::NoHost.status(), 400);
    }
    #[test]
    fn space_in_a_header_name() {
        // RFC 9112 5.1: whitespace between a field name and its colon is
        // refused, so that no Content-Length or Transfer-Encoding goes
        // unseen here that another reader takes; a folded line too.
        for h in [
            &b"POST / HTTP/1.1\r\nHost: a\r\nContent-Length : 5\r\n\r\n"[..],
            b"POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding : chunked\r\n\r\n",
            b"GET / HTTP/1.1\r\nHost\t: a\r\n\r\n",
            b"GET / HTTP/1.1\r\nHost: a\r\n Content-Length: 5\r\n\r\n",
        ] {
            let e = no(h);
            assert_eq!((e, e.status()), (Refusal::SpaceInName, 400), "{h:?}");
        }
        assert_eq!(
            ok(b"GET / HTTP/1.1\r\nHost:a\r\nX-Y:\t z\r\n\r\n").host,
            Some("a")
        );
    }
    #[test]
    fn a_folded_line_without_a_colon_is_refused() {
        let h = b"POST / HTTP/1.1\r\nHost: a\r\nContent-Length: 5\r\n 6\r\n\r\n";
        assert_eq!(
            parse_request(h).map(|r| r.content_length),
            Err(Refusal::SpaceInName)
        );
    }
    #[test]
    fn encoding_with_an_unusable_length_is_both() {
        let e = no(
            b"POST / HTTP/1.1\r\nHost: a\r\nTransfer-Encoding: chunked\r\nContent-Length: abc\r\n\r\n",
        );
        assert_eq!((e, e.status()), (Refusal::LengthAndEncoding, 400));
    }
    #[test]
    fn the_word_forms_are_the_old_ones() {
        use Refusal::*;
        for r in [
            Malformed,
            SpaceInName,
            NoHost,
            TwoHosts,
            BadLength,
            LengthAndEncoding,
            Encoding,
        ] {
            assert_eq!(r.status_w(), Word::new(r.status().into()), "{r:?}");
        }
        for (v, n) in [
            ("0", 0),
            ("5", 5),
            ("18446744073709551615", 18_446_744_073_709_551_615),
        ] {
            let head = alloc::format!("POST / HTTP/1.1\r\nHost: a\r\nContent-Length: {v}\r\n\r\n");
            assert_eq!(
                ok(head.as_bytes()).content_length_w(),
                Some(DWord::new(n)),
                "{v}"
            );
        }
        assert_eq!(
            ok(b"GET / HTTP/1.1\r\nHost: a\r\n\r\n").content_length_w(),
            None
        );
    }

    #[test]
    fn refusal_message() {
        assert_eq!(Refusal::TwoHosts.message(), "two Host headers");
    }
    #[test]
    fn hosts() {
        for h in ["WWW.Example.NL:80", "www.example.nl.", "www.example.nl"] {
            assert_eq!(normalise_host(h), "www.example.nl");
        }
    }
}
