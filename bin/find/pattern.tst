// The shell's patterns, for -name.

// Whether `name` matches the pattern `pat`.
pub fn matches(pat: [Tryte], name: [Tryte]) -> bool {
    let mut p = 0;
    let mut n = 0;
    // Where to go back to when what follows a `*` fails: the pattern after
    // it, and the name one further on than last time.
    let mut star: Option[(Word, Word)] = None;
    while n < name.len() {
        if p < pat.len() && pat[p] == '*' {
            p += 1;
            star = Some((p, n));
            continue;
        }
        match one(pat, p, name[n]) {
            Some(next) => {
                p = next;
                n += 1;
            }
            None => match star {
                Some((after, at)) => {
                    p = after;
                    n = at + 1;
                    star = Some((after, n));
                }
                None => return false,
            },
        }
    }
    pat[p..].all(fn(t) t == '*')
}

// What stands at pat[at], other than a `*`, tried on `c`: where the
// pattern goes on if it matches.
fn one(pat: [Tryte], at: Word, c: Tryte) -> Option[Word] {
    if at == pat.len() {
        return None;
    }
    match pat[at] {
        '?' => Some(at + 1),
        '[' => set(pat, at, c),
        t => if t == c { Some(at + 1) } else { None },
    }
}

// The same for the set `[...]` at pat[at]. A `[` with no `]` is itself.
fn set(pat: [Tryte], at: Word, c: Tryte) -> Option[Word] {
    let mut i = at + 1;
    let negate = i < pat.len() && (pat[i] == '!' || pat[i] == '^');
    if negate {
        i += 1;
    }
    let first = i; // a `]` here is one of the set
    let mut found = false;
    while i < pat.len() && (pat[i] != ']' || i == first) {
        if i + 2 < pat.len() && pat[i + 1] == '-' && pat[i + 2] != ']' {
            found = found || (pat[i] <= c && c <= pat[i + 2]);
            i += 3;
        } else {
            found = found || pat[i] == c;
            i += 1;
        }
    }
    if i >= pat.len() {
        return if c == '[' { Some(at + 1) } else { None };
    }
    if found != negate { Some(i + 1) } else { None }
}
