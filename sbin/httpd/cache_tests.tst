// Tests of cache.tst, and of body.tst through it.

use body::Body;
use cache::Cache;
use trystd::fs::Stat;
use trystd::fs::Time;

// A file of inode `ino`.
fn stat(ino: Word) -> Stat {
    let t = Time { secs: 5, nanos: 6 };
    Stat {
        ino: ino, kind: 0, links: 1, size: 7, mode: 0, uid: 0, gid: 0,
        atime: t, mtime: t, ctime: t, btime: t, blocks: 1,
    }
}

fn body(ino: Word, c: Tryte, n: Word) -> Body {
    let mut bytes: Vec[Tryte] = Vec::new();
    for _ in 0..n {
        bytes.push(c);
    }
    Body::new(stat(ino), bytes)
}

fn holds(c: Cache, size: Word, n: Word) -> bool { c.size == size && c.entries.len() == n }

#[test]
fn a_file_comes_back_while_it_is_unchanged() {
    let mut c = Cache::new(100, 50);
    c.put("/a", body(1, 'a', 10), 0);
    assert(c.get("/a", stat(1), 0).unwrap().bytes().same("aaaaaaaaaa"));
    assert(c.get("/b", stat(1), 0).is_none());
    // Changed: dropped, and not kept for what might come back.
    assert(c.get("/a", stat(2), 0).is_none());
    assert(holds(c, 0, 0));
    assert(c.get("/a", stat(1), 0).is_none());
}

#[test]
fn any_change_counts() {
    for i in 0..7 {
        let mut c = Cache::new(100, 50);
        c.put("/a", body(1, 'a', 10), 0);
        let mut s = stat(1);
        match i {
            0 => s.size = 8,
            1 => s.mtime.secs = 6,
            2 => s.mtime.nanos = 7,
            3 => s.ctime.secs = 6,
            4 => s.ctime.nanos = 7,
            5 => s.ino = 2,
            _ => s.atime.secs = 9, // read, not changed
        }
        assert_eq(c.get("/a", s, 0).is_some(), i == 6);
    }
}

#[test]
fn those_used_least_recently_go_first() {
    let mut c = Cache::new(30, 30);
    c.put("/a", body(1, 'a', 10), 0);
    c.put("/b", body(1, 'b', 10), 0);
    c.put("/c", body(1, 'c', 10), 0);
    assert(c.get("/a", stat(1), 0).is_some()); // now /b is the oldest
    c.put("/d", body(1, 'd', 15), 0); // needs 15: /b goes, then /c
    assert(holds(c, 25, 2));
    assert(c.get("/a", stat(1), 0).is_some());
    assert(c.get("/d", stat(1), 0).is_some());
    assert(c.get("/b", stat(1), 0).is_none());
    assert(c.get("/c", stat(1), 0).is_none());
}

#[test]
fn a_file_over_the_limit_is_not_kept() {
    let mut c = Cache::new(100, 20);
    assert(c.fits(20) && !c.fits(21));
    c.put("/a", body(1, 'a', 21), 0);
    assert(holds(c, 0, 0));
    // A file's limit is at most the whole.
    let c = Cache::new(10, 50);
    assert(c.fits(10) && !c.fits(11));
}

#[test]
fn a_limit_of_0_keeps_nothing() {
    let mut c = Cache::new(0, 0);
    assert(!c.fits(0));
    c.put("/a", body(1, 'a', 0), 0);
    assert(holds(c, 0, 0));
}

#[test]
fn a_path_put_again_has_its_new_file() {
    let mut c = Cache::new(100, 100);
    c.put("/a", body(1, 'a', 10), 0);
    c.put("/a", body(2, 'b', 20), 0);
    assert(holds(c, 20, 1));
    assert_eq(c.get("/a", stat(2), 0).unwrap().len(), 20);
}

#[test]
fn a_file_goes_out_unchecked_until_its_time() {
    let mut c = Cache::new(100, 100);
    c.put("/a", body(1, 'a', 10), 5);
    assert(c.fresh("/a", 4).is_some());
    assert(c.fresh("/a", 5).is_none());
    assert(c.fresh("/b", 0).is_none());
    // Checked again: good for longer.
    assert(c.get("/a", stat(1), 9).is_some());
    assert(c.fresh("/a", 8).is_some());
    assert(c.fresh("/a", 9).is_none());
}

#[test]
fn going_out_unchecked_is_a_use() {
    let mut c = Cache::new(20, 20);
    c.put("/a", body(1, 'a', 10), 9);
    c.put("/b", body(1, 'b', 10), 9);
    assert(c.fresh("/a", 0).is_some()); // now /b is the oldest
    c.put("/c", body(1, 'c', 10), 9);
    assert(c.fresh("/a", 0).is_some());
    assert(c.fresh("/b", 0).is_none());
}

#[test]
fn a_file_dropped_while_it_is_sent_stays_until_then() {
    let mut c = Cache::new(10, 10);
    c.put("/a", body(1, 'a', 10), 0);
    let sent = c.get("/a", stat(1), 0).unwrap();
    c.put("/b", body(1, 'b', 10), 0);
    assert(holds(c, 10, 1));
    let other = body(3, 'c', 10); // would take its memory, were it free
    assert(sent.bytes().same("aaaaaaaaaa"));
    assert(other.bytes().same("cccccccccc"));
}

#[test]
fn the_last_one_gives_its_memory_back() {
    // More than the machine has, were none given back.
    for _ in 0..300 {
        let one = body(1, 'a', 9000);
        let two = one.share();
        drop(one);
        assert_eq(two.bytes()[8999], 'a');
    }
}
