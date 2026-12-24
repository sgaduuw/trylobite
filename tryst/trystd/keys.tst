// Keys, as a terminal sends them, for a program that takes the screen. A
// key is a tryte: what was typed, or a number below 0 for one with a
// sequence of its own (an arrow). Enter is CR and Backspace CTRL_H,
// whichever of their two characters the terminal sends.

use io;

pub const CTRL_B: Tryte = 2;
pub const CTRL_C: Tryte = 3;
pub const CTRL_D: Tryte = 4;
pub const CTRL_F: Tryte = 6;
pub const CTRL_H: Tryte = 8;
pub const CTRL_L: Tryte = 12;
pub const CR: Tryte = 13;
pub const CTRL_N: Tryte = 14;
pub const CTRL_P: Tryte = 16;
pub const CTRL_U: Tryte = 21;
pub const ESC: Tryte = 27;
pub const DEL: Tryte = 127;

pub const UP: Tryte = -1;
pub const DOWN: Tryte = -2;
pub const LEFT: Tryte = -3;
pub const RIGHT: Tryte = -4;
pub const HOME: Tryte = -5;
pub const END: Tryte = -6;
pub const DELETE: Tryte = -7;
pub const PAGE_UP: Tryte = -8;
pub const PAGE_DOWN: Tryte = -9;
// A sequence that is none of these.
pub const OTHER: Tryte = -10;

// Keys from descriptor `fd`, read a tryte at a time so that what is typed
// after quitting is left for the shell. Nothing says whether more input
// waits, so an escape is the Escape key at once. When `[` follows it, it
// began a sequence, whose key comes next: so a key below 0 always follows
// an ESC that nobody pressed. With `esc_o`, an `O` begins one too: a
// terminal in its application mode sends ESC O A for an arrow. Without, it
// is an O typed after Escape. `before` is the tryte read last.
pub struct Input { fd: Word, esc_o: bool, before: Tryte }

impl Input {
    pub fn of(fd: Word, esc_o: bool) -> Input {
        Input { fd: fd, esc_o: esc_o, before: 0 }
    }

    fn read(inout self) -> Option[Tryte] {
        let mut t: [Tryte; 1] = [0];
        match io::read(self.fd, inout t[..]) {
            Ok(1) => Some(t[0]),
            _ => None,
        }
    }

    // The next key: None at the end of input.
    pub fn key(inout self) -> Option[Tryte] {
        loop {
            let t = self.read()?;
            let before = replace(inout self.before, t);
            if before == ESC && (t == '[' || (t == 'O' && self.esc_o)) {
                return self.sequence();
            }
            if before == CR && t == '\n' {
                continue;
            }
            return Some(match t {
                '\n' => CR,
                DEL => CTRL_H,
                // The console cuts a character past 9,841 to a tryte, which
                // may be below 0: 0 is no key.
                _ => t.max(0),
            });
        }
    }

    // The rest of ESC [ ... or ESC O ...: parameters, then a final tryte.
    fn sequence(inout self) -> Option[Tryte] {
        let mut n = 0; // the last parameter
        loop {
            let t = self.read()?;
            match t {
                '0'..='9' => n = n * 10 + (t - '0') as Word,
                ';' => n = 0,
                'A' => return Some(UP),
                'B' => return Some(DOWN),
                'C' => return Some(RIGHT),
                'D' => return Some(LEFT),
                'H' => return Some(HOME),
                'F' => return Some(END),
                '~' => {
                    return Some(match n {
                        1 | 7 => HOME,
                        3 => DELETE,
                        4 | 8 => END,
                        5 => PAGE_UP,
                        6 => PAGE_DOWN,
                        _ => OTHER,
                    });
                }
                _ => return Some(OTHER),
            }
        }
    }
}
