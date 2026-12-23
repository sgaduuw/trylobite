//! What a log may be called.

/// Characters in a name at most: include/layout.s's LOG_NAME_MAX, which
/// sbin/logd holds this to.
pub const NAME_MAX: usize = 32;

/// logd's own log, for what it has to say itself: no service's.
pub const OWN: &str = "logd";

/// Whether `name` can be a log: 1 to `NAME_MAX` of a-z, 0-9, `_` and `-`.
/// It becomes a directory of /var/log, so nothing that means something in
/// a path is let in.
pub fn valid_name(name: &[u8]) -> bool {
    (1..=NAME_MAX).contains(&name.len())
        && name.iter().all(|c| matches!(c, b'a'..=b'z' | b'0'..=b'9' | b'_' | b'-'))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        for good in [&b"httpd"[..], b"a", b"0", b"my_log-2", &[b'x'; 32]] {
            assert!(valid_name(good), "{good:?}");
        }
        for bad in [&b""[..], b".", b"..", b"a/b", b"A", b"a b", b"a\n", b"a\0", "é".as_bytes(), &[b'x'; 33]] {
            assert!(!valid_name(bad), "{bad:?}");
        }
    }
}
