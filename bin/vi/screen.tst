// The screen: every row written in place after each key, in one write.

use editor::COLS;
use editor::Editor;
use editor::Mode;
use editor::ROWS;
use trystd::io;
use trystd::keys::CR;
use trystd::keys::DEL;
use trystd::keys::ESC;

const TAB: Word = 8;
static BLANKS: [Tryte; 8] = [' '; 8]; // a tab's most
// The last of the control characters past DEL.
const C1_END: Tryte = 159;

pub struct Screen { out: Vec[Tryte] }

// How many columns `t`, which comes after `before`, takes at column `col`.
// A character past 9,841 is two trytes, the first below 0, and takes one
// column.
fn width(before: Tryte, t: Tryte, col: Word) -> Word {
    if t < 0 {
        0
    } else if t == '\t' && before >= 0 {
        TAB - col % TAB
    } else {
        1
    }
}

impl Screen {
    // Take the terminal's other page.
    pub fn new() -> Screen {
        let mut s = Screen { out: Vec::new() };
        s.sequence("[?1049h");
        s
    }

    // Back to what the terminal showed before.
    pub fn end(inout self) {
        self.sequence("[2J");
        self.sequence("[H");
        self.sequence("[?1049l");
        self.flush();
    }

    // Add an escape and `rest`.
    fn sequence(inout self, rest: [Tryte]) {
        self.out.push(ESC);
        self.out.append(rest);
    }

    // Write what is there. There is nowhere to say that it failed.
    fn flush(inout self) {
        let _ = io::write_all(io::STDOUT, self.out[..]);
        self.out.truncate(0);
    }

    // Scroll so that the cursor shows, then write every row, at the size the
    // console has now.
    pub fn draw(inout self, inout ed: Editor) {
        let (rows, cols) = io::terminal_size(io::STDOUT).unwrap_or((ROWS, COLS));
        let rows = rows.max(2);
        let cols = cols.max(2);
        let resized = rows != ed.rows || cols != ed.cols;
        ed.rows = rows;
        ed.cols = cols;
        let mut col = 0;
        let mut before: Tryte = 0;
        for t in ed.line()[..ed.at.x] {
            col += width(before, t, col);
            before = t;
        }
        ed.top = ed.top.min(ed.at.y).max(ed.at.y + 1 - ed.text_rows());
        ed.left = ed.left.min(col).max(col + 1 - cols);

        self.sequence("[?25l");
        if resized {
            self.sequence("[2J");
        }
        self.sequence("[H");
        for y in ed.top..ed.top + ed.text_rows() {
            if y <= ed.text.last() {
                self.row(ed.text.lines[y][..], ed.left, cols);
            } else {
                self.out.push('~');
                self.sequence("[K");
            }
            self.out.push(CR);
            self.out.push('\n');
        }
        if let Mode::Command(prompt) = ed.mode {
            self.out.push(prompt);
            self.status(ed.cmd[..], cols - 2);
        } else {
            self.status(ed.msg.as_str(), cols - 1);
            self.sequence(format("[{};{}H", ed.at.y - ed.top + 1, col - ed.left + 1).as_str());
        }
        self.sequence("[?25h");
        self.flush();
    }

    // Add at most the first `most` trytes of `s`, and clear the row's rest.
    fn status(inout self, s: [Tryte], most: Word) {
        self.out.append(s[..s.len().min(most)]);
        self.sequence("[K");
    }

    // Add columns `left` to `left + cols` of a line. What is no character
    // the console can show is blank: a tab, a control character, one past
    // 9,841, of which the console writes each tryte on its own.
    fn row(inout self, line: [Tryte], left: Word, cols: Word) {
        let end = left + cols;
        let mut col = 0;
        let mut before: Tryte = 0;
        let mut plain = 0; // from here to `i` goes out as it is
        let mut i = 0;
        while i < line.len() && col < end {
            let t = line[i];
            let next = col + width(before, t, col);
            let blank = t < ' ' || (t >= DEL && t <= C1_END) || before < 0;
            if blank {
                self.out.append(line[plain..i]);
                let n = next.min(end) - col.max(left);
                self.out.append(BLANKS[..n.max(0)]);
            }
            i += 1;
            if blank || col < left {
                plain = i;
            }
            col = next;
            before = t;
        }
        self.out.append(line[plain..i]);
        if col < end {
            self.sequence("[K");
        }
    }
}
