//! A line as it stands on the disk.

use trynum::Word;

/// A moment on the calendar, UTC: what sbin/logd has trystd's `Utc` make
/// of a line's seconds, since that calendar is not to be had here.
pub struct Moment {
    pub year: Word,
    pub month: Word,
    pub day: Word,
    pub hour: Word,
    pub minute: Word,
    pub second: Word,
    pub millis: Word,
}

/// `n` in at least `width` digits.
fn digits<F: FnMut(&[u8])>(n: Word, width: usize, out: &mut F) {
    let mut len = 0;
    n.write_decimal(&mut |s: &[u8]| len += s.len());
    (len..width).for_each(|_| out(b"0"));
    n.write_decimal(out);
}

/// `2026-12-18T10:15:42.123Z 412 text` and a newline, given to `out` a
/// piece at a time; `412+` for a line that continues a cut one.
pub fn write_stamped<F: FnMut(&[u8])>(at: &Moment, process: Word, continues: bool, text: &[u8], out: &mut F) {
    let parts = [
        (at.year, 4, &b"-"[..]),
        (at.month, 2, b"-"),
        (at.day, 2, b"T"),
        (at.hour, 2, b":"),
        (at.minute, 2, b":"),
        (at.second, 2, b"."),
        (at.millis, 3, b"Z "),
    ];
    for (n, width, after) in parts {
        digits(n, width, out);
        out(after);
    }
    process.write_decimal(out);
    out(if continues { b"+ " } else { b" " });
    out(text);
    out(b"\n");
}

#[cfg(test)]
mod tests {
    use super::*;
    use alloc::string::String;

    fn stamped(at: [i64; 7], process: i64, continues: bool, text: &str) -> String {
        let [year, month, day, hour, minute, second, millis] = at.map(Word::new);
        let mut s = String::new();
        let at = Moment { year, month, day, hour, minute, second, millis };
        write_stamped(&at, Word::new(process), continues, text.as_bytes(), &mut |p| s.push_str(core::str::from_utf8(p).unwrap()));
        s
    }

    #[test]
    fn as_the_design_has_it() {
        assert_eq!(stamped([2026, 12, 18, 10, 15, 42, 123], 412, false, "the text"), "2026-12-18T10:15:42.123Z 412 the text\n");
        assert_eq!(stamped([1970, 1, 2, 3, 4, 5, 6], 7, true, "+x"), "1970-01-02T03:04:05.006Z 7+ +x\n");
        assert_eq!(stamped([1970, 1, 1, 0, 0, 0, 0], 7, false, ""), "1970-01-01T00:00:00.000Z 7 \n");
    }
}
