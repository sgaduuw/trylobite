// What the editor holds, and which part of it a key goes to.

use change::same_text;
use ex::command_key;
use insert::insert_key;
use normal::normal_key;
use text::Pos;
use text::Text;

// The screen when the console does not know its size.
pub const ROWS: Word = 24;
pub const COLS: Word = 80;

// A column past the end of every line.
pub const FAR: Word = 1000000000;

#[derive(Copy, Clone, Eq)]
pub enum Mode {
    Normal,
    Insert,
    // A `:` command, or a `/` or `?` search, is being typed after that
    // character, into `cmd`.
    Command(Tryte),
}

// The text and cursor as they were, for `u` and Ctrl-R.
pub struct Snapshot { pub text: Vec[Tryte], pub at: Pos, pub changed: bool }

pub struct Editor {
    pub text: Text,
    // The cursor, and the column that vertical moves aim for: FAR after `$`.
    pub at: Pos,
    pub want: Word,
    // The first line and column on the screen, and the screen's size, asked
    // of the console before each draw.
    pub top: Word,
    pub left: Word,
    pub rows: Word,
    pub cols: Word,
    pub mode: Mode,
    // The file's, empty for none.
    pub name: String,
    // The text is not what was last read or written.
    pub changed: bool,
    pub msg: String,
    pub cmd: Vec[Tryte],
    // What the operators and `x` took, for `p` and `P`: whole lines, or a
    // piece of text with a line break between each two parts.
    pub yank: Vec[Vec[Tryte]],
    pub yank_lines: bool,
    pub undo: Vec[Snapshot],
    pub redo: Vec[Snapshot],
    // The normal-mode command being typed: count, operator, count, motion,
    // the motion's character.
    pub keys: Vec[Tryte],
    // The keys since the command began, and those of the last change, for
    // `.`.
    pub rec: Vec[Tryte],
    pub dot: Vec[Tryte],
    // The last search, and whether it went back (`?`).
    pub pattern: Vec[Tryte],
    pub back: bool,
    // The last f, t, F or T and its character, for `;` and `,`.
    pub find: (Tryte, Tryte),
    // An operator's motion is moving: the cursor may go past the line's
    // last character.
    pub oping: bool,
    // Insert mode was left by the last key: `at.x` and `want` before it.
    pub left_insert: Option[(Word, Word)],
    pub quit: bool,
}

impl Editor {
    pub fn new() -> Editor {
        Editor {
            text: Text::of(""),
            at: Pos { y: 0, x: 0 },
            want: 0,
            top: 0,
            left: 0,
            rows: ROWS,
            cols: COLS,
            mode: Mode::Normal,
            name: String::new(),
            changed: false,
            msg: String::new(),
            cmd: Vec::new(),
            yank: Vec::new(),
            yank_lines: false,
            undo: Vec::new(),
            redo: Vec::new(),
            keys: Vec::new(),
            rec: Vec::new(),
            dot: Vec::new(),
            pattern: Vec::new(),
            back: false,
            find: (0, 0),
            oping: false,
            left_insert: None,
            quit: false,
        }
    }

    pub fn say(inout self, s: [Tryte]) {
        self.msg.clear();
        self.msg.append(s);
    }

    // The rows for text: the last one is the status line.
    pub fn text_rows(self) -> Word { self.rows - 1 }

    // The cursor's line.
    pub fn line(self) -> [Tryte] from self { self.text.lines[self.at.y][..] }

    // Go to column `x`, or the furthest the cursor may be: past the end in
    // insert mode.
    pub fn stay_in_line(inout self, x: Word) {
        let n = self.line().len();
        let past = self.mode == Mode::Insert || self.oping;
        self.at.x = x.min(if past { n } else { n - 1 }).max(0);
    }

    // The same, and vertical moves then aim for it.
    pub fn set_x(inout self, x: Word) {
        self.stay_in_line(x);
        self.want = self.at.x;
    }

    // To line `y`, at the column vertical moves aim for.
    pub fn to_line(inout self, y: Word) {
        self.at.y = y.min(self.text.last()).max(0);
        self.stay_in_line(self.want);
    }

    // To the first character of the line that is not a blank.
    pub fn to_first_text(inout self) {
        self.set_x(self.first_text());
    }

    // To the first text of line `y`.
    pub fn go(inout self, y: Word) {
        self.to_line(y);
        self.to_first_text();
    }

    pub fn first_text(self) -> Word {
        self.line().position(fn(t) t != ' ' && t != '\t').unwrap_or(0)
    }

    pub fn insert_mode(inout self) {
        self.mode = Mode::Insert;
        self.say("-- INSERT --");
    }

    // Do what `key` asks.
    pub fn key(inout self, key: Tryte) {
        if key < 0 {
            // The Escape that left insert mode was the start of this key's
            // sequence: back to where it was typed. `.` does the same with
            // both keys.
            if let Some((x, want)) = self.left_insert.take() {
                self.insert_mode();
                self.at.x = x;
                self.want = want;
            }
        } else {
            self.end_insert();
        }
        if self.mode == Mode::Normal && self.keys.is_empty() {
            self.rec.truncate(0);
        }
        self.rec.push(key);
        let mode = self.mode;
        match mode {
            Mode::Normal => normal_key(inout self, key),
            Mode::Insert => insert_key(inout self, key),
            Mode::Command(prompt) => command_key(inout self, prompt, key),
        }
    }

    // Insert mode was left for good: `.` repeats the insert now, and one
    // that changed nothing is nothing to undo.
    pub fn end_insert(inout self) {
        if self.left_insert.take().is_none() {
            return;
        }
        self.dot = Vec::of(self.rec[..]);
        if same_text(self) {
            if let Some(was) = self.undo.pop() {
                self.changed = was.changed;
            }
        }
    }
}
