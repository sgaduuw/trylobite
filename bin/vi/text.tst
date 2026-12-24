// The text: its lines, places in it, and taking pieces out.

// A place: a line, and a tryte in it. One past a line's last tryte is its
// line break.
#[derive(Copy, Clone, Eq, Ord)]
pub struct Pos { pub y: Word, pub x: Word }

// Never without a line: an empty file is one empty line.
pub struct Text { pub lines: Vec[Vec[Tryte]] }

impl Text {
    // The text of a file that holds `s`.
    pub fn of(s: [Tryte]) -> Text {
        let mut lines: Vec[Vec[Tryte]] = Vec::new();
        let mut start = 0;
        for i in 0..s.len() {
            if s[i] == '\n' {
                lines.push(Vec::of(s[start..i]));
                start = i + 1;
            }
        }
        if start < s.len() || lines.is_empty() {
            lines.push(Vec::of(s[start..]));
        }
        Text { lines: lines }
    }

    // What its file holds, every line ended.
    pub fn whole(self) -> Vec[Tryte] {
        let mut all: Vec[Tryte] = Vec::new();
        if self.lines.len() == 1 && self.lines[0].is_empty() {
            return all;
        }
        for line in self.lines[..] {
            all.append(line[..]);
            all.push('\n');
        }
        all
    }

    pub fn last(self) -> Word { self.lines.len() - 1 }

    // The tryte at `p`: a line break is a blank, so a gap between words.
    pub fn at(self, p: Pos) -> Tryte {
        if p.x < self.lines[p.y].len() { self.lines[p.y][p.x] } else { ' ' }
    }

    // The place after `p`, or None at the text's end.
    pub fn next(self, p: Pos) -> Option[Pos] {
        if p.x < self.lines[p.y].len() {
            Some(Pos { y: p.y, x: p.x + 1 })
        } else if p.y < self.last() {
            Some(Pos { y: p.y + 1, x: 0 })
        } else {
            None
        }
    }

    pub fn prev(self, p: Pos) -> Option[Pos] {
        if p.x > 0 {
            Some(Pos { y: p.y, x: p.x - 1 })
        } else if p.y > 0 {
            Some(Pos { y: p.y - 1, x: self.lines[p.y - 1].len() })
        } else {
            None
        }
    }

    // Take the rest of a line off at `p`.
    pub fn split(inout self, p: Pos) -> Vec[Tryte] {
        let rest = Vec::of(self.lines[p.y][p.x..]);
        self.lines[p.y].truncate(p.x);
        rest
    }

    // Take out the lines from `first` up to `end`, which it leaves. The
    // caller sees to it that a line stays.
    pub fn cut_lines(inout self, first: Word, end: Word) {
        let mut y = -1;
        self.lines.retain(fn(_line) {
            y += 1;
            y < first || y >= end
        });
    }

    // A copy of what is from `a` up to `b`, a piece for each line it touches.
    pub fn copy(self, a: Pos, b: Pos) -> Vec[Vec[Tryte]] {
        let mut pieces: Vec[Vec[Tryte]] = Vec::new();
        for y in a.y..b.y + 1 {
            let start = if y == a.y { a.x } else { 0 };
            let to = if y == b.y { b.x } else { self.lines[y].len() };
            pieces.push(Vec::of(self.lines[y][start..to]));
        }
        pieces
    }

    // Take out what is from `a` up to `b`.
    pub fn cut(inout self, a: Pos, b: Pos) {
        let rest = self.split(b);
        self.cut_lines(a.y + 1, b.y + 1);
        self.lines[a.y].truncate(a.x);
        self.lines[a.y].append(rest[..]);
    }
}
