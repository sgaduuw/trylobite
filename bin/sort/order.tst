// The order sort puts lines in: what the options ask for, the part of a
// line that is its key, and how two keys compare.

pub struct Order {
    pub numeric: bool,
    pub fold: bool,
    pub blanks: bool,
    pub reverse: bool,
    pub unique: bool,
    // The field separator, or None for runs of blanks.
    pub sep: Option[Tryte],
    // The key's first field and last, from 0: with no first the whole line,
    // with no last to the line's end.
    pub first: Option[Word],
    pub last: Option[Word],
}

#[derive(Copy, Clone)]
struct Field { start: Word, end: Word }

fn blank(t: Tryte) -> bool {
    t == ' ' || t == '\t'
}

impl Order {
    pub fn new() -> Order {
        Order {
            numeric: false, fold: false, blanks: false, reverse: false, unique: false,
            sep: None, first: None, last: None,
        }
    }

    // Set the option of letter `c`: whether it is one.
    pub fn set(inout self, c: Tryte) -> bool {
        match c {
            'b' => self.blanks = true,
            'f' => self.fold = true,
            'n' => self.numeric = true,
            'r' => self.reverse = true,
            'u' => self.unique = true,
            _ => return false,
        }
        true
    }

    // Two lines: by their keys, then whole, unless -u takes lines with
    // equal keys as the same.
    pub fn lines(self, a: [Tryte], b: [Tryte]) -> Trit {
        let mut by = self.keys(a, b);
        if by == Trit::Zero && !self.unique {
            by = compare_text(a, b);
        }
        if self.reverse { -by } else { by }
    }

    pub fn keys(self, a: [Tryte], b: [Tryte]) -> Trit {
        let a = self.key(a);
        let b = self.key(b);
        if self.numeric {
            compare_numbers(a, b)
        } else if self.fold {
            compare_folded(a, b)
        } else {
            compare_text(a, b)
        }
    }

    // The part of `line` the comparison looks at.
    fn key(self, line: [Tryte]) -> [Tryte] from line {
        let mut start = 0;
        let mut end = line.len();
        match self.first {
            Some(first) => {
                start = self.field(line, first).start;
                match self.last {
                    Some(last) => end = self.field(line, last).end.max(start),
                    None => {}
                }
            }
            None => {}
        }
        if self.blanks || self.numeric {
            while start < end && blank(line[start]) {
                start += 1;
            }
        }
        line[start..end]
    }

    // Where field `n` of `line` is; past the last, at the line's end.
    fn field(self, line: [Tryte], n: Word) -> Field {
        let len = line.len();
        let none = Field { start: len, end: len };
        let mut start = 0;
        match self.sep {
            Some(sep) => {
                for f in 0..n {
                    match line[start..].position(fn(t) t == sep) {
                        Some(k) => start += k + 1,
                        None => return none,
                    }
                }
                let rest = line[start..].position(fn(t) t == sep).unwrap_or(len - start);
                Field { start: start, end: start + rest }
            }
            None => {
                // A field is its leading blanks and the non-blanks after
                // them, as POSIX has it.
                let mut end = 0;
                for f in 0..n + 1 {
                    if f > 0 && end == len {
                        return none;
                    }
                    start = end;
                    while end < len && blank(line[end]) {
                        end += 1;
                    }
                    while end < len && !blank(line[end]) {
                        end += 1;
                    }
                }
                Field { start: start, end: end }
            }
        }
    }
}

// As `compare_text`, with a to z as A to Z.
fn compare_folded(a: [Tryte], b: [Tryte]) -> Trit {
    // Whether the trytes before, which are equal, are the first half of a
    // character: its second is a number like any, not a letter.
    let mut second = false;
    for i in 0..a.len().min(b.len()) {
        let x = if second { a[i] } else { upper(a[i]) };
        let y = if second { b[i] } else { upper(b[i]) };
        if x != y {
            // A character past 9,841 starts below 0, the further the lower.
            return if x < 0 || y < 0 { y <=> x } else { x <=> y };
        }
        second = x < 0;
    }
    a.len() <=> b.len()
}

fn upper(t: Tryte) -> Tryte {
    if t >= 'a' && t <= 'z' { t - ('a' - 'A') } else { t }
}

// A number as written: its whole digits without leading zeros, and its
// fraction's without trailing ones.
struct Number { negative: bool, whole: [Tryte], fraction: [Tryte] }

fn number(s: [Tryte]) -> Number from s {
    let sign = s.len() > 0 && (s[0] == '-' || s[0] == '+');
    let mut start = if sign { 1 } else { 0 };
    let end = digits(s, start);
    while start < end && s[start] == '0' {
        start += 1;
    }
    let mut point = end;
    let mut last = end;
    if end < s.len() && s[end] == '.' {
        point = end + 1;
        last = digits(s, point);
        while last > point && s[last - 1] == '0' {
            last -= 1;
        }
    }
    Number {
        negative: sign && s[0] == '-' && (start < end || point < last), // -0 is 0
        whole: s[start..end],
        fraction: s[point..last],
    }
}

// Where the digits of `s` from `at` on end.
fn digits(s: [Tryte], at: Word) -> Word {
    let mut at = at;
    while at < s.len() && s[at] >= '0' && s[at] <= '9' {
        at += 1;
    }
    at
}

// Compare two numbers as written, of any length, with no arithmetic.
fn compare_numbers(a: [Tryte], b: [Tryte]) -> Trit {
    let a = number(a);
    let b = number(b);
    if a.negative != b.negative {
        return if a.negative { Trit::Neg } else { Trit::Pos };
    }
    let mut by = a.whole.len() <=> b.whole.len();
    if by == Trit::Zero {
        by = compare_text(a.whole, b.whole);
    }
    if by == Trit::Zero {
        by = compare_text(a.fraction, b.fraction);
    }
    if a.negative { -by } else { by }
}
