// Changes to the text: the operators, put, join, undo.

use editor::Editor;
use editor::FAR;
use editor::Snapshot;
use motion::Class;
use motion::class;
use motion::Kind;
use motion::motion;
use text::Pos;
use text::Text;

// The changes `u` can take back, the oldest dropped first: each is a copy
// of the whole text.
const UNDO_MAX: Word = 50;

fn snapshot(ed: Editor) -> Snapshot {
    Snapshot { text: ed.text.whole(), at: ed.at, changed: ed.changed }
}

// Keep the text as it is for `u`, before a change.
pub fn save(inout ed: Editor) {
    if ed.undo.len() == UNDO_MAX {
        let _ = ed.undo.remove(0);
    }
    ed.undo.push(snapshot(ed));
    ed.redo.truncate(0);
    ed.changed = true;
}

// Whether the text is as the last `save` kept it.
pub fn same_text(ed: Editor) -> bool {
    let n = ed.undo.len();
    n > 0 && ed.undo[n - 1].text[..].same(ed.text.whole()[..])
}

// `u`, or Ctrl-R with `redo`: back to the text one list holds, the text as
// it is now going on the other. False when that list is empty.
pub fn undo(inout ed: Editor, redo: bool) -> bool {
    let kept = if redo { ed.redo.pop() } else { ed.undo.pop() };
    match kept {
        None => {
            ed.say(if redo { "Already at newest change" } else { "Already at oldest change" });
            false
        }
        Some(was) => {
            let now = snapshot(ed);
            if redo { ed.undo.push(now); } else { ed.redo.push(now); }
            ed.text = Text::of(was.text[..]);
            ed.changed = was.changed;
            ed.at.y = was.at.y;
            ed.set_x(was.at.x);
            true
        }
    }
}

// Operator `op` (d, c or y) over what motion `m` moves across, or over `n`
// whole lines when `m` is the operator again (dd, cc, yy).
pub fn operate(inout ed: Editor, op: Tryte, m: Tryte, arg: Tryte, n: Word, given: Word) {
    let start = ed.at;
    let kind = if m == op {
        ed.at.y = (start.y + n - 1).min(ed.text.last());
        Kind::Lines
    } else {
        // cw changes the word, not the blanks after it, as ce does.
        let to_end = op == 'c' && m == 'w' && class(ed.text.at(start)) != Class::Blank;
        ed.oping = true;
        let kind = motion(inout ed, if to_end { 'e' } else { m }, arg, n, given);
        ed.oping = false;
        kind
    };
    let to = replace(inout ed.at, start);
    let a = if to < start { to } else { start };
    let b = if to < start { start } else { to };
    match kind {
        Kind::No => ed.say("Unknown command"),
        Kind::Fail => {}
        Kind::Lines => take_lines(inout ed, op, a.y, b.y),
        Kind::Inclusive => take_piece(inout ed, op, a, Pos { y: b.y, x: b.x + 1 }),
        Kind::Exclusive => {
            // One that ends at a line's start stops at the end of the line
            // before: dw on a line's last word keeps the break.
            let back = b.x == 0 && b.y > a.y;
            take_piece(inout ed, op, a, if back { Pos { y: b.y - 1, x: FAR } } else { b });
        }
    }
    ed.stay_in_line(ed.at.x);
}

// `op` on the lines `first` to `last`.
fn take_lines(inout ed: Editor, op: Tryte, first: Word, last: Word) {
    let end = Pos { y: last, x: ed.text.lines[last].len() };
    ed.yank = ed.text.copy(Pos { y: first, x: 0 }, end);
    ed.yank_lines = true;
    ed.at.y = first;
    if op == 'y' {
        return;
    }
    save(inout ed);
    if op == 'c' || last - first == ed.text.last() {
        // An empty line stays in their place.
        ed.text.cut(Pos { y: first, x: 0 }, end);
    } else {
        ed.text.cut_lines(first, last + 1);
    }
    ed.at.y = first.min(ed.text.last());
    ed.at.x = 0;
    if op == 'c' {
        ed.insert_mode();
    } else {
        ed.to_first_text();
    }
}

// `op` on what is from `a` up to `end`, or up to the end of its line.
fn take_piece(inout ed: Editor, op: Tryte, a: Pos, end: Pos) {
    let b = Pos { y: end.y, x: end.x.min(ed.text.lines[end.y].len()) };
    let some = a < b;
    if some {
        ed.yank = ed.text.copy(a, b);
        ed.yank_lines = false;
    }
    if op == 'c' || (op == 'd' && some) {
        save(inout ed);
        if some {
            ed.text.cut(a, b);
        }
    }
    if op == 'c' {
        ed.insert_mode();
    }
    ed.at.y = a.y;
    ed.set_x(a.x);
}

// `p` (`after`) and `P`: put what was taken last at the cursor.
pub fn put(inout ed: Editor, after: bool) {
    let y = ed.at.y;
    if ed.yank_lines {
        let first = if after { y + 1 } else { y };
        for k in 0..ed.yank.len() {
            ed.text.lines.insert(first + k, Vec::of(ed.yank[k][..]));
        }
        ed.at.y = first;
        ed.to_first_text();
        return;
    }
    let x = if after { ed.at.x + 1 } else { ed.at.x }.min(ed.line().len());
    let rest = ed.text.split(Pos { y: y, x: x });
    ed.text.lines[y].append(ed.yank[0][..]);
    let last = y + ed.yank.len() - 1;
    for k in 1..ed.yank.len() {
        ed.text.lines.insert(y + k, Vec::of(ed.yank[k][..]));
    }
    let end = ed.text.lines[last].len();
    ed.text.lines[last].append(rest[..]);
    ed.set_x(if last == y { end - 1 } else { x });
}

// `J`: the next line onto this one, a blank in place of the break and of the
// blanks around it.
pub fn join(inout ed: Editor) {
    let y = ed.at.y;
    if y == ed.text.last() {
        return;
    }
    let next = ed.text.lines.remove(y + 1);
    let start = next[..].position(fn(t) t != ' ' && t != '\t').unwrap_or(next.len());
    let kept = ed.line().rposition(fn(t) t != ' ').unwrap_or(-1) + 1;
    ed.text.lines[y].truncate(kept);
    if kept > 0 && start < next.len() {
        ed.text.lines[y].push(' ');
    }
    ed.text.lines[y].append(next[start..]);
    ed.set_x(kept);
}
