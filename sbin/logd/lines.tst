// The trytes a program writes on one handle, made into lines.

use room;

// Trytes of a line at most: a longer one is cut there, and the rest is a line
// of its own, said to continue it.
pub const LINE_MAX: Word = 4096;

const RETURN: Tryte = 13;

// What `Splitter` makes of them: a line without its newline, and whether it
// continues a cut one; or, `lost`, that there was no memory to put one
// together.
pub struct Piece { pub text: [Tryte], pub continues: bool, pub lost: bool }

// The unfinished line of one handle.
pub struct Splitter {
    // What there is of it: at most LINE_MAX, and one more only if that is a
    // return, which goes if the next is the newline.
    held: Vec[Tryte],
    continues: bool,
    lost: bool,
}

impl Splitter {
    pub fn new() -> Splitter { Splitter { held: Vec::new(), continues: false, lost: false } }

    // Take `text`, giving `out` each line it finishes or has cut.
    pub fn push[F: FnMut(Piece)](inout self, text: [Tryte], inout out: F) {
        let mut at = 0;
        while let Some(n) = text[at..].position(fn(t) t == '\n') {
            self.take(text[at..at + n], inout out);
            if self.held.last().is_some_and(fn(t) t == RETURN) {
                self.held.pop();
            }
            self.emit(inout out);
            at += n + 1;
        }
        self.take(text[at..], inout out);
    }

    // The handle is closed: give `out` what is left, if anything is.
    pub fn finish[F: FnMut(Piece)](inout self, inout out: F) {
        // Past the limit only by a return that no newline followed.
        self.cut(inout out);
        if self.lost || !self.held.is_empty() {
            self.emit(inout out);
        }
    }

    // The held line, whole.
    fn emit[F: FnMut(Piece)](inout self, inout out: F) {
        out(Piece { text: self.held[..], continues: self.continues, lost: self.lost });
        self.held.truncate(0);
        self.continues = false;
        self.lost = false;
    }

    // Cut the held line at LINE_MAX if it is past it.
    fn cut[F: FnMut(Piece)](inout self, inout out: F) {
        if self.held.len() > LINE_MAX {
            out(Piece { text: self.held[..LINE_MAX], continues: self.continues, lost: false });
            room::drop_front(inout self.held, LINE_MAX);
            self.continues = true;
        }
    }

    // Add `text`, with no newline in it, to the held line.
    fn take[F: FnMut(Piece)](inout self, text: [Tryte], inout out: F) {
        let mut at = 0;
        while at < text.len() && !self.lost {
            self.cut(inout out);
            // One past the limit, so that the next tryte decides: a cut, or
            // for a return perhaps the end of the line.
            let n = (text.len() - at).min(LINE_MAX + 1 - self.held.len());
            if !room::grow(inout self.held, n) {
                self.lost = true;
                self.held = Vec::new();
                return;
            }
            self.held.append(text[at..at + n]);
            at += n;
            if self.held.len() > LINE_MAX && self.held[LINE_MAX] != RETURN {
                self.cut(inout out);
            }
        }
    }
}
