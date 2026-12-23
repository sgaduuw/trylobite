// Keys, as a terminal sends them.

use trystd::io;

pub const ESC: Tryte = 27;
const CTRL_H: Tryte = 8;
pub const CR: Tryte = 13;
pub const DEL: Tryte = 127;

#[derive(Copy, Clone)]
pub enum Key { Char(Tryte), Enter, Backspace, Up, Down, Home, End, PageUp, PageDown, Other }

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
    pub fn key(inout self) -> Option[Key] {
        loop {
            let t = self.read()?;
            let before = replace(inout self.before, t);
            if before == ESC && (t == '[' || t == 'O') {
                match self.sequence()? {
                    Key::Other => continue,
                    k => return Some(k),
                }
            }
            if before == CR && t == '\n' {
                continue;
            }
            return Some(match t {
                CR | '\n' => Key::Enter,
                DEL | CTRL_H => Key::Backspace,
                _ => Key::Char(t),
            });
        }
    }

    // The rest of ESC [ ... or ESC O ...: parameters, then a final tryte.
    fn sequence(inout self) -> Option[Key] {
        let mut n = 0; // the last parameter
        loop {
            let t = self.read()?;
            match t {
                '0'..='9' => n = n * 10 + (t - '0') as Word,
                ';' => n = 0,
                'A' => return Some(Key::Up),
                'B' => return Some(Key::Down),
                'H' => return Some(Key::Home),
                'F' => return Some(Key::End),
                '~' => {
                    return Some(match n {
                        1 | 7 => Key::Home,
                        4 | 8 => Key::End,
                        5 => Key::PageUp,
                        6 => Key::PageDown,
                        _ => Key::Other,
                    });
                }
                _ => return Some(Key::Other),
            }
        }
    }
}
