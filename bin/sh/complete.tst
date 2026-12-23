// Tab: completing the word before the cursor.
//
// The first word of a command (at the start or after |) names a built-in,
// a program of the image or one in $PATH's directories; any other word, or
// one with a slash, a path, whose directory is read for the names that
// start with what follows its last slash. One name: the rest of it is
// typed, then a space, or a slash after a directory. Several: as much as
// they share; when that adds nothing, a bell, and a second Tab lists them
// in columns across the console's width and prints the line again. Names
// starting with a dot are left out unless the word starts so too.

use builtins::any_name;
use edit::Editor;
use jobs::starts_with;
use programs::dir_end;
use trystd::fs;
use trystd::fs::Dir;
use trystd::io;
use trystd::io::STDOUT;
use vars::default_path;
use vars::Vars;

const BEL: Tryte = 7;
// Columns the list fills when the console does not know its width.
const COLS: Word = 80;

// Complete the word before the cursor; `again` for a Tab after one that
// found several names.
pub fn complete(inout ed: Editor, vars: Vars, again: bool) {
    let mut start = ed.cur;
    while start > 0 && !ends_word(ed.line[start - 1]) {
        start -= 1;
    }
    let mut before = start;
    while before > 0 && ed.line[before - 1] == ' ' {
        before -= 1;
    }
    let word = Vec::of(ed.line[start..ed.cur]);
    // Where what is completed starts, past the word's last slash.
    let slash = word[..].rposition(fn(c) c == '/');
    let at = match slash {
        Some(k) => k + 1,
        None => 0,
    };
    let dir = word[..at];
    let typed = word[at..];
    let command = slash.is_none() && (before == 0 || ed.line[before - 1] == '|');
    let mut found: Vec[Vec[Tryte]] = Vec::new();
    if command {
        commands(vars, typed, inout found);
    } else {
        // As typed, but for its last slash, or . if nothing was.
        let n = if at > 1 { at - 1 } else { at };
        names_in(if n == 0 { "." } else { word[..n] }, typed, inout found);
    }
    if found.is_empty() {
        ed.out.put(BEL);
        return;
    }
    let shared = shared_by(found[..]);
    for c in found[0][typed.len()..shared] {
        if !ed.insert(c) {
            return; // the line is full
        }
    }
    if found.len() == 1 {
        ed.insert(if !command && is_dir(dir, found[0][..]) { '/' } else { ' ' });
        return;
    }
    if shared > typed.len() {
        return; // it went further: that will do
    }
    ed.tabbed = true;
    if !again {
        ed.out.put(BEL);
        return;
    }
    list(inout ed, dir, found[..], command);
    ed.redraw();
}

fn ends_word(c: Tryte) -> bool { c == ' ' || c == '|' || c == '<' || c == '>' }

// Print the names found in columns, each as wide as the longest, room for
// a directory's slash, and two spaces; as many as the console is wide.
fn list(inout ed: Editor, dir: [Tryte], found: [Vec[Tryte]], command: bool) {
    let mut width = 0;
    for name in found {
        width = width.max(name.len());
    }
    width += if command { 2 } else { 3 };
    let wide = match io::terminal_size(STDOUT) {
        Some((_, columns)) => columns,
        None => COLS,
    };
    let cols = (wide / width).max(1);
    ed.out.put('\n');
    let mut pad = 0; // spaces owed before the next name
    for k in 0..found.len() {
        let name = found[k][..];
        ed.repeat(pad, ' ');
        ed.out.str(name);
        pad = width - name.len();
        if !command && is_dir(dir, name) {
            ed.out.put('/');
            pad -= 1;
        }
        if (k + 1) % cols == 0 || k + 1 == found.len() {
            ed.out.put('\n'); // the row is full, or the last
            pad = 0;
        }
    }
}

// Add each command that starts with `typed`: the built-ins, the image's
// program and the files of $PATH's directories.
fn commands(vars: Vars, typed: [Tryte], inout found: Vec[Vec[Tryte]]) {
    any_name(fn(name) {
        add(name, typed, inout found);
        false
    });
    add("pingpong", typed, inout found);
    let path = vars.environ.get("PATH").unwrap_or(default_path());
    let mut at = 0;
    while at <= path.len() {
        let end = dir_end(path[..], at);
        names_in(if end == at { "." } else { path[at..end] }, typed, inout found);
        at = end + 1;
    }
}

// Add each name in directory `dir` that starts with `typed`.
fn names_in(dir: [Tryte], typed: [Tryte], inout found: Vec[Vec[Tryte]]) {
    let mut entries = match Dir::open(dir) {
        Ok(entries) => entries,
        Err(_) => return, // nothing there: no names
    };
    let mut name = String::new();
    while entries.next(inout name).unwrap_or(false) {
        if name[0] != '.' || typed.len() > 0 {
            add(name[..], typed, inout found);
        }
    }
}

fn add(name: [Tryte], typed: [Tryte], inout found: Vec[Vec[Tryte]]) {
    if starts_with(name, typed) {
        found.push(Vec::of(name));
    }
}

// How much of their start all the names share.
fn shared_by(found: [Vec[Tryte]]) -> Word {
    let mut n = found[0].len();
    for name in found {
        let mut k = 0;
        while k < n && k < name.len() && name[k] == found[0][k] {
            k += 1;
        }
        n = k;
    }
    n
}

// Whether `name`, in the word's directory, is a directory.
fn is_dir(dir: [Tryte], name: [Tryte]) -> bool {
    let mut path = Vec::of(dir);
    path.append(name);
    fs::is_dir(path[..])
}
