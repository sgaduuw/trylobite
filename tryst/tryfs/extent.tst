// crates/tryfs/src/extent.rs: an extent's value, where a run of a
// file's blocks is on the disk, the commit that wrote its first block
// (its birth) and a sum for each block. `Extent` is the one reader and
// writer of the words, through `ExtentHead` for the first three and the
// length, and `extent_ok` the one test of a sound one, for mount and the
// checker both: whoever builds an extent and whoever accepts it share
// one predicate, since two would drift.

use layout::EX_START;
use layout::EX_LEN;
use layout::EX_BIRTH;
use layout::EX_SUMS;
use layout::EXT_MAX;
use tree::VALUE_MAX;

// An extent, as its value's words.
#[derive(Copy, Clone, Eq)]
pub struct Extent {
    // The disk block of its first file block; the rest follow it.
    pub start: Word,
    // Blocks in it, 1 to EXT_MAX.
    pub len: Word,
    // The commit its first block was written in. A block added later
    // keeps it, so it never moves later.
    pub birth: Word,
    // The sum of each block's data: block `i`'s is `sums[i]`, those from
    // `len` on are 0.
    pub sums: [Word; EXT_MAX],
}

// An extent without its sums, its fields `Extent`'s: what `extent_ok`
// judges, which is all a mount needs, and decoding the sums of every
// extent at every mount was a cost for nothing.
#[derive(Copy, Clone, Eq)]
pub struct ExtentHead {
    pub start: Word,
    pub len: Word,
    pub birth: Word,
}

impl ExtentHead {
    // The head of a value of `n` words whose first EX_SUMS words are `w`,
    // or None unless it has 1 to EXT_MAX blocks and exactly a sum for
    // each: a value this module wrote always does, so another is damage.
    pub fn of(w: [Word], n: Word) -> Option[ExtentHead] {
        if w.len() < EX_SUMS || n < EX_SUMS {
            return None;
        }
        let len = w[EX_LEN];
        if len < 1 || len > EXT_MAX || n != EX_SUMS + len {
            return None;
        }
        Some(ExtentHead { start: w[EX_START], len: len, birth: w[EX_BIRTH] })
    }
}

impl Extent {
    // The extent a value holds, or None unless its head is sound
    // (`ExtentHead::of`).
    pub fn from_value(v: [Word]) -> Option[Extent] {
        let h = ExtentHead::of(v, v.len())?;
        let mut sums = [0; EXT_MAX];
        for i in 0..h.len {
            sums[i] = v[EX_SUMS + i];
        }
        Some(Extent { start: h.start, len: h.len, birth: h.birth, sums: sums })
    }

    // Its head, for `extent_ok`.
    pub fn head(self) -> ExtentHead {
        ExtentHead { start: self.start, len: self.len, birth: self.birth }
    }

    // Write the value into `out`, EX_SUMS + len words: how many.
    pub fn value(self, inout out: [Word; VALUE_MAX]) -> Word {
        out[EX_START] = self.start;
        out[EX_LEN] = self.len;
        out[EX_BIRTH] = self.birth;
        for i in 0..self.len {
            out[EX_SUMS + i] = self.sums[i];
        }
        EX_SUMS + self.len
    }

    // Cut the value `v` of an extent to its first `keep` blocks, 1 to
    // len: how many words are left of it. Done in place, for a caller
    // that holds the value and would need a second buffer's room on the
    // file server's stack for an `Extent`.
    pub fn shorten(inout v: [Word; VALUE_MAX], keep: Word) -> Word {
        v[EX_LEN] = keep;
        EX_SUMS + keep
    }

    // Its first file block, when it ends before file block `end`.
    pub fn first(self, end: Word) -> Word {
        end - self.len
    }
}

// Whether an extent in a leaf sealed at commit `leaf_seq` is sound: born
// in a commit that has happened by then, and its first and last blocks
// on the disk, from `lo` to `hi`. A leaf is rewritten whenever an item in
// it changes, so none of its extents can be born after its own commit.
//
// The Rust takes the disk's range as a closure, which Tryst has not yet
// (stage 3); both its callers pass a range, so this takes the range's
// ends. They are both in it, so that every word can be in range, and a
// start at a word's edge is refused by its last block's overflow, not by
// the range.
pub fn extent_ok(e: ExtentHead, leaf_seq: Word, lo: Word, hi: Word) -> bool {
    // A damaged start may be near a word's edge: its last block is out
    // of range then.
    1 <= e.birth
        && e.birth <= leaf_seq
        && in_range(e.start, lo, hi)
        && match e.start.checked_add(e.len - 1) {
            Some(last) => in_range(last, lo, hi),
            None => false,
        }
}

fn in_range(b: Word, lo: Word, hi: Word) -> bool {
    lo <= b && b <= hi
}

// Tests.

const WORD_MAX: Word = 3812798742493;

fn extent() -> Extent {
    let mut e = Extent { start: 40, len: 3, birth: 7, sums: [0; EXT_MAX] };
    e.sums[0] = 5;
    e.sums[1] = -6;
    e.sums[2] = 7;
    e
}

// tree.rs's compile-time assert, which Tryst has no form for.
#[test]
fn an_extent_fills_the_longest_value() {
    assert_eq(EX_SUMS + EXT_MAX, VALUE_MAX);
}

#[test]
fn a_value_round_trips() {
    let e = extent();
    let mut v = [0; VALUE_MAX];
    let n = e.value(inout v);
    assert_eq(n, EX_SUMS + 3);
    let back = Extent::from_value(v[0..n]).unwrap();
    assert(back == e);
}

#[test]
fn a_value_of_the_wrong_length_or_size_is_refused() {
    assert(Extent::from_value([40, 3, 7, 0, 0][..]).is_none()); // 2 sums for 3 blocks
    assert(Extent::from_value([40, 0, 7][..]).is_none()); // empty
    let mut v = [0; EX_SUMS + EXT_MAX + 1];
    v[0] = 40;
    v[1] = EXT_MAX + 1;
    v[2] = 7;
    assert(Extent::from_value(v[..]).is_none()); // past EXT_MAX
}

#[test]
fn a_head_is_read_from_the_first_words_and_the_length_alone() {
    // A mount reads only the first EX_SUMS words of a value and its
    // length: the head must judge the length as from_value does.
    let e = extent();
    let mut v = [0; VALUE_MAX];
    let n = e.value(inout v);
    assert(ExtentHead::of(v[0..EX_SUMS], n) == Some(e.head()));
    assert(ExtentHead::of(v[0..EX_SUMS], n - 1).is_none()); // a sum short
    assert(ExtentHead::of(v[0..EX_SUMS], n + 1).is_none()); // one too many
    assert(ExtentHead::of(v[0..2], n).is_none()); // too few words to read it from
}

// The Rust tests' `|_| true` is every word, from -WORD_MAX to WORD_MAX,
// and `|b| b < 42` the words up to 41.
#[test]
fn birth_after_its_leaf_or_out_of_range_is_not_ok() {
    let e = ExtentHead { start: 40, len: 3, birth: 7 };
    assert(extent_ok(e, 7, -WORD_MAX, WORD_MAX));
    assert(!extent_ok(e, 6, -WORD_MAX, WORD_MAX));
    let unborn = ExtentHead { start: e.start, len: e.len, birth: 0 };
    assert(!extent_ok(unborn, 7, -WORD_MAX, WORD_MAX));
    assert(!extent_ok(e, 7, -WORD_MAX, 41));
}

// A start at a word's edge has its last block past it: not ok, and no
// overflow on the way.
#[test]
fn a_start_at_a_words_edge_is_not_ok() {
    let e = ExtentHead { start: WORD_MAX, len: 3, birth: 7 };
    assert(!extent_ok(e, 7, -WORD_MAX, WORD_MAX));
}
