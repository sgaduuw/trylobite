//! A set of block numbers, one bit each, up to FS_MAX_BLOCKS. It
//! remembers the range of its words it has set bits in, so emptying it
//! after each call costs only what the call touched, and how many bits
//! are set, so that the free count costs nothing to read.

use crate::layout::FS_MAX_BLOCKS;

const WORDS: usize = (FS_MAX_BLOCKS as usize).div_ceil(32);

pub struct Bits {
    w: [u32; WORDS],
    lo: usize, // the words that may have bits set: lo to hi - 1
    hi: usize,
    n: i64, // bits set: every method that changes w keeps it
}

impl Bits {
    pub const fn new() -> Self {
        Bits { w: [0; WORDS], lo: WORDS, hi: 0, n: 0 }
    }

    #[inline]
    pub fn has(&self, b: i64) -> bool {
        let b = b as usize;
        self.w[b / 32] & (1 << (b % 32)) != 0
    }

    pub fn set(&mut self, b: i64) {
        let b = b as usize;
        let i = b / 32;
        let m = 1 << (b % 32);
        if self.w[i] & m == 0 {
            self.w[i] |= m;
            self.n += 1;
        }
        self.lo = self.lo.min(i);
        self.hi = self.hi.max(i + 1);
    }

    pub fn clear(&mut self, b: i64) {
        let b = b as usize;
        let i = b / 32;
        let m = 1 << (b % 32);
        if self.w[i] & m != 0 {
            self.w[i] &= !m;
            self.n -= 1;
        }
    }

    /// How many bits are set, kept as they change: [`Bits::count`] walks
    /// the words for the same number, and is the check on it.
    pub fn len(&self) -> i64 {
        self.n
    }

    pub fn is_empty(&self) -> bool {
        self.lo >= self.hi
    }

    /// Take every bit away.
    pub fn empty(&mut self) {
        for i in self.lo..self.hi {
            self.w[i] = 0;
        }
        self.lo = WORDS;
        self.hi = 0;
        self.n = 0;
    }

    /// Take away from `self` every bit `other` has.
    pub fn remove_all(&mut self, other: &Bits) {
        for i in other.lo..other.hi {
            let x = self.w[i] & other.w[i]; // the bits that go
            if x != 0 {
                self.w[i] &= !x;
                self.n -= x.count_ones() as i64;
            }
        }
    }

    /// Add to `self` every bit `other` has.
    pub fn add_all(&mut self, other: &Bits) {
        for i in other.lo..other.hi {
            let x = other.w[i] & !self.w[i]; // the bits that come
            if x != 0 {
                self.w[i] |= x;
                self.n += x.count_ones() as i64;
            }
        }
        // An empty `other` (lo WORDS, hi 0) leaves the range as it is.
        self.lo = self.lo.min(other.lo);
        self.hi = self.hi.max(other.hi);
    }

    /// The first block from `from` up to `end` - 1 that is not in the
    /// set, if any.
    pub fn first_clear(&self, from: i64, end: i64) -> Option<i64> {
        let mut b = from;
        while b < end {
            let i = b as usize / 32;
            if self.w[i] == u32::MAX && b % 32 == 0 {
                b += 32; // a whole word in use
                continue;
            }
            if !self.has(b) {
                return Some(b);
            }
            b += 1;
        }
        None
    }

    /// The last block from `end` - 1 down to `from` that is not in the
    /// set, if any.
    pub fn last_clear(&self, from: i64, end: i64) -> Option<i64> {
        let mut b = end - 1;
        while b >= from {
            let i = b as usize / 32;
            if self.w[i] == u32::MAX && b % 32 == 31 {
                b -= 32; // a whole word in use
                continue;
            }
            if !self.has(b) {
                return Some(b);
            }
            b -= 1;
        }
        None
    }

    /// Whether at least `n` of blocks `from` to `end` - 1, then 0 to
    /// `from` - 1, are not in the set. It stops as soon as it has counted
    /// `n`, so started where the free run usually begins it looks at a
    /// word or two; only a nearly full set makes it look everywhere.
    /// `from` must be at most `end`, or blocks `end` to `from` - 1 are
    /// counted in the wrap.
    pub fn clear_at_least(&self, n: i64, from: i64, end: i64) -> bool {
        let mut need = n;
        for (start, stop) in [(from, end), (0, from)] {
            let mut b = start;
            while b < stop && need > 0 {
                if b % 32 == 0 && b + 32 <= stop {
                    // A whole word: a full one costs nothing, any other
                    // is counted at once.
                    need -= 32 - self.w[b as usize / 32].count_ones() as i64;
                    b += 32;
                } else {
                    need -= !self.has(b) as i64;
                    b += 1;
                }
            }
        }
        need <= 0
    }

    /// How many of blocks 0 to `end` - 1 are in the set. No bit is ever
    /// set outside the words `lo` to `hi` - 1, so only those are walked.
    pub fn count(&self, end: i64) -> i64 {
        let words = (end as usize).div_ceil(32).min(self.hi);
        let mut n = 0;
        for i in self.lo..words {
            let mut word = self.w[i];
            let below = end as usize - i * 32; // blocks of this word under end
            if below < 32 {
                word &= (1 << below) - 1;
            }
            n += word.count_ones() as i64;
        }
        n
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clear_at_least_counts_round_from_where_it_starts() {
        let mut b = Bits::new();
        for k in 0..100 {
            b.set(k);
        }
        b.clear(40);
        b.clear(97);
        assert!(b.clear_at_least(2, 50, 100)); // 97, then 40 after wrapping
        assert!(!b.clear_at_least(3, 50, 100)); // there are only two
        assert!(b.clear_at_least(1, 98, 100)); // found only by wrapping
        assert!(b.clear_at_least(0, 0, 100));
        assert!(b.clear_at_least(2, 100, 100)); // from at the end: all of 0..100
        let e = Bits::new();
        assert!(e.clear_at_least(64, 0, 64) && !e.clear_at_least(65, 0, 64));
    }

    #[test]
    fn clear_at_least_counts_each_block_once_in_the_wrap() {
        let mut b = Bits::new();
        for k in 0..100 {
            b.set(k);
        }
        b.clear(55);
        assert!(b.clear_at_least(1, 50, 100));
        assert!(!b.clear_at_least(2, 50, 100));
        let mut c = Bits::new();
        for k in 0..100 {
            c.set(k);
        }
        c.clear(10);
        assert!(!c.clear_at_least(2, 50, 100));
    }

    #[test]
    fn len_matches_count_after_every_change() {
        fn same(b: &Bits, what: &str) {
            assert_eq!(b.len(), b.count(FS_MAX_BLOCKS), "after {what}");
        }
        let mut a = Bits::new();
        same(&a, "new");
        a.set(5);
        same(&a, "set");
        a.set(5);
        same(&a, "setting a set bit");
        a.set(40);
        a.set(9_600);
        same(&a, "set in other words");
        a.clear(40);
        same(&a, "clear");
        a.clear(40);
        same(&a, "clearing a cleared bit");
        a.clear(41);
        same(&a, "clearing a bit never set");
        let mut o = Bits::new();
        for k in [5, 6, 9_600, 19_000] {
            o.set(k);
        }
        a.add_all(&o); // 5 and 9,600 are in both
        same(&a, "add_all overlapping");
        a.add_all(&Bits::new());
        same(&a, "add_all of nothing");
        let mut r = Bits::new();
        for k in [6, 7, 19_000] {
            r.set(k);
        }
        a.remove_all(&r); // 7 is not in a
        same(&a, "remove_all of bits a lacks");
        a.remove_all(&r);
        same(&a, "remove_all again");
        assert_eq!(a.len(), 2); // 5 and 9,600
        a.empty();
        same(&a, "empty");
        a.set(3);
        same(&a, "set after empty");
        assert_eq!(a.len(), 1);
    }

    #[test]
    fn count_walks_only_the_words_in_use() {
        let mut b = Bits::new();
        for k in [9_600, 9_601, 9_660] {
            b.set(k); // words 300 and 301 only
        }
        b.clear(9_601);
        assert_eq!(b.count(19_683), 2);
        assert_eq!(b.count(9_650), 1); // still only below end
        assert_eq!(Bits::new().count(19_683), 0);
    }
}
