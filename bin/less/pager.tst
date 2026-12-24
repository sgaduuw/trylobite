// The text, the part of it on the screen, and what each key does.

use trystd::io;
use trystd::keys::CR;
use trystd::keys::CTRL_B;
use trystd::keys::CTRL_C;
use trystd::keys::CTRL_D;
use trystd::keys::CTRL_F;
use trystd::keys::CTRL_H;
use trystd::keys::CTRL_N;
use trystd::keys::CTRL_P;
use trystd::keys::CTRL_U;
use trystd::keys::DEL;
use trystd::keys::DOWN;
use trystd::keys::END;
use trystd::keys::ESC;
use trystd::keys::HOME;
use trystd::keys::PAGE_DOWN;
use trystd::keys::PAGE_UP;
use trystd::keys::UP;

// The screen when the console does not know its size.
const ROWS: Word = 24;
const COLS: Word = 80;
const TAB: Word = 8;

const CTRL_E: Tryte = 5;
const CTRL_V: Tryte = 22;
const CTRL_Y: Tryte = 25;

// Where a line starts in the text and where it ends, its newline left out.
#[derive(Copy, Clone)]
struct Line { start: Word, end: Word }

// A place on the screen's first row: a line, and which of the rows it
// wraps into.
#[derive(Copy, Clone, Eq, Ord)]
struct Pos { line: Word, row: Word }

static START: Pos = Pos { line: 0, row: 0 };

// What the last row says instead of where you are.
#[derive(Copy, Clone)]
enum Note { None, NoSearch, NotFound }

pub struct Pager {
    text: Vec[Tryte],
    lines: Vec[Line],
    // The file's, empty for standard input.
    name: String,
    top: Pos,
    rows: Word,
    cols: Word,
    // What / or ? looks for, and whether the last search went back.
    pattern: Vec[Tryte],
    back: bool,
    // The / or ? a search is being typed after, and what is typed of it.
    prompt: Option[Tryte],
    typed: Vec[Tryte],
    // The number typed before a move.
    count: Option[Word],
    note: Note,
    // What is to be written, a screen at a time.
    screen: Vec[Tryte],
}

fn find_lines(text: [Tryte]) -> Vec[Line] {
    let mut lines: Vec[Line] = Vec::new();
    let mut start = 0;
    for i in 0..text.len() {
        if text[i] == '\n' {
            // A CR before the newline is the line's end too.
            let cr = i > start && text[i - 1] == CR;
            lines.push(Line { start: start, end: if cr { i - 1 } else { i } });
            start = i + 1;
        }
    }
    if start < text.len() {
        lines.push(Line { start: start, end: text.len() });
    }
    lines
}

fn is_control(t: Tryte) -> bool {
    (t >= 0 && t < ' ') || t == DEL
}

// How many columns `t` takes at column `col`. The first tryte of a
// character past 9,841 is below 0, and the console shows nothing for it.
fn width(t: Tryte, col: Word) -> Word {
    if t == '\t' {
        TAB - col % TAB
    } else if is_control(t) {
        2
    } else if t < 0 {
        0
    } else {
        1
    }
}

impl Pager {
    pub fn of(sink text: Vec[Tryte], name: [Tryte]) -> Pager {
        let lines = find_lines(text[..]);
        Pager {
            text: text,
            lines: lines,
            name: String::of(name),
            top: START,
            rows: ROWS,
            cols: COLS,
            pattern: Vec::new(),
            back: false,
            prompt: None,
            typed: Vec::new(),
            count: None,
            note: Note::None,
            screen: Vec::new(),
        }
    }

    // How many screen rows line `i` wraps into.
    fn rows_of(self, i: Word) -> Word {
        let mut col = 0;
        for t in self.text[self.lines[i].start..self.lines[i].end] {
            col += width(t, col);
        }
        ((col + self.cols - 1) / self.cols).max(1)
    }

    // Rows for text: all but the last, which says where you are.
    fn text_rows(self) -> Word { self.rows - 1 }

    fn next(self, p: Pos) -> Option[Pos] {
        if p.row + 1 < self.rows_of(p.line) {
            Some(Pos { line: p.line, row: p.row + 1 })
        } else if p.line + 1 < self.lines.len() {
            Some(Pos { line: p.line + 1, row: 0 })
        } else {
            None
        }
    }

    fn prev(self, p: Pos) -> Option[Pos] {
        if p.row > 0 {
            Some(Pos { line: p.line, row: p.row - 1 })
        } else if p.line > 0 {
            Some(Pos { line: p.line - 1, row: self.rows_of(p.line - 1) - 1 })
        } else {
            None
        }
    }

    // `p`, `n` rows up, or the start.
    fn above(self, p: Pos, n: Word) -> Pos {
        let mut at = p;
        for _ in 0..n {
            match self.prev(at) {
                Some(q) => at = q,
                None => break,
            }
        }
        at
    }

    // The furthest the first row goes: where the last screen starts.
    fn last_top(self) -> Pos {
        let last = self.lines.len() - 1;
        if last < 0 {
            return START;
        }
        self.above(Pos { line: last, row: self.rows_of(last) - 1 }, self.text_rows() - 1)
    }

    fn down(inout self, n: Word) {
        let end = self.last_top();
        for _ in 0..n {
            if self.top >= end {
                break;
            }
            self.top = self.next(self.top).unwrap_or(end);
        }
    }

    fn up(inout self, n: Word) {
        self.top = self.above(self.top, n);
    }

    // Put line `i` (from 0), or the last if there is none, on the first row,
    // or as near as the end allows.
    fn go(inout self, i: Word) {
        let to = Pos { line: i.min(self.lines.len() - 1).max(0), row: 0 };
        let end = self.last_top();
        self.top = if to < end { to } else { end };
    }

    // Find the pattern from the line after the first row's (before it,
    // going back), and show that line first.
    fn search(inout self, back: bool) {
        if self.pattern.is_empty() {
            self.note = Note::NoSearch;
            return;
        }
        let step = if back { -1 } else { 1 };
        let mut i = self.top.line + step;
        while i >= 0 && i < self.lines.len() {
            if self.holds(i) {
                self.go(i);
                return;
            }
            i += step;
        }
        self.note = Note::NotFound;
    }

    fn holds(self, i: Word) -> bool {
        let l = self.lines[i];
        for k in l.start..l.end {
            if self.matches(k, l.end) {
                return true;
            }
        }
        false
    }

    // Whether the pattern, which is not empty, is at `k` in a line that
    // ends at `end`.
    fn matches(self, k: Word, end: Word) -> bool {
        let n = self.pattern.len();
        self.text[k] == self.pattern[0] && end - k >= n && self.text[k..k + n].same(self.pattern[..])
    }

    // A key while a search is typed after `kind`.
    fn search_key(inout self, kind: Tryte, key: Tryte) {
        match key {
            CTRL_C | ESC => self.prompt = None,
            CTRL_H => {
                if self.typed.pop().is_none() {
                    self.prompt = None;
                }
            }
            CR => {
                self.prompt = None;
                self.back = kind == '?';
                if !self.typed.is_empty() {
                    self.pattern = replace(inout self.typed, Vec::new());
                }
                self.search(self.back);
            }
            _ => {
                if key >= ' ' {
                    self.typed.push(key);
                }
            }
        }
    }

    // Do what `key` asks: false to quit.
    pub fn key(inout self, key: Tryte) -> bool {
        let prompt = self.prompt;
        if let Some(kind) = prompt {
            self.search_key(kind, key);
            return true;
        }
        if key >= '0' && key <= '9' {
            let n = self.count.unwrap_or(0);
            if n < 100000000 {
                self.count = Some(n * 10 + (key - '0') as Word);
            }
            return true;
        }
        // How far a move goes: the count typed, or a row, half a screen or
        // a screen.
        let count = self.count.take();
        let one = count.unwrap_or(1);
        let half = count.unwrap_or(self.rows / 2);
        let screen = count.unwrap_or(self.text_rows());
        match key {
            'q' | 'Q' => return false,
            ' ' | 'f' | CTRL_F | CTRL_V | PAGE_DOWN => self.down(screen),
            'b' | CTRL_B | PAGE_UP => self.up(screen),
            'j' | 'e' | CTRL_N | CTRL_E | CR | DOWN => self.down(one),
            'k' | 'y' | CTRL_P | CTRL_Y | UP => self.up(one),
            'd' | CTRL_D => self.down(half),
            'u' | CTRL_U => self.up(half),
            'g' | '<' | HOME => self.go(one - 1),
            'G' | '>' | END => match count {
                Some(n) => self.go(n - 1),
                None => self.top = self.last_top(),
            },
            '/' | '?' => {
                self.prompt = Some(key);
                self.typed.truncate(0);
            }
            'n' => self.search(self.back),
            'N' => self.search(!self.back),
            _ => {} // r and Ctrl-L too: every key draws the screen again
        }
        true
    }

    // Add row `row` of line `i`, matches of the pattern in reverse video.
    fn row(inout self, i: Word, row: Word) {
        let l = self.lines[i];
        let first = row * self.cols;
        let last = first + self.cols;
        let mut col = 0;
        let mut lit = 0; // trytes of a match still to show in reverse
        let mut reverse = false;
        for k in l.start..l.end {
            if col >= last {
                break;
            }
            let t = self.text[k];
            if lit == 0 && !self.pattern.is_empty() && self.matches(k, l.end) {
                lit = self.pattern.len();
            }
            let on = lit > 0;
            if on {
                lit -= 1;
            }
            let wide = width(t, col);
            for c in 0..wide {
                if col + c < first || col + c >= last {
                    continue;
                }
                if on != reverse {
                    reverse = on;
                    self.out(if on { "[7m" } else { "[27m" });
                }
                self.screen.push(if t == '\t' {
                    ' '
                } else if !is_control(t) {
                    t
                } else if c == 0 {
                    '^'
                } else if t == DEL {
                    '?'
                } else {
                    t + '@'
                });
            }
            col += wide;
        }
        if reverse {
            self.out("[27m");
        }
        if col < last {
            self.out("[K");
        }
    }

    // Add an escape and `sequence`.
    fn out(inout self, sequence: [Tryte]) {
        self.screen.push(ESC);
        self.screen.append(sequence);
    }

    // Ask the console's size. Rows wrap differently when it has changed:
    // keep the first row's line.
    fn measure(inout self) {
        let (rows, cols) = io::terminal_size(io::STDOUT).unwrap_or((ROWS, COLS));
        let rows = rows.max(2);
        let cols = cols.max(2);
        if rows != self.rows || cols != self.cols {
            self.rows = rows;
            self.cols = cols;
            self.go(self.top.line);
        }
    }

    // The first screen, on the terminal's other page.
    pub fn begin(inout self) {
        self.out("[?1049h");
        self.out("[2J");
        self.draw();
    }

    // Back to what the terminal showed before.
    pub fn end(inout self) {
        self.out("[2J");
        self.out("[H");
        self.out("[?1049l");
        self.flush();
    }

    // Write the whole screen at once, at the size the console has now.
    pub fn draw(inout self) {
        self.measure();
        self.out("[?25l");
        self.out("[H");
        let mut p: Option[Pos] = if self.lines.is_empty() { None } else { Some(self.top) };
        for _ in 0..self.text_rows() {
            match p {
                Some(at) => {
                    self.row(at.line, at.row);
                    p = self.next(at);
                }
                None => {
                    self.screen.push('~');
                    self.out("[K");
                }
            }
            self.screen.push(CR);
            self.screen.push('\n');
        }
        self.status();
        self.out("[27m");
        self.out("[K");
        self.out("[?25h");
        self.flush();
    }

    // Add the last row: the search being typed, or where you are.
    fn status(inout self) {
        let prompt = self.prompt;
        if let Some(kind) = prompt {
            self.screen.push(kind);
            let from_end = self.typed.len().min(self.cols - 2);
            self.screen.append(self.typed[self.typed.len() - from_end..]);
            return;
        }
        self.out("[7m");
        let most = self.cols - 1;
        let at_end = self.top >= self.last_top();
        match replace(inout self.note, Note::None) {
            Note::NoSearch => say(inout self.screen, most, "No previous search"),
            Note::NotFound => say(inout self.screen, most, "Pattern not found"),
            Note::None => {
                if at_end {
                    say(inout self.screen, most, "(END)");
                } else if self.top == START && !self.name.is_empty() {
                    say(inout self.screen, most, self.name.as_str());
                } else {
                    say(inout self.screen, most, ":");
                }
            }
        }
    }

    // Write what is there. There is nowhere to say that it failed.
    fn flush(inout self) {
        let _ = io::write_all(io::STDOUT, self.screen[..]);
        self.screen.truncate(0);
    }
}

// Add at most the first `most` trytes of `s`.
fn say(inout screen: Vec[Tryte], most: Word, s: [Tryte]) {
    screen.append(s[..s.len().min(most)]);
}
