// Tests of rotate.tst, apart from it as lines_tests.tst is.

use rotate::DAY;
use rotate::due;
use rotate::expired;
use rotate::first_free;
use rotate::number_of;

#[test]
fn numbers_logd_gives() {
    assert_eq(number_of("1").unwrap_or(-1), 1);
    assert_eq(number_of("243").unwrap_or(-1), 243);
    assert_eq(number_of("999999").unwrap_or(-1), 999999);
    assert(number_of("current").is_none());
    assert(number_of("").is_none());
    assert(number_of("0").is_none());
    assert(number_of("01").is_none());
    assert(number_of("1.z").is_none());
    assert(number_of("-1").is_none());
    assert(number_of("1234567").is_none());
    assert(number_of("１").is_none());
}

#[test]
fn due_when_the_limit_would_be_passed() {
    assert(!due(1000, 24, 1));
    assert(due(1000, 25, 1));
    assert(!due(0, 4000, 1));
}

#[test]
fn age_and_count() {
    let now = 100 * DAY;
    let old = 90 * DAY;
    assert(!expired(4, old, now, 4, 0));
    assert(expired(5, old, now, 4, 0));
    assert(!expired(1, old, now, 4, 10)); // ten days exactly
    assert(expired(1, old - 1, now, 4, 10));
    assert(!expired(1, now, old, 4, 1)); // the clock went back
}

// A log's directory: the number and content of each file, `current` being 0.
#[derive(Copy, Clone)]
struct Held { number: Word, what: Word }

struct Dir { files: Vec[Held] }

impl Dir {
    // A rename onto a file is refused, as when it is open.
    fn rename(inout self, old: Word, to: Word) {
        assert(!self.files[..].any(fn(f) f.number == to));
        let i = self.files[..].position(fn(f) f.number == old).unwrap();
        self.files[i].number = to;
    }

    // Rotate as store.tst does, stopping after `steps` renames; `busy` is the
    // content of a file someone reads, which is not deleted. Whether it
    // finished.
    fn rotate(inout self, keep: Word, busy: Word, steps: Word) -> bool {
        let mut have: Vec[Word] = Vec::new();
        for f in self.files[..] {
            if f.number > 0 { have.push(f.number); }
        }
        let mut done = 0;
        let mut n = first_free(have[..]);
        while n > 0 {
            if done == steps { return false; }
            self.rename(n - 1, n);
            done += 1;
            n -= 1;
        }
        self.files.retain(fn(f) !expired(f.number, 0, 0, keep, 0) || f.what == busy);
        true
    }

    // Whether its contents are `want`, newest first.
    fn is(self, want: [Word]) -> bool {
        let mut all = Vec::of(self.files[..]);
        all[..].sort_by(fn(a, b) a.number <=> b.number);
        let mut what: Vec[Word] = Vec::new();
        for f in all[..] { what.push(f.what); }
        what[..].same(want)
    }

    fn written(inout self, what: Word) { self.files.push(Held { number: 0, what: what }); }
}

const ALL: Word = 1000;

#[test]
fn the_newest_are_kept_in_order() {
    let mut dir = Dir { files: Vec::new() };
    for i in 1..11 {
        dir.written(i);
        assert(dir.rotate(4, 0, ALL));
    }
    assert(dir.is([10, 9, 8, 7][..]));
    // keep lowered: the next rotation leaves that many.
    dir.written(11);
    assert(dir.rotate(2, 0, ALL));
    assert(dir.is([11, 10][..]));
}

#[test]
fn a_file_being_read_stops_nothing_and_goes_once_it_is_free() {
    let mut dir = Dir { files: Vec::new() };
    for i in 1..10 {
        dir.written(i);
        assert(dir.rotate(3, 2, ALL));
    }
    assert(dir.is([9, 8, 7, 2][..]));
    dir.written(10);
    assert(dir.rotate(3, 0, ALL));
    assert(dir.is([10, 9, 8][..]));
}

#[test]
fn a_rotation_cut_short_loses_nothing() {
    for stop in 0..5 {
        let mut dir = Dir { files: Vec::new() };
        for n in 0..5 { dir.files.push(Held { number: n, what: 5 - n }); }
        assert(!dir.rotate(4, 0, stop)); // it was short
        assert(dir.is([5, 4, 3, 2, 1][..]));
        assert(dir.rotate(4, 0, ALL));
        assert(dir.is([5, 4, 3, 2][..]));
    }
}
