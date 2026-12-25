// fetch [-i] URL...: get each http://HOST[:PORT][/PATH] with HTTP/1.0
// and write its body to standard output (the whole response, headers
// too, with -i). A URL of - reads URLs from standard input, a line
// each, as wget's -i - does. HOST may be a name, looked up through the
// name server. The exit code is 0 if every status was 2xx, else 1,
// with what went wrong on standard error (2 for no URL).

use trystd::env;
use trystd::error;
use trystd::io;
use trystd::names;
use trystd::net;
use trystd::net::Address;

// A line of HTTP ends with these two octets.
const RETURN: Tryte = 13;
const NEWLINE: Tryte = 10;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut headers = false;
    let mut urls: Vec[Vec[Tryte]] = Vec::new();
    for i in 1..args.count() {
        let arg = args.at(i);
        if arg.same("-i") && urls.is_empty() {
            headers = true;
        } else if arg.same("-") {
            if let Err(e) = read_urls(inout urls) {
                error::failed("fetch", e);
                return 1;
            }
        } else {
            urls.push(Vec::of(arg));
        }
    }
    if urls.is_empty() {
        io::eprint("usage: fetch [-i] URL..., URL http://HOST[:PORT][/PATH] or -");
        return 2;
    }
    let mut code = 0;
    for url in urls[..] {
        if let Err(why) = get(url[..], headers) {
            error::because("fetch", url[..], why.as_str());
            code = 1;
        }
    }
    code
}

// Add the URLs of standard input, less the spaces around each.
fn read_urls(inout urls: Vec[Vec[Tryte]]) -> Result[(), Word] {
    let mut text: Vec[Tryte] = Vec::new();
    io::read_to_end(io::STDIN, inout text)?;
    let mut at = 0;
    while at < text.len() {
        let end = at + text[at..].position(fn(t) t == NEWLINE).unwrap_or(text.len() - at);
        let line = text[at..end];
        // Each URL is visible ASCII, so a space is all up to that.
        if let Some(first) = line.position(fn(t) t != ' ' && t != RETURN && t != '\t') {
            let last = line.rposition(fn(t) t != ' ' && t != RETURN && t != '\t').unwrap();
            urls.push(Vec::of(line[first..last + 1]));
        }
        at = end + 1;
    }
    Ok(())
}

// Get one URL and write what came: why not, for a status other than 2xx,
// or for no response at all.
fn get(url: [Tryte], headers: bool) -> Result[(), String] {
    let scheme = "http://".len();
    if url.len() < scheme || !url[..scheme].same("http://") {
        return Err(String::of("only http:// URLs"));
    }
    // A space or a line's end in it would be read as more of the request,
    // and what is past ASCII is to be written as %XX (RFC 3986).
    if !url.all(fn(t) t > ' ' && t <= '~') {
        return Err(String::of("not a URL"));
    }
    let rest = url[scheme..];
    let slash = rest.position(fn(t) t == '/').unwrap_or(rest.len());
    let authority = rest[..slash];
    let colon = authority.rposition(fn(t) t == ':');
    let host = authority[..colon.unwrap_or(slash)];
    let port = match colon {
        Some(i) => net::port(authority[i + 1..]).ok_or_else(fn() String::of("not a port"))?,
        None => 80,
    };
    let to = names::address(host).map_err(fn(e) format("{}", e))?;
    let response = said(ask(to, port, authority, if slash < rest.len() { rest[slash..] } else { "/" }))?;

    let body = if headers { 0 } else { body_of(response[..]) };
    said(io::write_all(io::STDOUT, response[body..]))?;
    // HTTP/1.x NNN REASON
    let line = response[..response[..].position(fn(t) t == RETURN).unwrap_or(response.len())];
    let space = line.position(fn(t) t == ' ').unwrap_or(line.len());
    if space == line.len() || space < 5 || !line[..5].same("HTTP/") {
        return Err(String::of("not an HTTP response"));
    }
    let status = line[space + 1..];
    if status.len() > 0 && status[0] == '2' { Ok(()) } else { Err(String::of(status)) }
}

// `r` with its error in words.
fn said[T](sink r: Result[T, Word]) -> Result[T, String] {
    r.map_err(fn(code) {
        let mut why = String::new();
        error::say(inout why, code);
        why
    })
}

// The whole response to a request for `path`.
fn ask(to: Address, port: Word, authority: [Tryte], path: [Tryte]) -> Result[Vec[Tryte], Word] {
    let mut request = Vec::of("GET ");
    request.append(path);
    line(inout request, " HTTP/1.0");
    request.append("Host: ");
    line(inout request, authority);
    line(inout request, "User-Agent: trylobite-fetch");
    line(inout request, "");
    let server = net::connect(to, port)?;
    io::write_all(server.fd(), request[..])?;
    let mut response: Vec[Tryte] = Vec::new();
    io::read_to_end(server.fd(), inout response)?;
    Ok(response)
}

// Add `s` and the end of its line.
fn line(inout request: Vec[Tryte], s: [Tryte]) {
    request.append(s);
    request.push(RETURN);
    request.push(NEWLINE);
}

// Where a response's body starts, after its first empty line: at 0 if it
// has none.
fn body_of(response: [Tryte]) -> Word {
    for i in 3..response.len() {
        if response[i] == NEWLINE && response[i - 1] == RETURN
            && response[i - 2] == NEWLINE && response[i - 3] == RETURN {
            return i + 1;
        }
    }
    0
}
