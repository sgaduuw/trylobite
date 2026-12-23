// Patterns, as a Unix shell has them for file names and case: * any
// characters, ? one, [abc] one of those, [a-z] one in that range, [!x]
// one not in it; a quoted character only itself.
//
// For file names the pattern is split at its slashes, and each part
// that is a pattern is matched against the names in the directory the
// parts before it reached; a name starting with a dot only matches a
// part that starts with one. The paths found come in order.

use lex::at;
use trystd::fs;
use trystd::fs::Dir;

// Whether `name` matches the pattern `pat`, `quoted` saying which of its
// characters are themselves.
pub fn matches(pat: [Tryte], quoted: [bool], name: [Tryte]) -> bool {
    let mut p = 0;
    let mut n = 0;
    // Where to go back to when what follows a * fails: the pattern after
    // it, and where in the name it took up from.
    let mut star: Option[(Word, Word)] = None;
    while p < pat.len() || n < name.len() {
        if p < pat.len() && pat[p] == '*' && !quoted[p] {
            p += 1;
            star = Some((p, n));
            continue;
        }
        let next = if n < name.len() { one(pat, quoted, p, name[n]) } else { None };
        match next {
            Some(after) => {
                p = after;
                n += 1;
            }
            // A mismatch: let the last * take one more character.
            None => match star {
                Some((after, from_n)) => {
                    if from_n >= name.len() {
                        return false;
                    }
                    p = after;
                    n = from_n + 1;
                    star = Some((after, n));
                }
                None => return false,
            },
        }
    }
    true
}

// What stands at pat[p], other than a *, tried on `c`: where the pattern
// goes on if it matches.
fn one(pat: [Tryte], quoted: [bool], p: Word, c: Tryte) -> Option[Word] {
    if p == pat.len() {
        return None;
    }
    if !quoted[p] && pat[p] == '?' {
        return Some(p + 1);
    }
    if !quoted[p] && pat[p] == '[' {
        if let Some((hit, after)) = class(pat, quoted, p, c) {
            return if hit { Some(after) } else { None };
        }
        // No closing ]: an ordinary [.
    }
    if pat[p] == c { Some(p + 1) } else { None }
}

// The bracket expression at pat[open]: whether `c` is in it, and where the
// pattern goes on after it; None if it has no closing ].
fn class(pat: [Tryte], quoted: [bool], open: Word, c: Tryte) -> Option[(bool, Word)] {
    let mut i = open + 1;
    let negate = (at(pat, i) == '!' || at(pat, i) == '^') && !quoted[i];
    if negate {
        i += 1;
    }
    let first = i; // a ] here is one of the set
    let mut hit = false;
    while i < pat.len() {
        if pat[i] == ']' && !quoted[i] && i != first {
            return Some((hit != negate, i + 1));
        }
        if at(pat, i + 1) == '-' && i + 2 < pat.len() && pat[i + 2] != ']' {
            hit = hit || (pat[i] <= c && c <= pat[i + 2]);
            i += 3;
        } else {
            hit = hit || pat[i] == c;
            i += 1;
        }
    }
    None
}

// Whether `pat` is a pattern: an unquoted * or ?, or an unquoted [ that
// starts a bracket expression. A [ with no closing ] only matches
// itself (POSIX), so `[ -e f ]` and `a[b` read no directory (#206);
// `class` decides, so this and `matches` cannot disagree.
pub fn is_pattern(pat: [Tryte], quoted: [bool]) -> bool {
    for i in 0..pat.len() {
        if !quoted[i] {
            let special = match pat[i] {
                '*' | '?' => true,
                '[' => class(pat, quoted, i, 0).is_some(),
                _ => false,
            };
            if special {
                return true;
            }
        }
    }
    false
}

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
