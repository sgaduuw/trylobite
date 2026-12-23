// Numbers as the shell reads and writes them, in decimal.

use lex::is_digit;

// The most a status, a process number or a count can be: what 32 bits
// hold, though a word holds more.
const MOST: DWord = 2147483647;

// `n` as text.
pub fn number(n: Word) -> Vec[Tryte] {
    Vec::of(format("{}", n)[..])
}

// A number, perhaps after a + or a -, that a double word holds: what test
// compares and $((...)) reads from a variable.
pub fn parse_dword(s: [Tryte]) -> Option[DWord] {
    let mut at = if s.len() > 0 && s[0] == '+' { 1 } else { 0 };
    let below = at < s.len() && s[at] == '-';
    if below {
        at += 1;
    }
    if at == s.len() {
        return None;
    }
    let mut n: DWord = 0;
    for c in s[at..] {
        if !is_digit(c) {
            return None;
        }
        n = n.checked_mul(10)?.checked_add((c - '0') as DWord)?;
    }
    Some(if below { -n } else { n })
}

// The same for a status, a process number or a count.
pub fn parse_number(s: [Tryte]) -> Option[Word] {
    let n = parse_dword(s)?;
    if n >= -MOST - 1 && n <= MOST { Some(n as Word) } else { None }
}

// `s` without the blanks at its ends.
pub fn trim(s: [Tryte]) -> [Tryte] from s {
    let mut start = 0;
    let mut end = s.len();
    while start < end && is_space(s[start]) {
        start += 1;
    }
    while end > start && is_space(s[end - 1]) {
        end -= 1;
    }
    s[start..end]
}

// A space, tab, newline, form feed or carriage return.
fn is_space(c: Tryte) -> bool {
    match c {
        ' ' | '\t' | '\n' | 12 | 13 => true,
        _ => false,
    }
}
