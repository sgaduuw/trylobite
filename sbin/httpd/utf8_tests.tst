// Tests of utf8.tst.

use utf8::is_utf8;

#[test]
fn text_is() {
    assert(is_utf8(""));
    assert(is_utf8("GET / HTTP/1.1"));
    assert(is_utf8([0 as Tryte, 127, 0xC2, 0x80, 0xDF, 0xBF][..]));
    // The ends of each range: U+0800, U+D7FF, U+E000, U+FFFF.
    assert(is_utf8([0xE0 as Tryte, 0xA0, 0x80, 0xED, 0x9F, 0xBF, 0xEE, 0x80, 0x80, 0xEF, 0xBF, 0xBF][..]));
    // U+10000 and U+10FFFF.
    assert(is_utf8([0xF0 as Tryte, 0x90, 0x80, 0x80, 0xF4, 0x8F, 0xBF, 0xBF][..]));
}

#[test]
fn other_octets_are_not() {
    // One that only follows, longer forms than need be, and ones no character
    // starts with.
    for t in [0x80, 0xBF, 0xC0, 0xC1, 0xF5, 0xFF, -1][..] {
        assert(!is_utf8([t as Tryte, 0x80, 0x80, 0x80][..]));
    }
    assert(!is_utf8([0xE0 as Tryte, 0x9F, 0xBF][..]));
    assert(!is_utf8([0xF0 as Tryte, 0x8F, 0xBF, 0xBF][..]));
    assert(!is_utf8([0xED as Tryte, 0xA0, 0x80][..])); // half of a pair
    assert(!is_utf8([0xF4 as Tryte, 0x90, 0x80, 0x80][..])); // past U+10FFFF
    // Cut short, or followed by what does not follow.
    assert(!is_utf8([0xC3 as Tryte][..]));
    assert(!is_utf8([0xE2 as Tryte, 0x82][..]));
    assert(!is_utf8([0xC3 as Tryte, 'x'][..]));
    assert(!is_utf8([0xE2 as Tryte, 0x82, 'x'][..]));
    assert(!is_utf8([0xF0 as Tryte, 0x90, 0x80, 0xC0][..]));
}
