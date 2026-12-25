// A service file of /etc/svc.d (docs/kernel.md, Services): the `key=value`
// lines sbin/svcd and sbin/svctl both read, and the names a service may
// have. One reader, so that what svcd starts and what svctl reports cannot
// disagree about a file.

use layout::NAME_MAX;
use text;
use text::Span;

// Ticks svcd gives a service to end after SIGTERM before it sends SIGKILL:
// about 3 seconds, the time a daemon needs to close what it has open. Here,
// as svctl waits that and a little more for a stop to show.
pub const GRACE: DWord = 3000000;

// What makes a file no good by what it says, whoever owns it and whatever
// user it names. svcd leaves such a file out, and svctl does not write one.
#[derive(Copy, Clone)]
pub enum Wrong { NoEquals, NoKey, NoProgram, Disabled, Console, LogDisabled }

impl Show for Wrong {
    fn show[W: Writer](self, inout w: W) {
        match self {
            Wrong::NoEquals => w.write("a line with no ="),
            Wrong::NoKey => w.write("a line with no key"),
            Wrong::NoProgram => w.write("svc.cmd names no program"),
            Wrong::Disabled => w.write("svc.disabled is neither 0 nor 1"),
            Wrong::Console => w.write("log.console is neither 0 nor 1"),
            Wrong::LogDisabled => w.write("log.disabled is neither 0 nor 1"),
        }
    }
}

// A `key=value` line, by where the two are in the file's text.
#[derive(Copy, Clone)]
pub struct Pair { pub key: Span, pub value: Span }

// The pair at `line` of `text`: None if it has no =.
fn pair(text: [Tryte], line: Span) -> Option[Pair] {
    let equals = line.start + line.of(text).position(fn(t) t == '=')?;
    Some(Pair {
        key: Span { start: line.start, end: equals },
        value: Span { start: equals + 1, end: line.end },
    })
}

// The next line of `text` from `at` on that says something, and `at` moved
// past it: no empty one, and none that starts with #.
fn next_said(text: [Tryte], inout at: Word) -> Option[Span] {
    while let Some(line) = text::next_line(text, inout at) {
        if line.start < line.end && text[line.start] != '#' {
            return Some(line);
        }
    }
    None
}

// The next pair of `text`, which `check` has passed, from `at` on.
pub fn next(text: [Tryte], inout at: Word) -> Option[Pair] {
    pair(text, next_said(text, inout at)?)
}

// `text` without the lines that say nothing, to keep and to look things up in:
// each look walks all there is, and most of a file is comments. The others are
// as they were, their ends too.
pub fn said(text: [Tryte]) -> Vec[Tryte] {
    let mut out: Vec[Tryte] = Vec::new();
    let mut at = 0;
    while let Some(line) = next_said(text, inout at) {
        out.append(text[line.start..at]);
    }
    out
}

// Whether `text` is a service file: Err with the first thing wrong with it,
// on any line, one a later line of the same key replaces too.
pub fn check(text: [Tryte]) -> Result[(), Wrong] {
    let mut at = 0;
    while let Some(line) = next_said(text, inout at) {
        let p = pair(text, line).ok_or(Wrong::NoEquals)?;
        let key = p.key.of(text);
        let value = p.value.of(text);
        let flag = value.same("0") || value.same("1");
        if key.len() == 0 {
            return Err(Wrong::NoKey);
        }
        if key.same("svc.cmd") && value.all(fn(t) t == ' ') {
            return Err(Wrong::NoProgram);
        }
        if key.same("svc.disabled") && !flag {
            return Err(Wrong::Disabled);
        }
        if key.same("log.console") && !flag {
            return Err(Wrong::Console);
        }
        if key.same("log.disabled") && !flag {
            return Err(Wrong::LogDisabled);
        }
    }
    Ok(())
}

// Whether `key` is the service's own, for its environment, and not svcd's.
pub fn is_own(key: [Tryte]) -> bool {
    key.len() < 4 || !key[..4].same("svc.") && !key[..4].same("log.")
}

// Whether svcd knows `key`, one of its own.
pub fn is_known(key: [Tryte]) -> bool {
    key.same("svc.cmd")
        || key.same("svc.user")
        || key.same("svc.after")
        || key.same("svc.disabled")
        || key.same("log.size")
        || key.same("log.keep")
        || key.same("log.age")
        || key.same("log.console")
        || key.same("log.disabled")
}

// The value `text` gives `key`: the last, as in a shell. A line that has no =
// has none.
pub fn value(text: [Tryte], key: [Tryte]) -> Option[Span] {
    let mut last: Option[Span] = None;
    let mut at = 0;
    while let Some(line) = next_said(text, inout at) {
        if let Some(p) = pair(text, line) {
            if p.key.of(text).same(key) {
                last = Some(p.value);
            }
        }
    }
    last
}

// Whether `text` has 1 for `key`.
pub fn is_set(text: [Tryte], key: [Tryte]) -> bool {
    value(text, key).is_some_and(fn(v) v.of(text).same("1"))
}

// The user service `name` is to run as: _NAME unless its file says.
pub fn user(text: [Tryte], name: [Tryte]) -> Vec[Tryte] {
    if let Some(v) = value(text, "svc.user") {
        return Vec::of(v.of(text));
    }
    let mut user = Vec::of("_");
    user.append(name);
    user
}

// `text` with `key=to` in place of the first line of that key and no later
// one, or at its end if there is none; or, not `there`, with no line of that
// key. Every other line is kept to the tryte: a return, a comment, a missing
// last newline, though one is added before what goes at the end. `key` has no
// = and does not start with #, and neither has a newline: the caller sees to
// that.
pub fn change(text: [Tryte], key: [Tryte], to: [Tryte], there: bool) -> Vec[Tryte] {
    let mut out: Vec[Tryte] = Vec::new();
    let mut left = there;
    let mut at = 0;
    loop {
        let start = at;
        let line = match text::next_line(text, inout at) {
            Some(line) => line,
            None => break,
        };
        if !pair(text, line).is_some_and(fn(p) p.key.of(text).same(key)) {
            out.append(text[start..at]);
        } else if left {
            add(inout out, key, to);
            left = false;
        }
    }
    if left {
        if out.last().is_some_and(fn(t) t != '\n') {
            out.push('\n');
        }
        add(inout out, key, to);
    }
    out
}

fn add(inout out: Vec[Tryte], key: [Tryte], to: [Tryte]) {
    out.append(key);
    out.push('=');
    out.append(to);
    out.push('\n');
}

// Whether `name` can be a service's file name: 1 to NAME_MAX characters, no
// `/`, 0, newline or space, as a status line of svcd's is words, and no `.`
// first, which keeps out `.`, `..` and the file svctl is still writing.
pub fn valid_name(name: [Tryte]) -> bool {
    name.len() > 0
        && name.len() <= NAME_MAX
        && name[0] != '.'
        && !name.any(fn(t) t == '/' || t as Word == 0 || t == '\n' || t == ' ')
}
