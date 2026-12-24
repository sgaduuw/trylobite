// What has been typed and nobody has read yet: code points, oldest first.
// They stay until their reader has its answer, so a reader that is gone,
// or whose buffer is not its own, leaves them for the next.

pub const MOST: Word = 81; // code points held

pub struct Typed {
    ring: [Word; MOST],
    oldest: Word, // where in the ring
    pub count: Word,
}

impl Typed {
    pub fn new() -> Typed {
        Typed { ring: [0; MOST], oldest: 0, count: 0 }
    }

    pub fn is_full(self) -> bool {
        self.count == MOST
    }

    // The `k`th, from 0 for the oldest: below `count`.
    pub fn at(self, k: Word) -> Word {
        self.ring[wrapped(self.oldest + k)]
    }

    // One more, for which there is room.
    pub fn push(inout self, code: Word) {
        self.ring[wrapped(self.oldest + self.count)] = code;
        self.count += 1;
    }

    // The `n` oldest are read, or thrown away.
    pub fn take(inout self, n: Word) {
        self.oldest = wrapped(self.oldest + n);
        self.count -= n;
    }
}

fn wrapped(at: Word) -> Word {
    if at < MOST { at } else { at - MOST }
}

// Each code point goes in as its number: they come out once each and in
// order, from empty to full and round the end.
#[test]
fn what_is_typed_is_read_in_order() {
    let mut typed = Typed::new();
    let mut put = 0;
    let mut got = 0;
    let mut full = 0;
    let mut empty = 0;
    for step in 0..40 {
        for _ in 0..step * 31 % 90 {
            if !typed.is_full() {
                typed.push(put);
                put += 1;
            }
        }
        assert_eq(typed.count, put - got);
        if typed.is_full() {
            assert_eq(typed.count, MOST);
            full += 1;
        }
        for k in 0..typed.count {
            assert_eq(typed.at(k), got + k);
        }
        let n = (step * 47 % 90).min(typed.count);
        typed.take(n);
        got += n;
        if typed.count == 0 {
            empty += 1;
        }
    }
    assert(full > 3 && empty > 3 && got > 3 * MOST);
}
