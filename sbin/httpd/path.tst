// A request's path, made into names below a document root, and those back into
// a path for a Location header.

use ascii;
use utf8;

// The names of `path`, what a target has before `?` or `#`, each after a
// slash, decoded: empty for the root itself. Empty names and `.` are left out,
// and `..` takes away the name before it. None for a path that is refused:
// one that climbs out of the root, a `%` without two hex digits, or a name
// that decodes to one with a 0, a slash or a backslash, or to no UTF-8.
pub fn clean(path: [Tryte]) -> Option[Vec[Tryte]] {
    let mut out: Vec[Tryte] = Vec::new();
    let mut at = 0;
    while at < path.len() {
        let end = at + path[at..].position(fn(t) t == '/').unwrap_or(path.len() - at);
        let start = out.len();
        out.push('/');
        // Decoded by itself, so that an encoded slash is not taken for one
        // that ends a name.
        if !decode(path[at..end], inout out) {
            return None;
        }
        at = end + 1;
        if out[start..].same("/") || out[start..].same("/.") {
            out.truncate(start);
        } else if out[start..].same("/..") {
            let last = out[..start].rposition(fn(t) t == '/')?;
            out.truncate(last);
        }
    }
    Some(out)
}

// Add `name` with each %XX as its octet: false if it is refused.
fn decode(name: [Tryte], inout out: Vec[Tryte]) -> bool {
    let start = out.len();
    let mut i = 0;
    while i < name.len() {
        let mut t = name[i];
        i += 1;
        if t == '%' {
            if i + 2 > name.len() {
                return false;
            }
            match (digit(name[i]), digit(name[i + 1])) {
                (Some(high), Some(low)) => t = (high * 16 + low) as Tryte,
                _ => return false,
            }
            i += 2;
        }
        if t as Word == 0 || t == '/' || t == '\\' {
            return false;
        }
        out.push(t);
    }
    utf8::is_utf8(out[start..])
}

fn digit(t: Tryte) -> Option[Word] {
    match ascii::lower(t) as Word {
        '0'..='9' => Some(t as Word - '0'),
        'a'..='f' => Some(ascii::lower(t) as Word - 'a' + 10),
        _ => None,
    }
}

// Add `names`, as `clean` gives them, encoded.
pub fn encode(inout out: String, names: [Tryte]) {
    escape(inout out, names, fn(t) {
        t >= '0' && t <= '9' || ascii::lower(t) >= 'a' && ascii::lower(t) <= 'z'
            || "/-._~!$&'()*+,;=:@".any(fn(c) c == t)
    });
}

// Add a query, encoded only where it has what no URL may.
pub fn encode_query(inout out: String, query: [Tryte]) {
    escape(inout out, query, fn(t) t > ' ' && t <= '~');
}

fn escape[F: Fn(Tryte) -> bool](inout out: String, s: [Tryte], plain: F) {
    for t in s {
        if plain(t) {
            out.push(t as Word);
        } else {
            out.append("%");
            ascii::hex(inout out, t, 'A');
        }
    }
}
