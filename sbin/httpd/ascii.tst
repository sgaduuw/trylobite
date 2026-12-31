// What HTTP asks of text: names whose case does not count, spaces round a
// value, and octets as hex.

use trystd::text::Span;

pub fn lower(t: Tryte) -> Tryte { if t >= 'A' && t <= 'Z' { t + 32 } else { t } }

// Whether `s` is `word`, which is in lower case, in any case.
pub fn is(s: [Tryte], word: [Tryte]) -> bool {
    let mut at = s.indices();
    s.len() == word.len() && at.all(fn(i) lower(s[i]) == word[i])
}

pub fn is_blank(t: Tryte) -> bool { t == ' ' || t == '\t' }

// `at` without the spaces and tabs at its ends.
pub fn trim(text: [Tryte], at: Span) -> Span {
    let mut s = at;
    while s.start < s.end && is_blank(text[s.start]) {
        s.start += 1;
    }
    while s.start < s.end && is_blank(text[s.end - 1]) {
        s.end -= 1;
    }
    s
}

// Add octet `b` as two hex digits, those past 9 from the letter `ten`.
pub fn hex(inout out: String, b: Tryte, ten: Word) {
    for digit in [b as Word / 16, b as Word % 16][..] {
        out.push(if digit < 10 { '0' + digit } else { ten + digit - 10 });
    }
}

// `s` with its tabs as spaces, for `next_word`.
pub fn spaced(s: [Tryte]) -> Vec[Tryte] {
    let mut text = Vec::of(s);
    for inout t in text[..] {
        if t == '\t' {
            t = ' ';
        }
    }
    text
}
