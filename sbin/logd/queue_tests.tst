// Tests of queue.tst, apart from it as lines_tests.tst is.

use queue::LINE_COST;
use queue::Origin;
use queue::QUEUE_MAX;
use queue::Queue;

fn origin(n: Word) -> Origin { Origin { seconds: n, millis: n + 1, process: n + 2 } }

fn is(q: Queue, i: Word, n: Word, continues: bool, text: [Tryte]) -> bool {
    let l = q.line(i);
    let o = l.origin;
    o.seconds == n && o.millis == n + 1 && o.process == n + 2 && l.continues == continues && l.text.same(text)
}

#[test]
fn lines_come_out_as_they_went_in() {
    let mut q = Queue::new();
    assert(q.is_empty());
    q.push(origin(1), false, "one");
    q.push(origin(20), true, "");
    q.push(origin(300), false, "three");
    assert_eq(q.len(), 3);
    assert(is(q, 0, 1, false, "one"));
    assert(is(q, 1, 20, true, ""));
    assert(is(q, 2, 300, false, "three"));
    q.clear();
    assert(q.is_empty() && q.len() == 0);
    q.push(origin(4), false, "four");
    assert(is(q, 0, 4, false, "four"));
}

#[test]
fn what_does_not_fit_is_dropped_whole_and_counted() {
    for len in [0, 1, 80, 1000, 4096][..] {
        let mut text: Vec[Tryte] = Vec::new();
        for _ in 0..len { text.push('x'); }
        let mut q = Queue::new();
        for i in 0..300 { q.push(origin(i), false, text[..]); }
        assert_eq(q.len(), QUEUE_MAX / (len + LINE_COST));
        assert(q.len() > 0 && q.dropped() > 0); // both happened
        assert_eq(q.len() + q.dropped(), 300);
        for i in 0..q.len() { assert(q.line(i).text.same(text[..])); }
    }
}

#[test]
fn after_a_drop_nothing_is_kept_until_it_is_emptied() {
    let mut big: Vec[Tryte] = Vec::new();
    for _ in 0..4096 { big.push('x'); }
    let mut q = Queue::new();
    q.push(origin(0), false, big[..]);
    q.push(origin(1), false, big[..]);
    assert(q.len() == 1 && q.dropped() == 1);
    q.push(origin(2), false, "small"); // would fit
    assert(q.len() == 1 && q.dropped() == 2);
    q.clear();
    q.push(origin(3), false, "small");
    assert(q.len() == 1 && q.dropped() == 0);
}

#[test]
fn a_drop_alone_is_something_to_say() {
    let mut q = Queue::new();
    q.drop_line();
    assert(!q.is_empty());
}
