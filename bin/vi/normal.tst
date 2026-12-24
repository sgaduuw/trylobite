// Normal mode: the keys of a command, and what each command does.

use change::join;
use change::operate;
use change::put;
use change::save;
use change::undo;
use editor::Editor;
use editor::FAR;
use editor::Mode;
use ex::ex;
use motion::is_letter;
use motion::Kind;
use motion::motion;
use text::Pos;
use trystd::keys::CTRL_B;
use trystd::keys::CTRL_C;
use trystd::keys::CTRL_F;
use trystd::keys::CTRL_L;
use trystd::keys::DELETE;
use trystd::keys::DOWN;
use trystd::keys::END;
use trystd::keys::ESC;
use trystd::keys::HOME;
use trystd::keys::LEFT;
use trystd::keys::OTHER;
use trystd::keys::PAGE_DOWN;
use trystd::keys::PAGE_UP;
use trystd::keys::RIGHT;
use trystd::keys::UP;

const CTRL_G: Tryte = 7;
const CTRL_R: Tryte = 18;

// The most a command is repeated.
const COUNT_MAX: Word = 99999;

// A key: onto the command being typed, which runs once it is whole. A key
// with a sequence of its own stands for the command that does the same.
pub fn normal_key(inout ed: Editor, key: Tryte) {
    if key == ESC || key == CTRL_C || key == OTHER {
        ed.keys.truncate(0);
        return;
    }
    ed.keys.push(match key {
        LEFT => 'h',
        RIGHT => 'l',
        UP => 'k',
        DOWN => 'j',
        HOME => '0',
        END => '$',
        DELETE => 'x',
        PAGE_UP => CTRL_B,
        PAGE_DOWN => CTRL_F,
        _ => key,
    });
    run_keys(inout ed);
}

// The count at `i` in `keys`, 0 for none, `i` going past it.
fn count(keys: [Tryte], inout i: Word) -> Word {
    let mut n = 0;
    while i < keys.len() && keys[i] >= '0' && keys[i] <= '9' && (keys[i] != '0' || n > 0) {
        n = (n * 10 + (keys[i] - '0') as Word).min(COUNT_MAX);
        i += 1;
    }
    n
}

fn holds(set: [Tryte], t: Tryte) -> bool { set.any(fn(s) s == t) }

// Run the command typed if it is whole: [count] [operator [count]] command
// [character]. A search's motion waits for its pattern on the status line.
pub fn run_keys(inout ed: Editor) {
    let keys = Vec::of(ed.keys[..]);
    let mut i = 0;
    let n1 = count(keys[..], inout i);
    let mut n2 = 0;
    let mut op: Tryte = 0;
    if i < keys.len() && holds("dcy", keys[i]) {
        op = keys[i];
        i += 1;
        n2 = count(keys[..], inout i);
    }
    if i == keys.len() {
        return;
    }
    let m = keys[i];
    let mut arg: Tryte = 0;
    if holds("fFtTrgZ", m) {
        if i + 1 == keys.len() {
            return;
        }
        arg = keys[i + 1];
    }
    if m == '/' || m == '?' {
        ed.mode = Mode::Command(m);
        ed.cmd.truncate(0);
        return;
    }
    ed.keys.truncate(0);
    ed.msg.clear();
    let given = if n1 == 0 && n2 == 0 { 0 } else { (n1.max(1) * n2.max(1)).min(COUNT_MAX) };
    let n = given.max(1);
    // Some commands are an operator and a motion.
    let (op, m) = if op != 0 {
        (op, m)
    } else {
        match m {
            'x' => ('d', 'l'),
            'X' => ('d', 'h'),
            'D' => ('d', '$'),
            'C' => ('c', '$'),
            's' => ('c', 'l'),
            'S' => ('c', 'c'),
            'Y' => ('y', 'y'),
            _ => (op, m),
        }
    };
    if op != 0 {
        operate(inout ed, op, m, arg, n, given);
    } else if motion(inout ed, m, arg, n, given) == Kind::No {
        command(inout ed, m, arg, n);
    }
    let change = if op != 0 { op != 'y' } else { holds("rJpP~", m) };
    if change && ed.mode == Mode::Normal {
        ed.dot = Vec::of(ed.rec[..]);
    }
}

// Command `m` that is no motion, with its character `arg`, `n` times.
fn command(inout ed: Editor, m: Tryte, arg: Tryte, n: Word) {
    let at = ed.at;
    match m {
        'r' => {
            if arg >= ' ' {
                over(inout ed, n, true, fn(_t) arg);
            }
        }
        '~' => over(inout ed, n, false, swap_case),
        'J' => {
            save(inout ed);
            for _ in 0..(n - 1).max(1) {
                join(inout ed);
            }
        }
        'p' | 'P' => {
            if !ed.yank.is_empty() {
                save(inout ed);
                for _ in 0..n {
                    put(inout ed, m == 'p');
                }
            }
        }
        'u' | CTRL_R => {
            for _ in 0..n {
                if !undo(inout ed, m == CTRL_R) {
                    break;
                }
            }
        }
        '.' => {
            let dot = Vec::of(ed.dot[..]);
            for _ in 0..n {
                for key in dot[..] {
                    ed.key(key);
                }
            }
        }
        'i' => insert_at(inout ed, at.x),
        'a' => insert_at(inout ed, at.x + 1),
        'I' => {
            let x = ed.first_text();
            insert_at(inout ed, x);
        }
        'A' => insert_at(inout ed, FAR),
        'o' => open_line(inout ed, at.y + 1),
        'O' => open_line(inout ed, at.y),
        ':' => {
            ed.mode = Mode::Command(':');
            ed.cmd.truncate(0);
        }
        'Z' => match arg {
            'Z' => ex(inout ed, "x"),
            'Q' => ex(inout ed, "q!"),
            _ => ed.say("Unknown command"),
        },
        CTRL_G => {
            ed.quoted_name();
            if ed.changed {
                ed.msg.append(" [Modified]");
            }
            write(inout ed.msg, " line {} of {}", ed.at.y + 1, ed.text.lines.len());
        }
        CTRL_L => {} // every key draws the screen again
        _ => ed.say("Unknown command"),
    }
}

// Put what `f` gives for each of the `n` characters from the cursor on in
// its place, and the cursor on the last (`on_last`) or after it.
fn over[F: Fn(Tryte) -> Tryte](inout ed: Editor, n: Word, on_last: bool, f: F) {
    let end = (ed.at.x + n).min(ed.line().len());
    if end == 0 {
        return; // an empty line
    }
    save(inout ed);
    for inout t in ed.text.lines[ed.at.y][ed.at.x..end] {
        t = f(t);
    }
    ed.set_x(if on_last { end - 1 } else { end });
}

fn swap_case(t: Tryte) -> Tryte {
    if !is_letter(t) {
        t
    } else if t >= 'a' {
        t - 32
    } else {
        t + 32
    }
}

fn insert_at(inout ed: Editor, x: Word) {
    save(inout ed);
    ed.insert_mode();
    ed.set_x(x);
}

// `o` and `O`: insert on a new line, which becomes line `y`.
fn open_line(inout ed: Editor, y: Word) {
    save(inout ed);
    ed.text.lines.insert(y, Vec::new());
    ed.at = Pos { y: y, x: 0 };
    ed.insert_mode();
    ed.set_x(0);
}
