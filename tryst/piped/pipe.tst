// One pipe: which of its ends are open, and where in its buffer the trytes
// are that it holds. The buffer itself, a ring of SIZE trytes, is in the
// server's heap, and only the kernel's copies read or write it (lib.tst).

pub const SIZE: Word = 729; // trytes a pipe holds

// `n` trytes of a buffer from `at`, which may run past its end and on from
// its start: `first` of them from `at`, then the rest from 0.
#[derive(Copy, Clone)]
pub struct Span {
    pub at: Word,
    pub first: Word,
}

#[derive(Copy, Clone)]
pub struct Pipe {
    pub used: bool,
    pub count: Word, // how much it holds,
    start: Word, // from here
    pub reader_gone: bool, // no descriptor for its read end is left
    pub writer_gone: bool,
}

impl Pipe {
    pub fn unused() -> Pipe {
        Pipe { used: false, count: 0, start: 0, reader_gone: false, writer_gone: false }
    }

    // A pipe just made: both ends open, nothing in it.
    pub fn open() -> Pipe {
        Pipe { used: true, count: 0, start: 0, reader_gone: false, writer_gone: false }
    }

    pub fn room(self) -> Word {
        SIZE - self.count
    }

    // Where the next `n` it holds are.
    pub fn held(self, n: Word) -> Span {
        span(self.start, n)
    }

    // Where the next `n` it has room for go.
    pub fn free(self, n: Word) -> Span {
        span(wrapped(self.start + self.count), n)
    }

    // The next `n` it holds have been read.
    pub fn take(inout self, n: Word) {
        self.start = wrapped(self.start + n);
        self.count -= n;
    }

    // `n` more have been put where `free` said.
    pub fn add(inout self, n: Word) {
        self.count += n;
    }

    // An end has no descriptor left. With both gone the pipe is unused.
    pub fn close(inout self, write_end: bool) {
        if write_end {
            self.writer_gone = true;
        } else {
            self.reader_gone = true;
        }
        if self.reader_gone && self.writer_gone {
            self.used = false;
        }
    }
}

fn wrapped(at: Word) -> Word {
    if at < SIZE { at } else { at - SIZE }
}

fn span(at: Word, n: Word) -> Span {
    Span { at: at, first: n.min(SIZE - at) }
}

// Against a buffer whose every tryte is numbered as it goes in: what goes
// in comes out once each, in order, for sizes about the server's chunk of
// 243 and a pipe's room, from empty to full and round the end.
#[test]
fn what_goes_in_comes_out_in_order() {
    let sizes: [Word; 9] = [1, 5, 242, 243, 244, 486, 728, 729, 100];
    let mut p = Pipe::open();
    let mut ring: [Word; SIZE] = [-1; SIZE];
    let mut put = 0;
    let mut got = 0;
    let mut wraps_in = 0;
    let mut wraps_out = 0;
    let mut full = 0;
    let mut empty = 0;
    for step in 0..60 {
        let n = sizes[step % 9].min(p.room());
        let s = p.free(n);
        assert(s.at >= 0 && s.at < SIZE && s.at + s.first <= SIZE);
        for k in 0..n {
            let at = if k < s.first { s.at + k } else { k - s.first };
            assert_eq(ring[at], -1); // over nothing it holds
            ring[at] = put;
            put += 1;
        }
        if s.first < n {
            wraps_in += 1;
        }
        p.add(n);
        assert_eq(p.count, put - got);
        if p.room() == 0 {
            full += 1;
        }
        let n = sizes[step * 5 % 9].min(p.count);
        let s = p.held(n);
        for k in 0..n {
            let at = if k < s.first { s.at + k } else { k - s.first };
            assert_eq(ring[at], got);
            ring[at] = -1;
            got += 1;
        }
        if s.first < n {
            wraps_out += 1;
        }
        p.take(n);
        assert_eq(p.count, put - got);
        if p.count == 0 {
            empty += 1;
        }
    }
    // The sizes did reach each case.
    assert(wraps_in > 3 && wraps_out > 3);
    assert(full > 3 && empty > 3);
}

#[test]
fn a_pipe_is_in_use_until_both_ends_close() {
    for write_first in [false, true][..] {
        let mut p = Pipe::open();
        assert(p.used);
        p.close(write_first);
        assert(p.used);
        assert_eq(p.writer_gone, write_first);
        assert_eq(p.reader_gone, !write_first);
        p.close(!write_first);
        assert(!p.used);
    }
    assert(!Pipe::unused().used);
}

#[test]
fn a_late_notice_leaves_an_unused_pipe_unused() {
    for write_end in [false, true][..] {
        let mut p = Pipe::unused();
        p.close(write_end);
        assert(!p.used);
    }
}
