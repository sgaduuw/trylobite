//! A request head: the request line and the few headers httpd reads.
use alloc::string::String;

/// A parsed request head, borrowing from the bytes it was parsed from.
#[derive(Debug, PartialEq, Eq)]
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
    /// The request line as received, for the log.
    pub line: &'a str,
}

fn is_version(v: &str) -> bool {
    matches!(v.strip_prefix("HTTP/").map(str::as_bytes),
        Some([a, b'.', b]) if a.is_ascii_digit() && b.is_ascii_digit())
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

/// Parses everything up to and including the empty line. `None` for a
/// request line that is not `METHOD TARGET HTTP/x.y` or a target that is
/// neither origin form nor `http://host[:port][/path]`.
pub fn parse_request(head: &[u8]) -> Option<Request<'_>> {
    let text = core::str::from_utf8(head).ok()?;
    let mut lines = text.split('\n').map(|l| l.strip_suffix('\r').unwrap_or(l));
    let line = lines.next()?;
    let mut words = line.split(' ');
    let (method, target, version) = (words.next()?, words.next()?, words.next()?);
    if words.next().is_some() || method.is_empty() || !is_version(version) {
        return None;
    }
    let (path, query, absolute_host) = parse_target(target)?;
    let (mut host, mut if_modified_since) = (None, None);
    let (mut referer, mut user_agent) = (None, None);
    for l in lines.take_while(|l| !l.is_empty()) {
        let Some((name, value)) = l.split_once(':') else {
            continue;
        };
        let value = value.trim_matches([' ', '\t']);
        if name.eq_ignore_ascii_case("host") && host.is_none() {
            host = Some(value);
        } else if name.eq_ignore_ascii_case("if-modified-since") && if_modified_since.is_none() {
            if_modified_since = Some(value);
        } else if name.eq_ignore_ascii_case("referer") && referer.is_none() {
            referer = Some(value);
        } else if name.eq_ignore_ascii_case("user-agent") && user_agent.is_none() {
            user_agent = Some(value);
        }
    }
    Some(Request {
        method,
        path,
        query,
        host: absolute_host.or(host),
        if_modified_since,
        referer,
        user_agent,
        line,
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
            assert!(parse_request(h).is_none(), "{h:?}");
        }
    }
    #[test]
    fn hosts() {
        for h in ["WWW.Example.NL:80", "www.example.nl.", "www.example.nl"] {
            assert_eq!(normalise_host(h), "www.example.nl");
        }
    }
}
