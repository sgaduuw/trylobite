// Tests of rules.tst, apart from it as lines_tests.tst is, and of what
// trystd::log says a log may be called.

use rules::Rules;
use rules::asked;
use rules::read_defaults;
use rules::standard;
use trystd::log;

fn is(r: Rules, size: Word, keep: Word, age: Word, console: bool) -> bool {
    r.size == size && r.keep == keep && r.age == age && r.console == console
}

// What `asked` makes of `words`, and that it says `bad` is out of range.
fn set(words: [Word; 4], defaults: Rules, bad: [Tryte]) -> Rules {
    let mut said: Vec[Tryte] = Vec::new();
    let r = asked(words, defaults, fn(key) { said.append(key); said.push(' '); });
    assert(said[..].same(bad));
    r
}

#[test]
fn what_a_program_asks_for() {
    assert(is(set([-1, -1, -1, -1], standard(), ""), 64, 4, 0, false));
    assert(is(set([1, 1, 0, 0], standard(), ""), 1, 1, 0, false));
    assert(is(set([65536, 243, 3650, 1], standard(), ""), 65536, 243, 3650, true));
    // No age limit, over a default that has one.
    let aged = Rules { size: 9, keep: 8, age: 30, console: true };
    assert(is(set([-1, -1, 0, -1], aged, ""), 9, 8, 0, true));
    assert(is(set([-1, -1, -1, 0], aged, ""), 9, 8, 30, false));
}

#[test]
fn past_a_range_is_said_and_the_default() {
    let d = Rules { size: 9, keep: 8, age: 30, console: false };
    assert(is(set([0, 0, -2, 2], d, "size keep age console "), 9, 8, 30, false));
    assert(is(set([65537, 244, 3651, 0], d, "size keep age "), 9, 8, 30, false));
}

// What /etc/logd gives with `conf` in it, and that `bad` is what it says.
fn read(conf: [Tryte], bad: [Tryte]) -> Rules {
    let mut said: Vec[Tryte] = Vec::new();
    let r = read_defaults(conf, fn(line) { said.append(line); said.push('\n'); });
    assert(said[..].same(bad));
    r
}

#[test]
fn etc_logd() {
    assert(is(read("", ""), 64, 4, 0, false));
    assert(is(read("# a comment\n\nsize=100\nkeep=2\nage=7\nsize=200\n", ""), 200, 2, 7, false));
    let bad = "size\nsize=\nsize=0\nkeep=244\nage=-1\nage= 3\ncolour=red\nconsole=1\nkeep=99999999999999999999\n";
    assert(is(read(bad, bad), 64, 4, 0, false));
}

#[test]
fn a_name_is_a_directory_of_var_log() {
    let mut long: Vec[Tryte] = Vec::new();
    for _ in 0..32 { long.push('x'); }
    assert(log::valid_name("httpd"));
    assert(log::valid_name("a"));
    assert(log::valid_name("0"));
    assert(log::valid_name("my_log-2"));
    assert(log::valid_name(long[..]));
    long.push('x');
    assert(!log::valid_name(long[..]));
    assert(!log::valid_name(""));
    assert(!log::valid_name("."));
    assert(!log::valid_name(".."));
    assert(!log::valid_name("a/b"));
    assert(!log::valid_name("A"));
    assert(!log::valid_name("a b"));
    assert(!log::valid_name("a\n"));
    assert(!log::valid_name("é"));
    let nul: [Tryte; 2] = ['a', 0];
    assert(!log::valid_name(nul[..]));
}
