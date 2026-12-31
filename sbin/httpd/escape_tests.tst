// Tests of escape.tst.

use escape;

fn quoted(s: [Tryte]) -> String {
    let mut line = String::new();
    escape::quoted_or_dash(inout line, s);
    line
}

fn unquoted(s: [Tryte]) -> String {
    let mut line = String::new();
    escape::unquoted_or_dash(inout line, s);
    line
}

#[test]
fn a_client_cannot_end_a_line_or_its_quotes() {
    assert(quoted("GET / HTTP/1.0")[..].same("GET / HTTP/1.0"));
    assert(quoted("a\"b\\c\nd")[..].same("a\\x22b\\x5cc\\x0ad"));
    assert(quoted([0 as Tryte, 31, 127, 255][..])[..].same("\\x00\\x1f\\x7f\\xff"));
    assert(quoted("")[..].same("-"));
}

#[test]
fn outside_quotes_spaces_go_too() {
    assert(unquoted("a, b")[..].same("a,\\x20b"));
    assert(unquoted("  x\t")[..].same("\\x20\\x20x\\x09"));
    assert(unquoted(" ")[..].same("\\x20"));
    assert(unquoted("")[..].same("-"));
}
