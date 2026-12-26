// Tests of lines.tst: apart from it, as what they share would be code of the
// program.

use lines::LINE_MAX;
use lines::Piece;
use lines::Splitter;
use room;

const RETURN: Tryte = 13;

// The lines `text` makes, written `step` trytes at a time, then what closing
// gives: each with a newline after, and + before one that continues.
fn lines(text: [Tryte], step: Word) -> Vec[Tryte] {
    let mut got: Vec[Tryte] = Vec::new();
    let mut s = Splitter::new();
    let mut at = 0;
    while at < text.len() {
        s.push(text[at..(at + step).min(text.len())], fn(p) add(inout got, p));
        at += step;
    }
    s.push("", fn(p) add(inout got, p));
    s.finish(fn(p) add(inout got, p));
    got
}

fn add(inout got: Vec[Tryte], p: Piece) {
    assert(!p.lost);
    if p.continues { got.push('+'); }
    got.append(p.text);
    got.push('\n');
}

// `text` with a return for each ~, which Tryst has no escape for.
fn returns(text: [Tryte]) -> Vec[Tryte] {
    let mut v = Vec::of(text);
    for inout t in v[..] { if t == '~' { t = RETURN; } }
    v
}

#[test]
fn lines_join_across_writes_and_split_within_one() {
    assert(lines("", 1)[..].same(""));
    for step in [1, 2, 3, 5, 100][..] {
        assert(lines("one\n", step)[..].same("one\n"));
        assert(lines("one\ntwo\n\nthree\n", step)[..].same("one\ntwo\n\nthree\n"));
        assert(lines("no newline", step)[..].same("no newline\n"));
    }
}

#[test]
fn a_return_goes_only_before_a_newline() {
    for step in [1, 2, 3, 100][..] {
        let got = lines(returns("a~\nb~\nc~d\n~\ne~~\nend~")[..], step);
        assert(got[..].same(returns("a\nb\nc~d\n\ne~\nend~\n")[..]));
    }
}

#[test]
fn a_long_line_is_cut_however_it_is_written() {
    for len in [LINE_MAX - 1, LINE_MAX, LINE_MAX + 1, 2 * LINE_MAX, 2 * LINE_MAX + 1][..] {
        let mut text: Vec[Tryte] = Vec::new();
        let mut want: Vec[Tryte] = Vec::new();
        for i in 0..len {
            if i > 0 && i % LINE_MAX == 0 { want.append("\n+"); }
            let t = 'a' + (i % 26) as Tryte;
            text.push(t);
            want.push(t);
        }
        want.push('\n');
        for end in 0..3 {
            text.truncate(len);
            if end == 2 { text.push(RETURN); }
            if end > 0 { text.push('\n'); }
            for step in [7, 729, LINE_MAX, LINE_MAX + 1, 3 * LINE_MAX][..] {
                assert(lines(text[..], step)[..].same(want[..]));
            }
        }
    }
}

#[test]
fn a_return_at_the_limit_that_ends_nothing_is_kept() {
    let mut full: Vec[Tryte] = Vec::new();
    for _ in 0..LINE_MAX { full.push('x'); }
    for step in [1, LINE_MAX, 3 * LINE_MAX][..] {
        for end in 0..2 {
            let mut text = Vec::of(full[..]);
            if end == 0 { text.append(returns("~y\n")[..]); } else { text.append(returns("~")[..]); }
            let mut want = Vec::of(full[..]);
            if end == 0 { want.append(returns("\n+~y\n")[..]); } else { want.append(returns("\n+~\n")[..]); }
            assert(lines(text[..], step)[..].same(want[..]));
        }
    }
}

#[test]
fn the_line_after_a_cut_one_is_no_continuation() {
    let mut text: Vec[Tryte] = Vec::new();
    for _ in 0..LINE_MAX + 1 { text.push('x'); }
    text.append("\nnext\n");
    let got = lines(text[..], 729);
    assert(got[LINE_MAX..].same("\n+x\nnext\n"));
}

#[test]
fn a_line_there_is_no_memory_for_is_said_to_be_lost() {
    // Take all there is but less than SPARE.
    let mut held: Vec[Vec[Tryte]] = Vec::new();
    assert(held.try_reserve(300));
    let mut size = 10000000;
    while size >= room::SPARE {
        let mut v: Vec[Tryte] = Vec::new();
        if v.try_reserve(size) { held.push(v); } else { size /= 2; }
    }
    let mut s = Splitter::new();
    let mut lost = 0;
    let mut whole = 0;
    let mut out = fn(p: Piece) { if p.lost { lost += 1; } else { whole += 1; } };
    s.push("no room", inout out);
    s.push(" for this\nnor this\n", inout out);
    s.push("or that", inout out);
    s.finish(inout out);
    s.finish(inout out);
    held.truncate(0);
    s.push("now\n", inout out);
    assert_eq(lost, 3);
    assert_eq(whole, 1);
}
