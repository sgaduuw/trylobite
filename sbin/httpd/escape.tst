// What a client sent, put in a log line so that it can end neither the line
// nor its quotes.

use ascii;

// Add `s`: printable ASCII as it is, but for `"` and `\`, and any other octet
// as \xHH. What is no octet is no client's, but the text of a wwwroot, and
// goes in as it is.
pub fn quoted(inout line: String, s: [Tryte]) {
    let mut start = 0;
    for i in 0..s.len() {
        let t = s[i];
        if (t < ' ' || t > '~' || t == '"' || t == '\\') && t >= 0 && t as Word < 256 {
            line.append(s[start..i]);
            line.append("\\x");
            ascii::hex(inout line, t, 'a');
            start = i + 1;
        }
    }
    line.append(s[start..]);
}

// The same, or `-` for nothing.
pub fn quoted_or_dash(inout line: String, s: [Tryte]) {
    quoted(inout line, s);
    if s.len() == 0 {
        line.append("-");
    }
}

// The same for what stands outside quotes: its spaces as \x20 too, so that who
// reads up to the next space has all of it.
pub fn unquoted_or_dash(inout line: String, s: [Tryte]) {
    let mut start = 0;
    while let Some(n) = s[start..].position(fn(t) t == ' ') {
        quoted(inout line, s[start..start + n]);
        line.append("\\x20");
        start += n + 1;
    }
    quoted(inout line, s[start..]);
    if s.len() == 0 {
        line.append("-");
    }
}
