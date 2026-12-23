// The line editor. Keys edit the line at the cursor, as in a Unix
// shell's: left and right (or Ctrl-B, Ctrl-F), Home and End (Ctrl-A,
// Ctrl-E), Backspace, Delete (Ctrl-D is the live console's end of
// input), Ctrl-U and Ctrl-K (erase before and after the cursor), Ctrl-W
// (the word before it), Ctrl-L (clear the screen), up and down (Ctrl-P,
// Ctrl-N) through the last HIST_N lines typed, Ctrl-C (drop the line)
// and Tab, which completes a command or a path (complete.tst).
//
// The terminal follows with what any terminal understands: a backspace
// moves left and a character prints over what is there, so the line's
// tail is printed again after a change. What a key prints is gathered
// and written before the next key is read.

use complete::complete;
use layout::CTRL_C;
use lex::is_digit;
use trystd::io;
use trystd::io::Out;
use trystd::io::STDIN;
use trystd::io::STDOUT;
use vars::Vars;

// Characters kept from a typed line.
const LINE_MAX: Word = 240;
// Lines up and down go through.
const HIST_N: Word = 16;

const BS: Tryte = 8;
const ESC: Tryte = 27;
const DEL: Tryte = 127;
const CR: Tryte = 13;
const CTRL_A: Tryte = 1;
const CTRL_B: Tryte = 2;
const BREAK: Tryte = CTRL_C as Tryte;
const CTRL_E: Tryte = 5;
const CTRL_F: Tryte = 6;
const CTRL_K: Tryte = 11;
const CTRL_L: Tryte = 12;
const CTRL_N: Tryte = 14;
const CTRL_P: Tryte = 16;
const CTRL_U: Tryte = 21;
const CTRL_W: Tryte = 23;

// What came before a key.
#[derive(Copy, Clone, Eq)]
enum State {
    Plain,
    // A carriage return: a newline right after it ends nothing more.
    Cr,
    Esc,
    // Inside ESC [ or ESC O, before its final character.
    Seq,
}

// What `read` ended with.
#[derive(Copy, Clone)]
pub enum Got {
    Line,
    // Ctrl-C: the line is dropped.
    Cancel,
    // The end of standard input.
    End,
}

pub struct Editor {
    // The line as typed, once `read` gives Got::Line.
    pub line: Vec[Tryte],
    pub cur: Word,
    hist: Vec[Vec[Tryte]],
    // The history line shown: past the last is the line being typed, which
    // waits in `draft` meanwhile.
    hpos: Word,
    draft: Vec[Tryte],
    state: State,
    // An escape sequence's number, as the 3 of ESC [ 3 ~.
    param: Word,
    // The last key was a Tab that found several names.
    pub tabbed: bool,
    pub out: Out,
}

impl Editor {
    pub fn new() -> Editor {
        Editor {
            line: Vec::new(),
            cur: 0,
            hist: Vec::new(),
            hpos: 0,
            draft: Vec::new(),
            state: State::Plain,
            param: 0,
            tabbed: false,
            out: Out::to(STDOUT),
        }
    }

    // Prompt for a line and read it from standard input: one that goes on
    // with what came before, with `more`. `vars` is for Tab, which looks
    // where $PATH says.
    pub fn read(inout self, more: bool, vars: Vars) -> Got {
        self.out = Out::to(STDOUT); // one that has failed writes no more
        self.out.str(if more { "> " } else { "$ " });
        self.line.truncate(0);
        self.cur = 0;
        self.hpos = self.hist.len();
        loop {
            let _ = self.out.flush();
            let mut key: [Tryte; 1] = [0; 1];
            if io::read(STDIN, inout key[..]) != Ok(1) {
                let _ = self.out.line(); // end the prompt's line
                return Got::End;
            }
            if let Some(got) = self.key(key[0], vars) {
                return got;
            }
        }
    }

    // Do what key `c` says: Some once the line is done.
    fn key(inout self, c: Tryte, vars: Vars) -> Option[Got] {
        if c == '\0' {
            return None; // NUL is ignored
        }
        let again = replace(inout self.tabbed, false);
        let state = replace(inout self.state, State::Plain);
        if state == State::Esc {
            // ESC [ and ESC O start a sequence, as the arrow keys send;
            // anything else after ESC (Alt+key) is dropped.
            if c == '[' || c == 'O' {
                self.param = 0;
                self.state = State::Seq;
            }
            return None;
        }
        if state == State::Seq {
            // The final character, @ to ~, says the key; a number may come
            // before it, and of several the last counts.
            if c >= '@' {
                self.sequence(c);
                return None;
            }
            self.state = State::Seq;
            self.param = if is_digit(c) {
                (self.param * 10 + (c - '0') as Word).min(999) // past any key's
            } else {
                0
            };
            return None;
        }
        match c {
            ESC => self.state = State::Esc,
            CR | '\n' => {
                // Enter may send CR, LF or CR LF: one line each.
                if c == CR {
                    self.state = State::Cr;
                } else if state == State::Cr {
                    return None;
                }
                self.show(self.cur);
                let _ = self.out.line();
                self.remember();
                return Some(Got::Line);
            }
            BREAK => {
                self.out.str("^C");
                let _ = self.out.line();
                return Some(Got::Cancel);
            }
            BS | DEL => self.erase_before(1.min(self.cur)),
            '\t' => complete(inout self, vars, again),
            CTRL_A => self.home(),
            CTRL_E => self.end(),
            CTRL_B => self.left(),
            CTRL_F => self.right(),
            CTRL_U => self.erase_before(self.cur),
            CTRL_K => self.erase(self.line.len() - self.cur),
            CTRL_W => {
                let mut start = self.cur;
                while start > 0 && self.line[start - 1] == ' ' {
                    start -= 1;
                }
                while start > 0 && self.line[start - 1] != ' ' {
                    start -= 1;
                }
                self.erase_before(self.cur - start);
            }
            CTRL_L => {
                self.out.put(ESC);
                self.out.str("[H");
                self.out.put(ESC);
                self.out.str("[2J");
                self.redraw();
            }
            CTRL_P => self.up(),
            CTRL_N => self.down(),
            _ => if c >= ' ' {
                self.insert(c); // other control characters are dropped
            },
        }
        None
    }

    // The escape sequence ending in `c`.
    fn sequence(inout self, c: Tryte) {
        match (c, self.param) {
            ('A', _) => self.up(),
            ('B', _) => self.down(),
            ('C', _) => self.right(),
            ('D', _) => self.left(),
            ('H', _) | ('~', 1) | ('~', 7) => self.home(),
            ('F', _) | ('~', 4) | ('~', 8) => self.end(),
            ('~', 3) => self.erase(1.min(self.line.len() - self.cur)),
            _ => {}
        }
    }

    // --- moving and changing ----------------------------------------------------

    pub fn repeat(inout self, n: Word, c: Tryte) {
        for _ in 0..n {
            self.out.put(c);
        }
    }

    fn left(inout self) {
        if self.cur > 0 {
            self.cur -= 1;
            self.out.put(BS);
        }
    }

    fn right(inout self) {
        if self.cur < self.line.len() {
            // Printing it moves past it.
            self.out.put(self.line[self.cur]);
            self.cur += 1;
        }
    }

    fn home(inout self) {
        self.repeat(self.cur, BS);
        self.cur = 0;
    }

    fn end(inout self) {
        self.show(self.cur);
        self.cur = self.line.len();
    }

    // Put `c` in at the cursor, which moves past it, if there is room:
    // whether there was.
    pub fn insert(inout self, c: Tryte) -> bool {
        if self.line.len() == LINE_MAX {
            return false;
        }
        self.line.insert(self.cur, c);
        self.show(self.cur);
        self.cur += 1;
        self.repeat(self.line.len() - self.cur, BS);
        true
    }

    // Erase the `n` characters before the cursor.
    fn erase_before(inout self, n: Word) {
        self.repeat(n, BS);
        self.cur -= n;
        self.erase(n);
    }

    // Erase the `n` characters from the cursor on: what follows closes up,
    // is printed again, and blanks what it left behind.
    fn erase(inout self, n: Word) {
        if n == 0 {
            return;
        }
        let tail = Vec::of(self.line[self.cur + n..]);
        self.line.truncate(self.cur);
        self.line.append(tail[..]);
        self.show(self.cur);
        self.repeat(n, ' ');
        self.repeat(n + tail.len(), BS);
    }

    // Print the line from `start` to its end.
    fn show(inout self, start: Word) {
        self.out.str(self.line[start..]);
    }

    // The prompt and the line again, the cursor back where it was.
    pub fn redraw(inout self) {
        self.out.str("$ ");
        self.show(0);
        self.repeat(self.line.len() - self.cur, BS);
    }

    // Make the line `text`, shown in place of the old one, with the cursor
    // at its end.
    fn set_line(inout self, sink text: Vec[Tryte]) {
        self.repeat(self.cur, BS);
        let blank = (self.line.len() - text.len()).max(0);
        self.line = text;
        self.show(0);
        self.cur = self.line.len();
        self.repeat(blank, ' ');
        self.repeat(blank, BS);
    }

    // --- history ----------------------------------------------------------------

    fn up(inout self) {
        if self.hpos == 0 {
            return;
        }
        if self.hpos == self.hist.len() {
            self.draft = Vec::of(self.line[..]);
        }
        self.hpos -= 1;
        self.set_line(Vec::of(self.hist[self.hpos][..]));
    }

    fn down(inout self) {
        if self.hpos == self.hist.len() {
            return;
        }
        self.hpos += 1;
        self.set_line(Vec::of(if self.hpos == self.hist.len() {
            self.draft[..]
        } else {
            self.hist[self.hpos][..]
        }));
    }

    // Keep the line as the newest in the history, unless it is empty or the
    // newest already; the oldest goes when HIST_N are kept.
    fn remember(inout self) {
        let n = self.hist.len();
        if self.line.is_empty() || (n > 0 && self.hist[n - 1][..].same(self.line[..])) {
            return;
        }
        if n == HIST_N {
            self.hist.remove(0);
        }
        self.hist.push(Vec::of(self.line[..]));
    }
}
