// The lines of two files, and the changes that turn one into the other:
// a shortest edit script, from Myers' O(ND) algorithm ("An O(ND)
// Difference Algorithm and Its Variations", 1986), after the lines the
// two start and end with alike are set aside: a pass for each count of
// changes D, keeping each pass's furthest points for the way back, so
// memory grows as D squared.

// The multiplier of the lines' hash: a prime.
const HASH: Word = 1000003;

// Where a line starts in the text and where it ends, its newline
// included, with a hash of it to compare by first.
#[derive(Copy, Clone)]
struct Line { start: Word, end: Word, hash: Word }

pub struct Text { text: Vec[Tryte], lines: Vec[Line] }

impl Text {
    pub fn of(sink text: Vec[Tryte]) -> Text {
        let mut lines: Vec[Line] = Vec::new();
        let mut start = 0;
        // A polynomial hash, which wraps: lines it calls alike are then
        // compared whole.
        let mut hash = 0;
        for i in 0..text.len() {
            let t = text[i];
            hash = hash * HASH + t as Word;
            if t == '\n' || i + 1 == text.len() {
                lines.push(Line { start: start, end: i + 1, hash: hash });
                start = i + 1;
                hash = 0;
            }
        }
        Text { text: text, lines: lines }
    }

    pub fn len(self) -> Word { self.lines.len() }

    pub fn line(self, i: Word) -> [Tryte] from self {
        self.text[self.lines[i].start..self.lines[i].end]
    }
}

fn same(a: Text, i: Word, b: Text, j: Word) -> bool {
    a.lines[i].hash == b.lines[j].hash && a.line(i).same(b.line(j))
}

// Lines `start` to `end` - 1 of a file, counted from 0: none if they are
// the same.
#[derive(Copy, Clone)]
pub struct Span { pub start: Word, pub end: Word }

impl Span {
    pub fn len(self) -> Word { self.end - self.start }
}

// A change: the lines `old` of the first file become `new` of the second.
#[derive(Copy, Clone)]
pub struct Change { pub old: Span, pub new: Span }

// Whether pass `d` comes to diagonal `k` from the one above, by a line put
// in, and not from the one below, by a line taken away: from the furthest
// of the two, `below` and `above` as the pass before left them.
fn from_above(k: Word, d: Word, below: Word, above: Word) -> bool {
    k == -d || (k != d && below < above)
}

// The changes that turn `a` into `b`, in order.
pub fn between(a: Text, b: Text) -> Vec[Change] {
    // Set aside the lines both start and end with.
    let mut lo = 0;
    while lo < a.len() && lo < b.len() && same(a, lo, b, lo) {
        lo += 1;
    }
    let mut n = a.len() - lo;
    let mut m = b.len() - lo;
    while n > 0 && m > 0 && same(a, lo + n - 1, b, lo + m - 1) {
        n -= 1;
        m -= 1;
    }
    // v[k + off] is the furthest x reached on diagonal k = x - y.
    let off = n + m + 1;
    let mut v: Vec[Word] = Vec::new();
    for _ in 0..2 * off + 1 {
        v.push(0);
    }
    // trace holds v as each pass d found it, diagonals -(d+1)..=d+1, at
    // d * (d + 2): what the way back reads.
    let mut trace: Vec[Word] = Vec::new();
    let mut d = 0;
    loop {
        trace.append(v[off - d - 1..off + d + 2]);
        if pass(a, b, lo, n, m, d, inout v[..]) {
            break;
        }
        d += 1;
    }

    // Back from the end, a pass at a time, gathering runs of lines taken
    // away and put in into changes.
    let mut out: Vec[Change] = Vec::new();
    let mut x = n;
    let mut y = m;
    while d > 0 {
        let at = d * (d + 2) + d + 1; // diagonal 0 of this pass
        let k = x - y;
        let above = from_above(k, d, trace[at + k - 1], trace[at + k + 1]);
        let before = if above { k + 1 } else { k - 1 };
        let to_x = trace[at + before];
        let to_y = to_x - before;
        // Past the lines alike, to the one line taken away or put in.
        let alike = (x - to_x).min(y - to_y);
        x -= alike;
        y -= alike;
        let one = Change {
            old: Span { start: lo + to_x, end: lo + x },
            new: Span { start: lo + to_y, end: lo + y },
        };
        let last = out.len() - 1;
        if last >= 0 && out[last].old.start == one.old.end && out[last].new.start == one.new.end {
            out[last].old.start = one.old.start;
            out[last].new.start = one.new.start;
        } else {
            out.push(one);
        }
        x = to_x;
        y = to_y;
        d -= 1;
    }
    out[..].reverse();
    out
}

// Pass `d` over the `n` lines of `a` and `m` of `b` from line `lo`: each
// diagonal's furthest x with d changes, in `v`. Whether it reached the end.
fn pass(a: Text, b: Text, lo: Word, n: Word, m: Word, d: Word, inout v: [Word]) -> bool {
    let off = n + m + 1;
    let mut k = -d;
    while k <= d {
        let i = off + k;
        let mut x = if from_above(k, d, v[i - 1], v[i + 1]) { v[i + 1] } else { v[i - 1] + 1 };
        while x < n && x - k < m && same(a, lo + x, b, lo + x - k) {
            x += 1;
        }
        v[i] = x;
        if x >= n && x - k >= m {
            return true;
        }
        k += 2;
    }
    false
}
