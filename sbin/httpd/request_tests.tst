// Tests of request.tst. A head is written here with a newline at the end of
// each line, and tried with a return before each too.

use request;
use request::Request;
use status::BAD_REQUEST;
use status::NOT_IMPLEMENTED;
use trystd::text::Span;

fn with_returns(s: [Tryte]) -> Vec[Tryte] {
    let mut out: Vec[Tryte] = Vec::new();
    for t in s {
        if t == '\n' {
            out.push(13);
        }
        out.push(t);
    }
    out
}

fn refused(head: [Tryte], code: Word) -> bool {
    gives(head, code) && gives(with_returns(head)[..], code)
}

fn gives(head: [Tryte], code: Word) -> bool {
    match request::parse(head) {
        Ok(_) => false,
        Err(said) => said == code,
    }
}

// The request `head` makes, for a look at it with `is`.
fn ok(head: [Tryte]) -> Request {
    match request::parse(head) {
        Ok(r) => r,
        Err(_) => panic("refused"),
    }
}

fn is(head: [Tryte], at: Option[Span], text: [Tryte]) -> bool { at.is_some_and(fn(s) s.of(head).same(text)) }

#[test]
fn the_parts_of_a_request() {
    let head = with_returns("GET /a/b?x=1#f HTTP/1.1\nhost: Ex.NL:80\nIF-MODIFIED-SINCE:  Sun, 06 Nov 1994 08:49:37 GMT \n\nmore");
    let h = head[..];
    let r = ok(h);
    assert(r.method.of(h).same("GET") && r.path.of(h).same("/a/b"));
    assert(is(h, r.query, "x=1") && is(h, r.host, "Ex.NL:80"));
    assert(is(h, r.since, "Sun, 06 Nov 1994 08:49:37 GMT"));
    assert(r.keep && r.length == 0 && !r.names_directory(h));
    assert(request::first_line(h).of(h).same("GET /a/b?x=1#f HTTP/1.1"));
}

#[test]
fn a_head_may_end_with_the_client() {
    let mut head = with_returns("GET / HTTP/1.0\n");
    head.truncate(head.len() - 1); // its last is a return
    assert(ok(head[..]).names_directory(head[..]));
    assert(request::first_line(head[..]).of(head[..]).same("GET / HTTP/1.0"));
    assert(ok("GET / HTTP/1.0").path.of("GET / HTTP/1.0").same("/"));
    assert(request::parse("").is_err());
}

#[test]
fn what_the_log_wants() {
    let h = "GET / HTTP/1.0\nreferer:  http://a.test/x \nUSER-AGENT:\tcurl/8.7.1\nReferer: two\nUser-Agent: b\nReferrer: c\n\n";
    let r = ok(h);
    assert(is(h, r.referer, "http://a.test/x") && is(h, r.agent, "curl/8.7.1"));
    let h = "GET / HTTP/1.0\nUser-Agent:\n\n";
    assert(is(h, ok(h).agent, "") && ok(h).referer.is_none());
    let h = "GET / HTTP/1.0\nx-forwarded-for:  a, b \nForwarded: for=z\nX-Forwarded-For:c\n\n";
    let r = ok(h);
    assert_eq(r.forwarded.len(), 2);
    assert(r.forwarded[0].of(h).same("a, b") && r.forwarded[1].of(h).same("c"));
}

#[test]
fn a_target_with_a_host_wins() {
    let h = "GET HTTP://a.test:8080 HTTP/1.0\nHost: b.test\n\n";
    let r = ok(h);
    assert(is(h, r.host, "a.test:8080") && r.path.of(h).same("") && r.names_directory(h));
    let h = "GET http://a.test?q HTTP/1.1\nHost: b.test\n\n";
    let r = ok(h);
    assert(is(h, r.host, "a.test") && is(h, r.query, "q") && r.path.of(h).same(""));
    let h = "GET http://a.test/x/#?q HTTP/1.1\nHost: b.test\n\n";
    let r = ok(h);
    assert(r.path.of(h).same("/x/") && r.query.is_none() && r.names_directory(h));
}

#[test]
fn a_first_line_that_is_none() {
    assert(refused("GET\n\n", BAD_REQUEST));
    assert(refused("\n\n", BAD_REQUEST));
    assert(refused("GET /\n\n", BAD_REQUEST));
    assert(refused(" / HTTP/1.0\n\n", BAD_REQUEST));
    assert(refused("GET  HTTP/1.0\n\n", BAD_REQUEST));
    assert(refused("GET  / HTTP/1.0\n\n", BAD_REQUEST));
    assert(refused("GET / HTTP/1.0 x\n\n", BAD_REQUEST));
    assert(refused("GET / HTTP/1.0 \n\n", BAD_REQUEST));
    assert(refused("GET * HTTP/1.1\nHost: a\n\n", BAD_REQUEST));
    assert(refused("GET a.test:80 HTTP/1.1\nHost: a\n\n", BAD_REQUEST));
    assert(refused("GET http:// HTTP/1.0\n\n", BAD_REQUEST));
    assert(refused("GET http:///x HTTP/1.0\n\n", BAD_REQUEST));
    assert(refused("GET rel HTTP/1.0\n\n", BAD_REQUEST));
    assert(refused("GET / FTP/1.0\n\n", BAD_REQUEST));
    assert(refused("GET / http/1.0\n\n", BAD_REQUEST));
    assert(refused("GET / HTTP/2.0\nHost: a\n\n", BAD_REQUEST));
    assert(refused("GET / HTTP/1.x\nHost: a\n\n", BAD_REQUEST));
    assert(refused("GET / HTTP/1.1x\nHost: a\n\n", BAD_REQUEST));
    let mut head = Vec::of("GET /");
    head.push(0xFF);
    head.append(" HTTP/1.0\n\n");
    assert(refused(head[..], BAD_REQUEST)); // no UTF-8
}

#[test]
fn versions() {
    assert(!ok("GET / HTTP/1.0\n\n").keep);
    assert(ok("GET / HTTP/1.1\nHost: a\n\n").keep);
    assert(ok("GET / HTTP/1.7\nHost: a\n\n").keep);
}

#[test]
fn a_host_is_given_once() {
    assert(refused("GET / HTTP/1.1\n\n", BAD_REQUEST));
    assert(refused("GET http://a.test/ HTTP/1.1\n\n", BAD_REQUEST));
    assert(refused("GET / HTTP/1.1\nHost: a\nhost: a\n\n", BAD_REQUEST));
    assert(ok("GET / HTTP/1.1\nHost:\n\n").keep);
}

#[test]
fn a_connection_is_closed_when_asked() {
    assert(!ok("GET / HTTP/1.1\nHost: a\nconnection: Close\n\n").keep);
    assert(!ok("GET / HTTP/1.1\nHost: a\nConnection: keep-alive, close\n\n").keep);
    assert(!ok("GET / HTTP/1.1\nHost: a\nConnection: close ,x\n\n").keep);
    assert(!ok("GET / HTTP/1.1\nHost: a\nConnection: close\nConnection: x\n\n").keep);
    assert(ok("GET / HTTP/1.1\nHost: a\nConnection: keep-alive\n\n").keep);
    assert(ok("GET / HTTP/1.1\nHost: a\nConnection: closed\n\n").keep);
}

fn length(headers: [Tryte]) -> Option[DWord] {
    let mut head = Vec::of("POST / HTTP/1.1\nHost: a\n");
    head.append(headers);
    head.append("\n\n");
    match request::parse(head[..]) {
        Ok(r) => Some(r.length),
        Err(code) => {
            assert_eq(code, BAD_REQUEST);
            None
        }
    }
}

#[test]
fn a_length_is_digits_and_one() {
    assert(length("Content-Length: 0").unwrap() == 0);
    assert(length("Content-Length: 12").unwrap() == 12);
    assert(length("Content-Length: 12\ncontent-length: 0012").unwrap() == 12);
    assert(length("X: y").unwrap() == 0);
    assert(length("Content-Length: 18446744073709551615").unwrap() == 18446744073709551615);
    assert(length("Content-Length: 18446744073709551616").is_none());
    assert(length("Content-Length: 99999999999999999999999999999999999999999").is_none());
    assert(length("Content-Length: 12\nContent-Length: 13").is_none());
    assert(length("Content-Length: x\nContent-Length: 13").is_none());
    assert(length("Content-Length: abc").is_none());
    assert(length("Content-Length: -1").is_none());
    assert(length("Content-Length: +5").is_none());
    assert(length("Content-Length: 1 2").is_none());
    assert(length("Content-Length:").is_none());
}

#[test]
fn an_encoded_body_is_not_taken() {
    assert(refused("POST / HTTP/1.1\nHost: a\nTransfer-Encoding: chunked\n\n", NOT_IMPLEMENTED));
    assert(refused("POST / HTTP/1.1\nHost: a\nTransfer-Encoding: chunked\nContent-Length: 5\n\n", BAD_REQUEST));
    assert(refused("POST / HTTP/1.1\nHost: a\nTransfer-Encoding: chunked\nContent-Length: x\n\n", BAD_REQUEST));
}

#[test]
fn space_in_a_headers_name_is_refused() {
    assert(refused("POST / HTTP/1.1\nHost: a\nContent-Length : 5\n\n", BAD_REQUEST));
    assert(refused("POST / HTTP/1.1\nHost: a\nX Y: 5\n\n", BAD_REQUEST));
    assert(refused("GET / HTTP/1.1\nHost: a\nHost\t: a\n\n", BAD_REQUEST));
    assert(refused("GET / HTTP/1.1\nHost: a\n Content-Length: 5\n\n", BAD_REQUEST));
    assert(refused("GET / HTTP/1.1\nHost: a\nContent-Length: 5\n 6\n\n", BAD_REQUEST));
    assert(refused("GET / HTTP/1.1\nHost: a\n\t6\n\n", BAD_REQUEST));
    let h = "GET / HTTP/1.1\nHost:a\nno colon\nX-Y:\t z\n\n";
    assert(is(h, ok(h).host, "a"));
}
