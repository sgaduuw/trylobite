// The lines and words of a text, each as where it is in it: a slice cannot be
// kept in a collection, or in an Option.

const RETURN: Tryte = 13;

// Where a part of a text is.
#[derive(Copy, Clone)]
pub struct Span { pub start: Word, pub end: Word }

impl Span {
    // That part of `text`.
    pub fn of(self, text: [Tryte]) -> [Tryte] from text { text[self.start..self.end] }
}

// The line of `text` that starts at `at`, without its newline or a return
// before that, and `at` moved to the next: None at the end.
pub fn next_line(text: [Tryte], inout at: Word) -> Option[Span] {
    if at >= text.len() {
        return None;
    }
    let start = at;
    match text[start..].position(fn(t) t == '\n') {
        Some(n) => {
            at = start + n + 1;
            let cut = if n > 0 && text[start + n - 1] == RETURN { 1 } else { 0 };
            Some(Span { start: start, end: start + n - cut })
        }
        None => {
            at = text.len();
            Some(Span { start: start, end: at })
        }
    }
}

// The next word of `text` from `at` on, with spaces between words, and `at`
// moved past it: None if there is no more.
pub fn next_word(text: [Tryte], inout at: Word) -> Option[Span] {
    while at < text.len() && text[at] == ' ' {
        at += 1;
    }
    if at >= text.len() {
        return None;
    }
    let start = at;
    while at < text.len() && text[at] != ' ' {
        at += 1;
    }
    Some(Span { start: start, end: at })
}
