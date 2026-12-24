// Motions: what moves the cursor, by itself or for an operator.

use editor::Editor;
use editor::FAR;
use search::search;
use text::Pos;
use text::Text;
use trystd::keys::CR;
use trystd::keys::CTRL_B;
use trystd::keys::CTRL_D;
use trystd::keys::CTRL_F;
use trystd::keys::CTRL_H;
use trystd::keys::CTRL_N;
use trystd::keys::CTRL_P;
use trystd::keys::CTRL_U;
use trystd::keys::DEL;

// What a motion did, for an operator: the range it covers runs to the
// character before the cursor (Exclusive), takes the cursor's character too
// (Inclusive), or is whole lines.
#[derive(Copy, Clone, Eq)]
pub enum Kind {
    // Not a motion.
    No,
    // A motion that could not move (no match): an operator does nothing.
    Fail,
    Exclusive,
    Inclusive,
    Lines,
}

// What sort of character for `w`, `b` and `e`.
#[derive(Copy, Clone, Eq)]
pub enum Class { Blank, Word, Other }

// The class of what is at `p`. Everything past ASCII counts as a letter, so
// both trytes of a character past 9,841, the first of them below 0. A
// line's end is a blank, whatever is before it.
pub fn class(text: Text, p: Pos) -> Class {
    if p.x > 0 && p.x < text.lines[p.y].len() && text.at(Pos { y: p.y, x: p.x - 1 }) < 0 {
        return Class::Word;
    }
    let t = text.at(p);
    match t {
        ' ' | '\t' => Class::Blank,
        '0'..='9' | '_' => Class::Word,
        _ => if is_letter(t) || t < 0 || t > DEL { Class::Word } else { Class::Other },
    }
}

pub fn is_letter(t: Tryte) -> bool {
    (t >= 'a' && t <= 'z') || (t >= 'A' && t <= 'Z')
}

// Move as motion `m` (with its character `arg`) does, `given` times: the
// count as typed, 0 for none.
pub fn motion(inout ed: Editor, m: Tryte, arg: Tryte, given: Word) -> Kind {
    let n = given.max(1);
    match m {
        'h' | CTRL_H => ed.set_x(ed.at.x - n),
        'l' | ' ' => ed.set_x(ed.at.x + n),
        '0' => ed.set_x(0),
        '^' => ed.to_first_text(),
        'w' => repeat(inout ed, n, word_forward),
        'b' => repeat(inout ed, n, word_back),
        'e' => {
            repeat(inout ed, n, word_end);
            return Kind::Inclusive;
        }
        '$' => {
            ed.to_line(ed.at.y + n - 1);
            ed.set_x(FAR);
            ed.want = FAR;
            return Kind::Inclusive;
        }
        'n' | 'N' => {
            let back = ed.back != (m == 'N');
            return if search(inout ed, back) { Kind::Exclusive } else { Kind::Fail };
        }
        '%' => return if bracket(inout ed) { Kind::Inclusive } else { Kind::Fail },
        'f' | 't' | 'F' | 'T' => {
            ed.find = (m, arg);
            return find_char(inout ed, m, arg, n, false);
        }
        ';' | ',' => {
            let kind = ed.find.0;
            let c = ed.find.1;
            if c == 0 {
                return Kind::Fail;
            }
            let kind = if m == ',' { other_case(kind) } else { kind };
            return find_char(inout ed, kind, c, n, true);
        }
        _ => return line_motion(inout ed, m, arg, n, given),
    }
    Kind::Exclusive
}

// Those that go by lines.
fn line_motion(inout ed: Editor, m: Tryte, arg: Tryte, n: Word, given: Word) -> Kind {
    let rows = ed.text_rows();
    let page = (rows - 2).max(1) * n;
    match m {
        'j' | CTRL_N => ed.to_line(ed.at.y + n),
        'k' | CTRL_P => ed.to_line(ed.at.y - n),
        CTRL_D => ed.to_line(ed.at.y + rows / 2),
        CTRL_U => ed.to_line(ed.at.y - rows / 2),
        CTRL_F => {
            ed.top = (ed.top + page).min(ed.text.last());
            ed.to_line(ed.top.max(ed.at.y));
        }
        CTRL_B => {
            ed.top = (ed.top - page).max(0);
            ed.to_line(ed.at.y.min(ed.top + rows - 1));
        }
        '+' | CR => ed.go(ed.at.y + n),
        '-' => ed.go(ed.at.y - n),
        'G' | 'g' => {
            if m == 'g' && arg != 'g' {
                return Kind::No;
            }
            ed.go(if given > 0 {
                given - 1
            } else if m == 'G' {
                ed.text.last()
            } else {
                0
            });
        }
        _ => return Kind::No,
    }
    Kind::Lines
}

// Take `step` from the cursor `n` times, or until it gets no further.
fn repeat[F: Fn(Editor) -> Pos](inout ed: Editor, n: Word, step: F) {
    for _ in 0..n {
        let to = step(ed);
        if to == ed.at {
            break;
        }
        ed.at = to;
    }
    ed.set_x(ed.at.x);
}

// `w`: the next word's start. An empty line is a word.
fn word_forward(ed: Editor) -> Pos {
    let mut p = ed.at;
    let c = class(ed.text, p);
    while let Some(q) = ed.text.next(p) {
        let same_line = q.y == p.y;
        p = q;
        if !same_line || class(ed.text, p) != c {
            break;
        }
    }
    while class(ed.text, p) == Class::Blank && !ed.text.lines[p.y].is_empty() {
        match ed.text.next(p) {
            Some(q) => p = q,
            None => break,
        }
    }
    p
}

// `b`: the start of this word, or the one before.
fn word_back(ed: Editor) -> Pos {
    let mut p = ed.at;
    while let Some(q) = ed.text.prev(p) {
        p = q;
        if class(ed.text, p) != Class::Blank || ed.text.lines[p.y].is_empty() {
            break;
        }
    }
    let c = class(ed.text, p);
    while c != Class::Blank && p.x > 0 && class(ed.text, Pos { y: p.y, x: p.x - 1 }) == c {
        p.x -= 1;
    }
    p
}

// `e`: the end of this word, or the next.
fn word_end(ed: Editor) -> Pos {
    let mut p = ed.at;
    while let Some(q) = ed.text.next(p) {
        p = q;
        if class(ed.text, p) != Class::Blank {
            break;
        }
    }
    let c = class(ed.text, p);
    while c != Class::Blank && class(ed.text, Pos { y: p.y, x: p.x + 1 }) == c {
        p.x += 1;
    }
    p
}

pub fn other_case(t: Tryte) -> Tryte {
    if t >= 'a' { t - 32 } else { t + 32 }
}

// f, t (forward) or F, T (back) to the `n`th `c` on the line. `again` for
// `;` and `,`: a t or T does not stop where it stands.
fn find_char(inout ed: Editor, kind: Tryte, c: Tryte, n: Word, again: bool) -> Kind {
    let step = if kind == 'f' || kind == 't' { 1 } else { -1 };
    let short = if kind == 't' || kind == 'T' { step } else { 0 };
    let len = ed.line().len();
    let mut x = ed.at.x + if again { short } else { 0 };
    for _ in 0..n {
        x += step;
        while x >= 0 && x < len && ed.line()[x] != c {
            x += step;
        }
        if x < 0 || x >= len {
            return Kind::Fail;
        }
    }
    ed.set_x(x - short);
    if step > 0 { Kind::Inclusive } else { Kind::Exclusive }
}

// `%`: from the first bracket at or after the cursor on the line to the one
// that matches it.
fn bracket(inout ed: Editor) -> bool {
    let pairs = "()[]{}";
    let mut p = ed.at;
    while p.x < ed.line().len() && !pairs.any(fn(t) t == ed.line()[p.x]) {
        p.x += 1;
    }
    let this = ed.text.at(p);
    let k = match pairs.position(fn(t) t == this) {
        Some(k) => k,
        None => return false,
    };
    let opens = k % 2 == 0;
    let other = pairs[if opens { k + 1 } else { k - 1 }];
    let mut depth = 1;
    while depth > 0 {
        let step = if opens { ed.text.next(p) } else { ed.text.prev(p) };
        match step {
            Some(q) => p = q,
            None => return false,
        }
        let t = ed.text.at(p);
        if t == this {
            depth += 1;
        } else if t == other {
            depth -= 1;
        }
    }
    ed.at = p;
    ed.set_x(p.x);
    true
}
