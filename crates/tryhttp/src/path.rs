//! A request's path: cleaned into names under a document root, and names
//! encoded back into a path for a `Location` header.
use alloc::string::String;
use alloc::vec::Vec;

/// Why a path is refused.
#[cfg_attr(test, derive(Debug))]
#[derive(PartialEq, Eq)]
pub enum PathError {
    /// A `..` with nothing before it to pop: the path leaves the root.
    Escape,
    /// A `%` not followed by two hex digits.
    BadEscape,
    /// A decoded NUL, `/` or `\` inside a segment.
    BadByte,
    /// A segment that does not decode to UTF-8.
    NotUtf8,
}

fn hex(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

/// One segment, percent-decoded on its own, so an encoded `/` cannot
/// pass for a separator.
fn decode(seg: &str) -> Result<String, PathError> {
    let b = seg.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%' {
            let hi = b.get(i + 1).and_then(|&c| hex(c));
            let lo = b.get(i + 2).and_then(|&c| hex(c));
            let (Some(hi), Some(lo)) = (hi, lo) else {
                return Err(PathError::BadEscape);
            };
            out.push(hi << 4 | lo);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    if out.iter().any(|&c| c == 0 || c == b'/' || c == b'\\') {
        return Err(PathError::BadByte);
    }
    String::from_utf8(out).map_err(|_| PathError::NotUtf8)
}

/// The names of `path`, the part before `?` or `#`, which starts with `/`.
/// Empty segments and `.` are dropped and `..` pops one name.
pub fn clean_path(path: &str) -> Result<Vec<String>, PathError> {
    let mut names: Vec<String> = Vec::new();
    for seg in path.split('/') {
        let seg = decode(seg)?;
        match seg.as_str() {
            "" | "." => {}
            ".." => {
                names.pop().ok_or(PathError::Escape)?;
            }
            _ => names.push(seg),
        }
    }
    Ok(names)
}

fn push_encoded(out: &mut String, byte: u8) {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    out.push('%');
    out.push(HEX[usize::from(byte >> 4)] as char);
    out.push(HEX[usize::from(byte & 15)] as char);
}

/// `names` as a path: `/` first, each name percent-encoded, a trailing
/// `/` when `dir`.
pub fn encode_path(names: &[String], dir: bool) -> String {
    let mut out = String::new();
    for name in names {
        out.push('/');
        for &b in name.as_bytes() {
            if b.is_ascii_alphanumeric() || b"-._~!$&'()*+,;=:@".contains(&b) {
                out.push(b as char);
            } else {
                push_encoded(&mut out, b);
            }
        }
    }
    if dir || names.is_empty() {
        out.push('/');
    }
    out
}

/// A query for a `Location` header: bytes outside `0x21..=0x7e` are
/// percent-encoded, the rest kept as is.
pub fn encode_query(query: &str) -> String {
    let mut out = String::new();
    for &b in query.as_bytes() {
        if (0x21..=0x7e).contains(&b) {
            out.push(b as char);
        } else {
            push_encoded(&mut out, b);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use alloc::string::String;
    use alloc::vec::Vec;

    fn ok(p: &str) -> Vec<String> {
        clean_path(p).unwrap()
    }
    #[test]
    fn plain() {
        assert_eq!(ok("/a/b.html"), ["a", "b.html"]);
        assert!(ok("/").is_empty());
    }
    #[test]
    fn dots() {
        assert_eq!(ok("/a/./b/../c"), ["a", "c"]);
        assert_eq!(ok("//a///b/"), ["a", "b"]);
    }
    #[test]
    fn escape_refused() {
        for p in [
            "/..",
            "/a/../..",
            "/a/../../b",
            "/%2e%2e",
            "/%2E%2e/x",
            "/a/%2e%2e/%2e%2e",
        ] {
            assert_eq!(clean_path(p), Err(PathError::Escape), "{p}");
        }
    }
    #[test]
    fn bad_bytes() {
        for p in ["/a%2fb", "/a%2F..", "/%00", "/a%5cb"] {
            assert_eq!(clean_path(p), Err(PathError::BadByte), "{p}");
        }
        for p in ["/%", "/%g0", "/%4"] {
            assert_eq!(clean_path(p), Err(PathError::BadEscape), "{p}");
        }
        assert_eq!(clean_path("/%ff"), Err(PathError::NotUtf8));
    }
    #[test]
    fn decodes() {
        assert_eq!(ok("/a%20b/%C3%A9"), ["a b", "é"]);
    }
    #[test]
    fn long() {
        let p = "/a".repeat(2000);
        assert_eq!(ok(&p).len(), 2000);
    }
    #[test]
    fn encodes() {
        assert_eq!(encode_path(&ok("//x"), true), "/x/");
        assert_eq!(encode_path(&ok("/a%20b/é"), false), "/a%20b/%C3%A9");
        assert_eq!(encode_path(&[], true), "/");
        assert_eq!(encode_query("a=1&b=\u{7f}x"), "a=1&b=%7Fx");
    }
    #[test]
    fn never_escapes() {
        // Every 1- to 3-segment path over these pieces cleans to names with
        // no "", ".", "..", "/", "\\" or NUL in them, or is refused.
        let pieces = [
            "", ".", "..", "%2e", "%2e%2e", "%2f", "a", "%00", "%5c", "%2E.",
        ];
        let mut paths: Vec<String> = Vec::new();
        for a in pieces {
            paths.push(alloc::format!("/{a}"));
            for b in pieces {
                paths.push(alloc::format!("/{a}/{b}"));
                for c in pieces {
                    paths.push(alloc::format!("/{a}/{b}/{c}"));
                }
            }
        }
        assert_eq!(paths.len(), 10 + 100 + 1000);
        let mut cleaned = 0;
        for p in &paths {
            if let Ok(names) = clean_path(p) {
                cleaned += 1;
                for n in &names {
                    assert!(
                        !n.is_empty() && n != "." && n != ".." && !n.contains(['/', '\\', '\0']),
                        "{p} gave {n:?}"
                    );
                }
            }
        }
        assert!(cleaned > 0);
    }
}
