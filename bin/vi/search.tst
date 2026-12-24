// Searches: `/`, `?`, `n` and `N`. A pattern is plain text, but a `^` at its
// start ties it to a line's start and a `$` at its end to the line's end.

use editor::Editor;
use editor::FAR;
use text::Pos;

// Where the pattern matches line `y`: the first place from `start` on, or
// with `back` the last, before `to` both ways.
fn match_in(ed: Editor, y: Word, start: Word, to: Word, back: bool) -> Option[Word] {
    let line = ed.text.lines[y][..];
    let pat = ed.pattern[..];
    let at_start = pat[0] == '^';
    let first = if at_start { 1 } else { 0 };
    let at_end = pat.len() > first && pat[pat.len() - 1] == '$';
    let n = pat.len() - first - if at_end { 1 } else { 0 };
    let mut lo = start;
    let mut hi = to.min(line.len() - n + 1);
    if at_start {
        hi = hi.min(1);
    }
    if at_end {
        lo = lo.max(line.len() - n);
    }
    while lo < hi {
        let x = if back { hi - 1 } else { lo };
        if (n == 0 || line[x] == pat[first]) && line[x..x + n].same(pat[first..first + n]) {
            return Some(x);
        }
        if back { hi -= 1; } else { lo += 1; }
    }
    None
}

// To the next match of the last search, forward or `back`, round the end of
// the text.
pub fn search(inout ed: Editor, back: bool) -> bool {
    if ed.pattern.is_empty() {
        ed.say("No previous regular expression");
        return false;
    }
    let n = ed.text.lines.len();
    let was = ed.at;
    let step = if back { n - 1 } else { 1 };
    let mut y = was.y;
    // The cursor's line comes twice: from the cursor on, and in the end the
    // part before it.
    for k in 0..n + 1 {
        let mut start = 0;
        let mut to = FAR;
        if k == 0 {
            if back { to = was.x; } else { start = was.x + 1; }
        } else if k == n {
            if back { start = was.x; } else { to = was.x + 1; }
        }
        if let Some(x) = match_in(ed, y, start, to, back) {
            let round = k == n || if back { y > was.y } else { y < was.y };
            if round {
                ed.say(if back {
                    "search hit TOP, continuing at BOTTOM"
                } else {
                    "search hit BOTTOM, continuing at TOP"
                });
            }
            ed.at = Pos { y: y, x: x };
            ed.set_x(x);
            return true;
        }
        y = (y + step) % n;
    }
    ed.say("Pattern not found: ");
    ed.msg.append(ed.pattern[..]);
    false
}
