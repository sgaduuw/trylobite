// Pattern lists as OpenSSH's files have them (ssh_config(5), PATTERNS),
// commas between them: known_hosts' host names and a from in
// authorized_keys.

use trystd::pattern;

// Whether `list` takes in what `matches` says each of its patterns matches:
// one of them must, and none that has a ! before it.
pub fn takes[F: Fn([Tryte]) -> Result[bool, String]](
    list: [Tryte],
    matches: F,
) -> Result[bool, String] {
    let mut found = false;
    let mut kept_out = false;
    let mut at = 0;
    while at <= list.len() {
        let end = at + list[at..].position(fn(t) t == ',').unwrap_or(list.len() - at);
        let not = at < end && list[at] == '!';
        if matches(list[if not { at + 1 } else { at }..end])? {
            found = true;
            kept_out = kept_out || not;
        }
        at = end + 1;
    }
    Ok(found && !kept_out)
}

// Whether `name` is as `pat` has it: * for any characters, ? for one, and
// any other itself.
pub fn is_like(pat: [Tryte], name: [Tryte]) -> bool {
    let mut plain: Vec[bool] = Vec::new();
    for t in pat {
        plain.push(t != '*' && t != '?');
    }
    pattern::matches(pat, plain[..], name)
}

// `s` with A to Z in lower case.
pub fn lower(s: [Tryte]) -> Vec[Tryte] {
    let mut out = Vec::of(s);
    for inout t in out[..] {
        if t >= 'A' && t <= 'Z' {
            t += 32;
        }
    }
    out
}
