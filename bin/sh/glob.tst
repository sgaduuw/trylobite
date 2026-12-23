// Patterns for file names (trystd::pattern).
//
// For file names the pattern is split at its slashes, and each part
// that is a pattern is matched against the names in the directory the
// parts before it reached; a name starting with a dot only matches a
// part that starts with one. The paths found come in order.

use lex::at;
use trystd::fs;
use trystd::fs::Dir;
use trystd::pattern::is_pattern;
use trystd::pattern::matches;

// The paths pattern `pat` matches, in order; none if it matches none.
pub fn expand(pat: [Tryte], quoted: [bool]) -> Vec[Vec[Tryte]] {
    let mut start = if at(pat, 0) == '/' { 1 } else { 0 };
    let mut found: Vec[Vec[Tryte]] = Vec::new();
    found.push(Vec::of(pat[..start]));
    loop {
        let end = start + pat[start..].position(fn(c) c == '/').unwrap_or(pat.len() - start);
        let last = end == pat.len();
        let mut next: Vec[Vec[Tryte]] = Vec::new();
        for base in found[..] {
            part(base[..], pat[start..end], quoted[start..end], last, inout next);
        }
        if last {
            return next;
        }
        for inout path in next[..] {
            path.push('/');
        }
        found = next;
        start = end + 1;
    }
}

// Add to `out` each path that part `pat` of a pattern makes of `base`, the
// path before it: any there is if it is the `last` part, else a directory.
fn part(base: [Tryte], pat: [Tryte], quoted: [bool], last: bool, inout out: Vec[Vec[Tryte]]) {
    if pat.len() == 0 {
        out.push(Vec::of(base)); // a doubled or trailing slash
        return;
    }
    if !is_pattern(pat, quoted) {
        add(base, pat, last, inout out);
        return;
    }
    let mut dir = match Dir::open(if base.len() == 0 { "." } else { base }) {
        Ok(d) => d,
        Err(_) => return,
    };
    let mut names: Vec[Vec[Tryte]] = Vec::new();
    let mut name = String::new();
    while dir.next(inout name).unwrap_or(false) {
        // One that starts with a dot is hidden, unless asked for.
        if (name[0] != '.' || pat[0] == '.') && matches(pat, quoted, name[..]) {
            names.push(Vec::of(name[..]));
        }
    }
    names[..].sort_by(fn(a, b) compare_text(a[..], b[..]));
    for n in names[..] {
        add(base, n[..], last, inout out);
    }
}

fn add(base: [Tryte], name: [Tryte], last: bool, inout out: Vec[Vec[Tryte]]) {
    let mut path = Vec::of(base);
    path.append(name);
    if last || fs::is_dir(path[..]) {
        out.push(path);
    }
}
