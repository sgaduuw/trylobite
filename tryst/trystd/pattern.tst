// Patterns, as a Unix shell has them for file names and case: * any
// characters, ? one, [abc] one of those, [a-z] one in that range, [!x]
// one not in it; a quoted character only itself.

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
    let negate = i < pat.len() && (pat[i] == '!' || pat[i] == '^') && !quoted[i];
    if negate {
        i += 1;
    }
    let first = i; // a ] here is one of the set
    let mut hit = false;
    while i < pat.len() {
        if pat[i] == ']' && !quoted[i] && i != first {
            return Some((hit != negate, i + 1));
        }
        if i + 2 < pat.len() && pat[i + 1] == '-' && pat[i + 2] != ']' {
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
