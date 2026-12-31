// Whether octets are UTF-8. A request's head and the names in its path are to
// be: a file's name is looked up as its UTF-8.

pub fn is_utf8(s: [Tryte]) -> bool {
    let mut at = 0;
    while at < s.len() {
        let first = s[at] as Word;
        at += 1;
        if first >= 0 && first < 128 {
            continue;
        }
        // The octets that follow, and what the first of them may be: none
        // makes a longer form than need be, half of a UTF-16 pair, or a
        // number past U+10FFFF.
        let (more, low, high) = match first {
            0xC2..=0xDF => (1, 0x80, 0xBF),
            0xE0 => (2, 0xA0, 0xBF),
            0xED => (2, 0x80, 0x9F),
            0xE1..=0xEF => (2, 0x80, 0xBF),
            0xF0 => (3, 0x90, 0xBF),
            0xF1..=0xF3 => (3, 0x80, 0xBF),
            0xF4 => (3, 0x80, 0x8F),
            _ => return false,
        };
        if at + more > s.len() || (s[at] as Word) < low || s[at] as Word > high {
            return false;
        }
        if s[at + 1..at + more].any(fn(t) (t as Word) < 0x80 || t as Word > 0xBF) {
            return false;
        }
        at += more;
    }
    true
}
