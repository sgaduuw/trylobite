//! A set of block numbers, one bit each, up to FS_MAX_BLOCKS. It keeps
//! a summary, one bit for each word, that marks the words that may have
//! bits set, and over it one bit for each summary word, so emptying it
//! after each call, or adding or taking away a whole set, costs what the
//! call touched whatever the disk's size or how far apart its blocks
//! are; and how many bits are set, so that the free count costs nothing
//! to read.

use crate::layout::FS_MAX_BLOCKS;

const WORDS: usize = (FS_MAX_BLOCKS as usize).div_ceil(32);
const SUMS: usize = WORDS.div_ceil(32); // summary words: 20 at 19,683 blocks
const _: () = assert!(SUMS <= 32, "top has a bit for each summary word");

pub struct Bits {
    w: [u32; WORDS],
    // Bit i % 32 of sum[i / 32] is set if word i may have bits set, and
    // bit s of top if sum[s] may. Every nonzero word has its bit, and
    // every nonzero summary word its bit in top: the walks below visit
    // no other word, so a missing bit is a block they miss (one `empty`
    // leaves in `fresh` could let a committed block be written in place;
    // one `remove_all` misses in `used` leaks a block until the next
    // mount). A bit over a word that is zero again, after `clear` or
    // `remove_all`, costs a visit and nothing else, and goes at the next
    // `empty`.
    sum: [u32; SUMS],
    top: u32,
    n: i64, // bits set: every method that changes w keeps it
}

/// Call `f` with `base` plus the place of each bit set in `m`, in order.
/// It shifts, a byte at a time where a byte is clear, since the file
/// server's build cannot count trailing zeros (detrytus does not
/// translate LLVM's cttz).
#[inline]
fn each_bit(mut m: u32, base: usize, mut f: impl FnMut(usize)) {
    let mut i = base;
    while m != 0 {
        if m & 0xff == 0 {
            m >>= 8;
            i += 8;
            continue;
        }
        if m & 1 != 0 {
            f(i);
        }
        m >>= 1;
        i += 1;
    }
}

impl Bits {
    pub const fn new() -> Self {
        Bits { w: [0; WORDS], sum: [0; SUMS], top: 0, n: 0 }
    }

    /// Call `f` with each word the summary marks, in order.
    #[inline]
    fn each_word(&self, mut f: impl FnMut(usize)) {
        each_bit(self.top, 0, |s| each_bit(self.sum[s], s * 32, &mut f));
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
            self.sum[i / 32] |= 1 << (i % 32);
            self.top |= 1 << (i / 32);
        }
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

    /// No bit set since the last [`Bits::empty`]; one set and cleared
    /// again still counts.
    pub fn is_empty(&self) -> bool {
        self.top == 0
    }

    /// Take every bit away.
    pub fn empty(&mut self) {
        let (w, sum) = (&mut self.w, &mut self.sum);
        each_bit(self.top, 0, |s| {
            each_bit(sum[s], s * 32, |i| w[i] = 0);
            sum[s] = 0;
        });
        self.top = 0;
        self.n = 0;
    }

    /// Take away from `self` every bit `other` has.
    pub fn remove_all(&mut self, other: &Bits) {
        other.each_word(|i| {
            let x = self.w[i] & other.w[i]; // the bits that go
            if x != 0 {
                self.w[i] &= !x;
                self.n -= x.count_ones() as i64;
            }
        });
    }

    /// Add to `self` every bit `other` has.
    pub fn add_all(&mut self, other: &Bits) {
        other.each_word(|i| {
            let x = other.w[i] & !self.w[i]; // the bits that come
            if x != 0 {
                self.w[i] |= x;
                self.n += x.count_ones() as i64;
            }
        });
        // Every word other marks, nonzero or not, so that a word left
        // unmarked here is zero in both.
        let sum = &mut self.sum;
        each_bit(other.top, 0, |s| sum[s] |= other.sum[s]);
        self.top |= other.top;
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

    /// How many of blocks 0 to `end` - 1 are in the set. Every nonzero
    /// word is marked in the summary, so only the marked words are walked.
    pub fn count(&self, end: i64) -> i64 {
        let words = (end as usize).div_ceil(32);
        let mut n = 0;
        self.each_word(|i| {
            if i < words {
                let mut word = self.w[i];
                let below = end as usize - i * 32; // blocks of this word under end
                if below < 32 {
                    word &= (1 << below) - 1;
                }
                n += word.count_ones() as i64;
            }
        });
        n
    }
}

#[cfg(test)]
mod tests {
    use super::*;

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
    fn three_sets_against_a_model() {
        // Random changes to three sets, each checked against a plain
        // array of flags after every one. Blocks come from both ends of
        // the disk, as data and nodes do, so the words in use are far
        // apart; a word the set loses track of shows as a bit that
        // stays after empty or remove_all, or one add_all does not pass
        // on.
        const N: usize = FS_MAX_BLOCKS as usize;
        let mut sets = [Bits::new(), Bits::new(), Bits::new()];
        let mut model = std::vec![std::vec![false; N]; 3];
        let mut seed: u64 = 1958;
        let mut rand = |n: u64| {
            seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
            (seed >> 33) % n
        };
        for step in 0..20_000 {
            let k = rand(3) as usize;
            let b = match rand(5) {
                0 | 1 => rand(300),
                2 | 3 => N as u64 - 1 - rand(300),
                _ => rand(N as u64),
            } as i64;
            match rand(12) {
                0..=4 => {
                    sets[k].set(b);
                    model[k][b as usize] = true;
                }
                5..=7 => {
                    sets[k].clear(b);
                    model[k][b as usize] = false;
                }
                8 => {
                    let o = (k + 1 + rand(2) as usize) % 3;
                    let other = std::mem::replace(&mut sets[o], Bits::new());
                    sets[k].add_all(&other);
                    sets[o] = other;
                    for i in 0..N {
                        model[k][i] |= model[o][i];
                    }
                }
                9 => {
                    let o = (k + 1 + rand(2) as usize) % 3;
                    let other = std::mem::replace(&mut sets[o], Bits::new());
                    sets[k].remove_all(&other);
                    sets[o] = other;
                    for i in 0..N {
                        model[k][i] &= !model[o][i];
                    }
                }
                10 if rand(8) == 0 => {
                    sets[k].empty();
                    model[k].fill(false);
                }
                _ => {}
            }
            for (s, m) in sets.iter().zip(&model) {
                let n = m.iter().filter(|&&x| x).count() as i64;
                assert_eq!(s.len(), n, "len, step {step}");
                if step % 64 == 0 {
                    for i in 0..N {
                        assert_eq!(s.has(i as i64), m[i], "block {i}, step {step}");
                    }
                    assert_eq!(s.count(FS_MAX_BLOCKS), n, "count, step {step}");
                    let end = rand(N as u64) as i64;
                    let below = m[..end as usize].iter().filter(|&&x| x).count() as i64;
                    assert_eq!(s.count(end), below, "count below {end}, step {step}");
                }
                if s.is_empty() {
                    assert_eq!(n, 0, "is_empty with bits set, step {step}");
                }
            }
        }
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
