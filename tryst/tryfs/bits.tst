// crates/tryfs/src/bits.rs as a set of trits: block numbers up to
// FS_MAX_BLOCKS, 27 to a word, a block's trit 0 when it is out of the
// set and + when it is in. A word of such trits is a set of 27 blocks:
// `|`, the tritwise maximum, is their union, and `&`, the tritwise
// minimum, their intersection; `nzt` counts a word's blocks and `tzt`
// finds its lowest, one instruction each (detrytus isa.md 7.4). Taking
// a set's blocks away is intersection with its complement, FULL less
// the set, which no trit of borrows across.
//
// It keeps a summary, a trit for each word, that marks the words that
// may have blocks in, and over it a trit for each summary word, so
// emptying it after each call, or adding or taking away a whole set,
// costs what the call touched whatever the disk's size or how far apart
// its blocks are; and how many blocks are in, so that the free count
// costs nothing to read.

use layout::FS_MAX_BLOCKS;

// Blocks a word holds.
const TRITS: Word = 27;
// Words: 729 at 19,683 blocks.
const WORDS: Word = (FS_MAX_BLOCKS + TRITS - 1) / TRITS;
// Summary words: 27 at 19,683 blocks, a trit of `top` each.
const SUMS: Word = (WORDS + TRITS - 1) / TRITS;
// A word with every block in: each of its 27 trits +, (3^27 - 1) / 2.
const FULL: Word = 3812798742493;

#[derive(Clone)]
pub struct Bits {
    w: [Word; WORDS],
    // Trit i % 27 of sum[i / 27] is + if word i may have blocks in, and
    // trit s of top if sum[s] may. Every nonzero word has its trit, and
    // every nonzero summary word its trit in top: the walks below visit
    // no other word, so a missing trit is a block they miss (one `empty`
    // leaves in `fresh` could let a committed block be written in
    // place; one `remove_all` misses in `used` leaks a block until the
    // next mount). A trit over a word that is zero again, after `clear`
    // or `remove_all`, costs a visit and nothing else, and goes at the
    // next `empty`.
    sum: [Word; SUMS],
    top: Word,
    // Blocks in: every method that changes w keeps it.
    n: Word,
}

// The trit of place `p`, 3^p: a set of the one block.
fn one(p: Word) -> Word {
    1 << p
}

// A word that is a block or an end, as an index: a negative one is a
// bug, as the Rust's `index` says, and stops here, in every build.
// Tryst's indexing would not catch it: -26 to -1 divide down to word 0,
// and their trit, 3^-1, is 0, so `set` would count a block it never put
// in.
fn index(b: Word) -> Word {
    if b < 0 {
        panic("tryfs: a word is not an index");
    }
    b
}

// The blocks of `a` that are not in `b`.
fn without(a: Word, b: Word) -> Word {
    a & (FULL - b)
}

// A walk over the words a set's summary marks, in order: each `next` is
// the index of the next one. The Rust walks with a closure; this holds
// no borrow of the set instead, and is given it at each step, so a
// method may change the set's words between steps. Nothing may change
// its summary while the walk lasts.
struct Marks { top: Word, s: Word, m: Word }

impl Marks {
    fn of(b: Bits) -> Marks {
        Marks { top: b.top, s: 0, m: 0 }
    }

    fn next(inout self, b: Bits) -> Option[Word] {
        while self.m == 0 {
            if self.top == 0 {
                return None;
            }
            self.s = builtin::tzt(self.top);
            self.top = without(self.top, one(self.s));
            self.m = b.sum[self.s];
        }
        let j = builtin::tzt(self.m);
        self.m = without(self.m, one(j));
        Some(self.s * TRITS + j)
    }
}

impl Bits {
    pub const fn new() -> Bits {
        Bits { w: [0; WORDS], sum: [0; SUMS], top: 0, n: 0 }
    }

    pub fn has(self, b: Word) -> bool {
        let b = index(b);
        (self.w[b / TRITS] & one(b % TRITS)) != 0
    }

    pub fn set(inout self, b: Word) {
        let b = index(b);
        let i = b / TRITS;
        let m = one(b % TRITS);
        if (self.w[i] & m) == 0 {
            self.w[i] = self.w[i] | m;
            self.n += 1;
            self.sum[i / TRITS] = self.sum[i / TRITS] | one(i % TRITS);
            self.top = self.top | one(i / TRITS);
        }
    }

    pub fn clear(inout self, b: Word) {
        let b = index(b);
        let i = b / TRITS;
        let m = one(b % TRITS);
        if (self.w[i] & m) != 0 {
            self.w[i] = without(self.w[i], m);
            self.n -= 1;
        }
    }

    // How many blocks are in, kept as they change: `count` walks the
    // words for the same number, and is the check on it.
    pub fn len(self) -> Word {
        self.n
    }

    // No block in since the last `empty`; one put in and taken out again
    // still counts.
    pub fn is_empty(self) -> bool {
        self.top == 0
    }

    // Take every block out.
    pub fn empty(inout self) {
        let mut marks = Marks::of(self);
        while let Some(i) = marks.next(self) {
            self.w[i] = 0;
        }
        // The summary goes after the walk, which reads it.
        let mut t = self.top;
        while t != 0 {
            let s = builtin::tzt(t);
            t = without(t, one(s));
            self.sum[s] = 0;
        }
        self.top = 0;
        self.n = 0;
    }

    // Take out of `self` every block `other` has.
    pub fn remove_all(inout self, other: Bits) {
        let mut marks = Marks::of(other);
        while let Some(i) = marks.next(other) {
            let x = self.w[i] & other.w[i]; // the blocks that go
            if x != 0 {
                self.w[i] = without(self.w[i], x);
                self.n -= builtin::nzt(x);
            }
        }
    }

    // Put into `self` every block `other` has.
    pub fn add_all(inout self, other: Bits) {
        let mut marks = Marks::of(other);
        while let Some(i) = marks.next(other) {
            let x = without(other.w[i], self.w[i]); // the blocks that come
            if x != 0 {
                self.w[i] = self.w[i] | x;
                self.n += builtin::nzt(x);
            }
        }
        // Every word other marks, nonzero or not, so that a word left
        // unmarked here is zero in both.
        let mut t = other.top;
        while t != 0 {
            let s = builtin::tzt(t);
            t = without(t, one(s));
            self.sum[s] = self.sum[s] | other.sum[s];
        }
        self.top = self.top | other.top;
    }

    // The first block from `start` up to `end` - 1 that is not in the
    // set, if any.
    pub fn first_clear(self, start: Word, end: Word) -> Option[Word] {
        let mut b = index(start);
        let end = index(end);
        while b < end {
            if self.w[b / TRITS] == FULL && b % TRITS == 0 {
                b += TRITS; // a whole word in use
                continue;
            }
            if !self.has(b) {
                return Some(b);
            }
            b += 1;
        }
        None
    }

    // The last block from `end` - 1 down to `start` that is not in the
    // set, if any.
    pub fn last_clear(self, start: Word, end: Word) -> Option[Word] {
        // b is one past the block looked at, as the Rust's is.
        let start = index(start);
        let mut b = index(end);
        while b > start {
            let c = b - 1;
            if self.w[c / TRITS] == FULL && c % TRITS == TRITS - 1 {
                b -= TRITS; // a whole word in use
                continue;
            }
            if !self.has(c) {
                return Some(c);
            }
            b -= 1;
        }
        None
    }

    // How many of blocks 0 to `end` - 1 are in the set. Every nonzero
    // word is marked in the summary, so only the marked words are
    // walked.
    pub fn count(self, end: Word) -> Word {
        let end = index(end);
        let words = (end + TRITS - 1) / TRITS;
        let mut n = 0;
        let mut marks = Marks::of(self);
        while let Some(i) = marks.next(self) {
            if i < words {
                let mut w = self.w[i];
                let below = end - i * TRITS; // blocks of this word under end
                if below < TRITS {
                    // The low `below` trits, each +: (3^below - 1) / 2.
                    w = w & ((one(below) - 1) / 2);
                }
                n += builtin::nzt(w);
            }
        }
        n
    }
}

// Tests.

const N: Word = FS_MAX_BLOCKS;

// The Rust test's generator is a 64-bit LCG, binary through and
// through. This is its ternary counterpart: an LCG modulo 3^27, the
// word's own wrap, whose multiplier is one more than a multiple of 3
// and whose increment is not a multiple of 3, which gives it the full
// period of 3^27 (Hull and Dobell). Its low trits repeat soonest, as an
// LCG's low bits do, so a draw takes its high 18 trits, as the Rust took
// the high 31 bits. The draws differ from the Rust's, so the changes
// do; their kinds, their mix and the checks are the same.
struct Rand { seed: Word }

impl Rand {
    fn below(inout self, n: Word) -> Word {
        self.seed = self.seed.wrapping_mul(1779394342801).wrapping_add(1000000007);
        let r = (self.seed >> 9) % n;
        if r < 0 { r + n } else { r }
    }
}

fn same(b: Bits) {
    assert_eq(b.len(), b.count(N));
}

#[test]
fn len_matches_count_after_every_change() {
    let mut a = Bits::new();
    same(a); // new
    a.set(5);
    same(a); // set
    a.set(5);
    same(a); // setting a set block
    a.set(40);
    a.set(9600);
    same(a); // set in other words
    a.clear(40);
    same(a); // clear
    a.clear(40);
    same(a); // clearing a cleared block
    a.clear(41);
    same(a); // clearing a block never set
    let mut o = Bits::new();
    let ks = [5, 6, 9600, 19000];
    for i in 0..ks.len() {
        o.set(ks[i]);
    }
    a.add_all(o); // 5 and 9,600 are in both
    same(a); // add_all overlapping
    a.add_all(Bits::new());
    same(a); // add_all of nothing
    let mut r = Bits::new();
    let rs = [6, 7, 19000];
    for i in 0..rs.len() {
        r.set(rs[i]);
    }
    a.remove_all(r); // 7 is not in a
    same(a); // remove_all of blocks a lacks
    a.remove_all(r);
    same(a); // remove_all again
    assert_eq(a.len(), 2); // 5 and 9,600
    a.empty();
    same(a); // empty
    a.set(3);
    same(a); // set after empty
    assert_eq(a.len(), 1);
}

#[test]
fn three_sets_against_a_model() {
    // Random changes to three sets, each checked against a plain array
    // of flags after every one. Blocks come from both ends of the disk,
    // as data and nodes do, so the words in use are far apart; a word
    // the set loses track of shows as a block that stays after empty or
    // remove_all, or one add_all does not pass on.
    let mut sets = [Bits::new(), Bits::new(), Bits::new()];
    let mut model = [[false; N]; 3];
    // How many flags each model has set, kept as they change. The Rust
    // counted every flag after every step, which here would be over a
    // billion steps of the emulator; every 64th step counts them again.
    let mut sizes = [0; 3];
    let mut rand = Rand { seed: 1958 };
    for step in 0..20000 {
        let k = rand.below(3);
        let b = match rand.below(5) {
            0 | 1 => rand.below(300),
            2 | 3 => N - 1 - rand.below(300),
            _ => rand.below(N),
        };
        match rand.below(12) {
            0..=4 => {
                sets[k].set(b);
                if !model[k][b] {
                    model[k][b] = true;
                    sizes[k] += 1;
                }
            }
            5..=7 => {
                sets[k].clear(b);
                if model[k][b] {
                    model[k][b] = false;
                    sizes[k] -= 1;
                }
            }
            8 => {
                let o = (k + 1 + rand.below(2)) % 3;
                let other = sets[o].clone();
                sets[k].add_all(other);
                for i in 0..N {
                    if model[o][i] && !model[k][i] {
                        model[k][i] = true;
                        sizes[k] += 1;
                    }
                }
            }
            9 => {
                let o = (k + 1 + rand.below(2)) % 3;
                let other = sets[o].clone();
                sets[k].remove_all(other);
                for i in 0..N {
                    if model[o][i] && model[k][i] {
                        model[k][i] = false;
                        sizes[k] -= 1;
                    }
                }
            }
            10 => {
                if rand.below(8) == 0 {
                    sets[k].empty();
                    for i in 0..N {
                        model[k][i] = false;
                    }
                    sizes[k] = 0;
                }
            }
            _ => {}
        }
        for s in 0..3 {
            assert_eq(sets[s].len(), sizes[s]);
            if step % 64 == 0 {
                let mut n = 0;
                for i in 0..N {
                    assert(sets[s].has(i) == model[s][i]);
                    if model[s][i] {
                        n += 1;
                    }
                }
                assert_eq(n, sizes[s]);
                assert_eq(sets[s].count(N), n);
                let end = rand.below(N);
                let mut below = 0;
                for i in 0..end {
                    if model[s][i] {
                        below += 1;
                    }
                }
                assert_eq(sets[s].count(end), below);
            }
            if sets[s].is_empty() {
                assert_eq(sizes[s], 0);
            }
        }
    }
}

#[test]
fn count_walks_only_the_words_in_use() {
    let mut b = Bits::new();
    let ks = [9600, 9601, 9660];
    for i in 0..ks.len() {
        b.set(ks[i]); // words 355 and 357 only
    }
    b.clear(9601);
    assert_eq(b.count(19683), 2);
    assert_eq(b.count(9650), 1); // still only below end
    assert_eq(Bits::new().count(19683), 0);
}

// Every block of the largest disk. 19,683 blocks are 3^9: 729 words of
// 27, 27 summary words, and every trit of `top`, so each of those is
// full to its last trit here, where the Rust's 32-bit words left room
// over in their last.
#[test]
fn every_block_of_the_largest_disk() {
    // bits.rs's compile-time assert: a trit of `top` for each summary
    // word.
    assert(SUMS <= TRITS);
    let mut a = Bits::new();
    for b in 0..N {
        a.set(b);
    }
    assert_eq(a.len(), N);
    assert_eq(a.count(N), N);
    assert(a.first_clear(0, N).is_none());
    assert(a.last_clear(0, N).is_none());
    a.clear(0);
    a.clear(9841);
    a.clear(N - 1);
    same(a);
    assert_eq(a.len(), N - 3);
    assert_eq(a.count(N - 1), N - 3);
    assert_eq(a.first_clear(0, N).unwrap(), 0);
    assert_eq(a.first_clear(1, N).unwrap(), 9841);
    assert_eq(a.last_clear(0, N).unwrap(), N - 1);
    assert_eq(a.last_clear(0, N - 1).unwrap(), 9841);
    assert(a.first_clear(9842, N - 1).is_none());
    assert(a.last_clear(1, 9841).is_none());
    let mut all = Bits::new();
    all.add_all(a);
    assert_eq(all.len(), N - 3);
    all.set(0);
    all.set(9841);
    all.set(N - 1);
    same(all);
    assert_eq(all.len(), N);
    // A start inside a full word: the walks go a block at a time to its
    // end, since a whole word's step from there would pass over the
    // first blocks of the next.
    let mut gaps = Bits::new();
    gaps.add_all(all);
    gaps.clear(30); // word 1's fourth block
    gaps.clear(50); // and its 24th
    assert_eq(gaps.first_clear(10, N).unwrap(), 30);
    assert_eq(gaps.last_clear(0, 61).unwrap(), 50);
    a.remove_all(all);
    same(a);
    assert_eq(a.len(), 0);
    assert(!a.is_empty()); // its words are marked until it is emptied
    a.empty();
    assert(a.is_empty());
    all.empty();
    assert(all.is_empty());
    same(all);
    assert(!all.has(N - 1));
    assert_eq(all.first_clear(0, N).unwrap(), 0);
}
