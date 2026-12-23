// Keys, as a terminal sends them. A key is a tryte: what was typed, or
// for one with a sequence of its own the control character that does the
// same, or a number below 0, which `key` gives for nothing else.

use trystd::io;

pub const ESC: Tryte = 27;
pub const CTRL_B: Tryte = 2;
pub const CTRL_F: Tryte = 6;
pub const CTRL_H: Tryte = 8;
pub const CTRL_N: Tryte = 14;
pub const CTRL_P: Tryte = 16;
pub const CR: Tryte = 13;
pub const DEL: Tryte = 127;

pub const HOME: Tryte = -1;
pub const END: Tryte = -2;
const OTHER: Tryte = -3;

// Keys from descriptor `fd`, read a tryte at a time so that what is typed
// after quitting is left for the shell. An escape followed by `[` or `O`
// starts a key's sequence (an arrow); on its own it is the Escape key.
// `before` is the tryte read last.
pub struct Input { fd: Word, before: Tryte }

impl Input {
    pub fn of(fd: Word) -> Input {
        Input { fd: fd, before: 0 }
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
            if before == ESC && (t == '[' || t == 'O') {
                let key = self.sequence()?;
                if key == OTHER {
                    continue;
                }
                return Some(key);
            }
            if before == CR && t == '\n' {
                continue;
            }
            // The console cuts a character past 9,841 to a tryte, which may
            // be below 0: 0 is no key.
            return Some(t.max(0));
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
                'A' => return Some(CTRL_P),
                'B' => return Some(CTRL_N),
                'H' => return Some(HOME),
                'F' => return Some(END),
                '~' => {
                    return Some(match n {
                        1 | 7 => HOME,
                        4 | 8 => END,
                        5 => CTRL_B,
                        6 => CTRL_F,
                        _ => OTHER,
                    });
                }
                _ => return Some(OTHER),
            }
        }
    }
}
