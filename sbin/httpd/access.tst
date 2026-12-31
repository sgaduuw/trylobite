// The line a request leaves in the log, in the Combined Log Format with its
// host and what a proxy said of it (docs/kernel.md, httpd).

use date;
use escape;
use reply::Reply;
use request;
use request::Request;
use trystd::net::End;
use trystd::text::Span;

fn field(head: [Tryte], at: Option[Span]) -> [Tryte] from head {
    match at {
        Some(at) => at.of(head),
        None => head[..0],
    }
}

// The line for what came as `head` at `arrived`, `r` if it was a request, and
// was answered with `reply`.
pub fn line(end: End, arrived: Word, head: [Tryte], r: Option[Request], reply: Reply) -> String {
    let mut out = format("httpd: {} - - ", end);
    // None from a clock ntpd has not set, as in the reply.
    if arrived >= date::CLOCK_SET {
        out.append("[");
        date::write_log(inout out, arrived);
        out.append("]");
    } else {
        out.append("-");
    }
    out.append(" \"");
    escape::quoted_or_dash(inout out, request::first_line(head).of(head));
    write(inout out, "\" {} ", reply.status);
    if reply.sent == 0 {
        out.append("-");
    } else {
        write(inout out, "{}", reply.sent);
    }
    let mut referer: Option[Span] = None;
    let mut agent: Option[Span] = None;
    let mut host: Option[Span] = None;
    let mut forwarded: Vec[Tryte] = Vec::new();
    if let Some(r) = r {
        referer = r.referer;
        agent = r.agent;
        host = r.host;
        for i in r.forwarded[..].indices() {
            if i > 0 {
                forwarded.append(", ");
            }
            forwarded.append(r.forwarded[i].of(head));
        }
    }
    out.append(" \"");
    escape::quoted_or_dash(inout out, field(head, referer));
    out.append("\" \"");
    escape::quoted_or_dash(inout out, field(head, agent));
    out.append("\" host=");
    escape::unquoted_or_dash(inout out, field(head, host));
    out.append(" fwd=");
    escape::unquoted_or_dash(inout out, forwarded[..]);
    out.append("\n");
    out
}
