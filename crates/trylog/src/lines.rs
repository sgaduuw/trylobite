//! The bytes a program writes on one handle, made into lines.

use alloc::vec::Vec;

/// Bytes of a line at most: a longer one is cut there, and the rest is a
/// line of its own, said to continue it.
pub const LINE_MAX: usize = 4096;

/// What `Splitter` makes of the bytes.
#[cfg_attr(test, derive(Debug, PartialEq))]
pub enum Piece<'a> {
    /// A line without its newline, and whether it continues a cut one.
    Line { text: &'a [u8], continues: bool },
    /// A line there was no memory to put together.
    Lost,
}

/// The unfinished line of one handle.
#[derive(Default)]
pub struct Splitter {
    /// Its bytes so far: at most LINE_MAX, and one more only if that is a
    /// `\r`, which goes if the next byte is the newline.
    held: Vec<u8>,
    continues: bool,
    lost: bool,
}

impl Splitter {
    pub fn new() -> Splitter {
        Splitter::default()
    }

    /// Take `bytes`, giving `out` each line they finish or cut.
    pub fn push<F: FnMut(Piece)>(&mut self, mut bytes: &[u8], out: &mut F) {
        while let Some(end) = bytes.iter().position(|&b| b == b'\n') {
            self.take(&bytes[..end], out);
            if self.held.last() == Some(&b'\r') {
                self.held.pop();
            }
            self.emit(out);
            bytes = &bytes[end + 1..];
        }
        self.take(bytes, out);
    }

    /// The handle is closed: give `out` what is left, if anything is.
    pub fn finish<F: FnMut(Piece)>(&mut self, out: &mut F) {
        // Past the limit only by a `\r` that no newline followed.
        self.cut(out);
        if self.lost || !self.held.is_empty() {
            self.emit(out);
        }
    }

    /// The held line, whole.
    fn emit<F: FnMut(Piece)>(&mut self, out: &mut F) {
        if self.lost {
            out(Piece::Lost);
        } else {
            out(Piece::Line { text: &self.held, continues: self.continues });
        }
        self.held.clear();
        self.continues = false;
        self.lost = false;
    }

    /// Cut the held line at LINE_MAX if it is past it.
    fn cut<F: FnMut(Piece)>(&mut self, out: &mut F) {
        if self.held.len() > LINE_MAX {
            out(Piece::Line { text: &self.held[..LINE_MAX], continues: self.continues });
            self.held.drain(..LINE_MAX);
            self.continues = true;
        }
    }

    /// Add bytes with no newline among them to the held line.
    fn take<F: FnMut(Piece)>(&mut self, mut part: &[u8], out: &mut F) {
        while !part.is_empty() && !self.lost {
            self.cut(out);
            // One past the limit, so that the next byte decides: a cut,
            // or for a `\r` perhaps the end of the line.
            let n = part.len().min(LINE_MAX + 1 - self.held.len());
            if self.held.try_reserve(n).is_err() {
                self.lost = true;
                self.held = Vec::new();
                return;
            }
            self.held.extend_from_slice(&part[..n]);
            part = &part[n..];
            if self.held.len() > LINE_MAX && self.held[LINE_MAX] != b'\r' {
                self.cut(out);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use alloc::vec;

    /// The lines `writes` make, then what closing gives.
    fn lines(writes: &[&[u8]]) -> Vec<(Vec<u8>, bool)> {
        let mut got = Vec::new();
        let mut s = Splitter::new();
        let mut out = |p: Piece| match p {
            Piece::Line { text, continues } => got.push((text.to_vec(), continues)),
            Piece::Lost => panic!("lost a line"),
        };
        for w in writes {
            s.push(w, &mut out);
        }
        s.finish(&mut out);
        got
    }

    fn plain(texts: &[&[u8]]) -> Vec<(Vec<u8>, bool)> {
        texts.iter().map(|t| (t.to_vec(), false)).collect()
    }

    #[test]
    fn lines_join_across_writes_and_split_within_one() {
        assert_eq!(lines(&[]), []);
        assert_eq!(lines(&[b""]), []);
        assert_eq!(lines(&[b"one\n"]), plain(&[b"one"]));
        assert_eq!(lines(&[b"o", b"", b"ne", b"\ntwo\n\nth", b"ree\n"]), plain(&[b"one", b"two", b"", b"three"]));
        assert_eq!(lines(&[b"no newline"]), plain(&[b"no newline"]));
    }

    #[test]
    fn a_return_goes_only_before_a_newline() {
        assert_eq!(lines(&[b"a\r\n", b"b\r", b"\n", b"c\rd\n", b"\r\n", b"e\r\r\n"]), plain(&[b"a", b"b", b"c\rd", b"", b"e\r"]));
        assert_eq!(lines(&[b"end\r"]), plain(&[b"end\r"]));
    }

    #[test]
    fn a_long_line_is_cut_however_it_is_written() {
        for len in [LINE_MAX - 1, LINE_MAX, LINE_MAX + 1, 2 * LINE_MAX, 2 * LINE_MAX + 1] {
            for end in [&b"\n"[..], b"\r\n", b""] {
                let text: Vec<u8> = (0..len).map(|i| b'a' + (i % 26) as u8).collect();
                let all = [&text, end].concat();
                let want: Vec<_> = text.chunks(LINE_MAX).enumerate().map(|(i, c)| (c.to_vec(), i > 0)).collect();
                for step in [1, 7, 729, LINE_MAX, LINE_MAX + 1, all.len()] {
                    let writes: Vec<&[u8]> = all.chunks(step).collect();
                    assert_eq!(lines(&writes), want, "{len} {end:?} by {step}");
                }
            }
        }
    }

    #[test]
    fn a_return_at_the_limit_that_ends_nothing_is_kept() {
        let full = vec![b'x'; LINE_MAX];
        let want = vec![(full.clone(), false), (b"\ry".to_vec(), true)];
        assert_eq!(lines(&[&full, b"\r", b"y\n"]), want);
        assert_eq!(lines(&[&full, b"\r"]), vec![(full.clone(), false), (b"\r".to_vec(), true)]);
    }

    #[test]
    fn the_line_after_a_cut_one_is_no_continuation() {
        let long = vec![b'x'; LINE_MAX + 1];
        let got = lines(&[&long, b"\nnext\n"]);
        assert_eq!(got[1], (b"x".to_vec(), true));
        assert_eq!(got[2], (b"next".to_vec(), false));
    }
}
