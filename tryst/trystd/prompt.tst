// Asking at the terminal, a key at a time.

use io;

const CTRL_C: Tryte = 3;
const CTRL_D: Tryte = 4;
const BACKSPACE: Tryte = 8;
const RETURN: Tryte = 13;
const CTRL_U: Tryte = 21;
const DELETE: Tryte = 127;

// Print `prompt` and read a line from standard input: echoed if `echo` (a
// name), not if not (a password). Backspace erases a character, Ctrl-U the
// whole line, Ctrl-C drops it (an empty line). None at the end of the
// input, or for Ctrl-D on an empty line.
pub fn ask(prompt: [Tryte], echo: bool) -> Option[Vec[Tryte]] {
    ask_on(io::STDOUT, prompt, echo)
}

// The same with the prompt and the echo on descriptor `fd`, for a program
// whose standard output is something else's.
pub fn ask_on(fd: Word, prompt: [Tryte], echo: bool) -> Option[Vec[Tryte]] {
    out(fd, prompt);
    let mut line: Vec[Tryte] = Vec::new();
    let mut key: [Tryte; 1] = [0];
    loop {
        if io::read(io::STDIN, inout key[..]).unwrap_or(0) < 1 || key[0] == CTRL_D && line.is_empty() {
            out(fd, "\n");
            return None;
        }
        match key[0] {
            RETURN | '\n' => break,
            CTRL_C => {
                line.truncate(0);
                break;
            }
            BACKSPACE | DELETE => {
                erase(fd, inout line, echo);
            }
            CTRL_U => while erase(fd, inout line, echo) {},
            k => {
                // Below 0 is a character too, one past 9,841.
                if k >= ' ' || k < 0 {
                    line.push(k);
                    if echo {
                        out(fd, key[..]);
                    }
                }
            }
        }
    }
    out(fd, "\n");
    Some(line)
}

// Take the last character off `line`, and off the screen if `echo`: false
// if there was none.
fn erase(fd: Word, inout line: Vec[Tryte], echo: bool) -> bool {
    if line.pop().is_none() {
        return false;
    }
    if echo {
        out(fd, [BACKSPACE, ' ', BACKSPACE][..]);
    }
    true
}

// With `fd` gone there is nowhere to ask, and the read says so.
fn out(fd: Word, s: [Tryte]) {
    let _ = io::write_all(fd, s);
}
