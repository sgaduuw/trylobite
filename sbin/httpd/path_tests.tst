// Tests of path.tst.

use path;

fn cleans(sent: [Tryte], names: [Tryte]) -> bool {
    path::clean(sent).is_some_and(fn(made) made[..].same(names))
}

fn encoded(names: [Tryte]) -> String {
    let mut out = String::new();
    path::encode(inout out, names);
    out
}

#[test]
fn names_come_out_decoded() {
    assert(cleans("/a/b.html", "/a/b.html"));
    assert(cleans("/", ""));
    assert(cleans("", ""));
    assert(cleans("/a/./b/../c", "/a/c"));
    assert(cleans("//a///b/", "/a/b"));
    assert(cleans("/a/..", ""));
    let mut want = Vec::of("/a b/");
    want.append([0xC3 as Tryte, 0xA9, 0xC3, 0xA9][..]);
    assert(cleans("/a%20b/%C3%A9%c3%a9", want[..]));
}

#[test]
fn none_climbs_out_of_the_root() {
    assert(path::clean("/..").is_none());
    assert(path::clean("/a/../..").is_none());
    assert(path::clean("/a/../../b").is_none());
    assert(path::clean("/%2e%2e").is_none());
    assert(path::clean("/%2E%2e/x").is_none());
    assert(path::clean("/a/%2e%2e/%2e%2e").is_none());
}

#[test]
fn bad_octets_are_refused() {
    assert(path::clean("/a%2fb").is_none());
    assert(path::clean("/a%2F..").is_none());
    assert(path::clean("/%00").is_none());
    assert(path::clean("/a%5cb").is_none());
    assert(path::clean("/a\\b").is_none());
    assert(path::clean("/%").is_none());
    assert(path::clean("/%g0").is_none());
    assert(path::clean("/%0g").is_none());
    assert(path::clean("/%4").is_none());
    assert(path::clean("/%4/1").is_none()); // its digits are its name's
    assert(path::clean("/%ff").is_none());
    assert(path::clean("/%c3/%a9").is_none());
}

#[test]
fn a_long_path() {
    let mut long: Vec[Tryte] = Vec::new();
    for _ in 0..2000 {
        long.append("/a");
    }
    assert(cleans(long[..], long[..]));
}

#[test]
fn encodes() {
    assert(encoded("/x/y-._~!$&'()*+,;=:@Z9")[..].same("/x/y-._~!$&'()*+,;=:@Z9"));
    assert(encoded("/a b?#%\"")[..].same("/a%20b%3F%23%25%22"));
    assert(encoded(['/' as Tryte, 0xC3, 0xA9][..])[..].same("/%C3%A9"));
    let mut query = String::new();
    path::encode_query(inout query, ['a' as Tryte, '=', '1', '&', 'b', '=', 127, 'x', ' ', '"'][..]);
    assert(query[..].same("a=1&b=%7Fx%20\""));
}

// Piece `i` of ten that a path may be put together from to climb out.
fn piece(inout p: Vec[Tryte], i: Word) {
    p.push('/');
    match i {
        0 => {}
        1 => p.append("."),
        2 => p.append(".."),
        3 => p.append("%2e"),
        4 => p.append("%2e%2e"),
        5 => p.append("%2f"),
        6 => p.append("a"),
        7 => p.append("%00"),
        8 => p.append("%5c"),
        _ => p.append("%2E."),
    }
}

#[test]
fn whatever_it_is_made_of_a_path_stays_below_the_root() {
    let mut cleaned = 0;
    for n in 0..1000 {
        let mut p: Vec[Tryte] = Vec::new();
        piece(inout p, n / 100);
        piece(inout p, n / 10 % 10);
        piece(inout p, n % 10);
        if let Some(names) = path::clean(p[..]) {
            cleaned += 1;
            // Of these pieces only `a` can be left.
            let count = names.len() / 2;
            assert(count <= 3);
            for i in 0..count {
                assert(names[2 * i..2 * i + 2].same("/a"));
            }
            assert_eq(names.len(), 2 * count);
        }
    }
    // Three pieces are refused anywhere, and three climb: of the 7 x 7 x 7
    // others, those that never have more climbs than names before them.
    assert_eq(cleaned, 97);
}
