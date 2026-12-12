//! An extent's value: where a run of a file's blocks is on the disk, the
//! commit that wrote its first block (its birth) and a sum for each
//! block. [`Extent`] is the one reader and writer of the words, through
//! [`ExtentHead`] for the first three and the length, and [`extent_ok`]
//! the one test of a sound one, for mount and the checker both: whoever
//! builds an extent and whoever accepts it share one predicate, since two
//! would drift.

use trynum::Word;

use crate::consts::*;
use crate::tree::VALUE_MAX;

/// An extent, as its value's words.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct Extent {
    /// The disk block of its first file block; the rest follow it.
    pub start: Word,
    /// Blocks in it, 1 to EXT_MAX.
    pub len: Word,
    /// The commit its first block was written in. A block added later
    /// keeps it, so it never moves later.
    pub birth: Word,
    /// The sum of each block's data: block `i`'s is `sums[i]`, those
    /// from `len` on are 0.
    pub sums: [Word; EXT_MAX],
}

/// An extent without its sums, its fields [`Extent`]'s: what
/// [`extent_ok`] judges, which is all a mount needs, and decoding the sums
/// of every extent at every mount was a cost for nothing.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct ExtentHead {
    pub start: Word,
    pub len: Word,
    pub birth: Word,
}

impl ExtentHead {
    /// The head of a value of `n` words whose first EX_SUMS words are
    /// `w`, or None unless it has 1 to EXT_MAX blocks and exactly a sum
    /// for each: a value this crate wrote always does, so another is
    /// damage. Inlined into from_value, which every write calls: as a call
    /// of its own it cost steps there and grew the file server.
    #[inline]
    pub fn of(w: &[Word], n: usize) -> Option<ExtentHead> {
        if w.len() < EX_SUMS || n < EX_SUMS {
            return None;
        }
        let len = w[EX_LEN];
        // Comparisons, not a range's contains: core's stays a call in
        // the file server, over Word (#222).
        if len < Word::ONE || len > word(EXT_MAX) || n != EX_SUMS + index(len) {
            return None;
        }
        Some(ExtentHead { start: w[EX_START], len, birth: w[EX_BIRTH] })
    }
}

impl Extent {
    /// The extent a value holds, or None unless its head is sound
    /// ([`ExtentHead::of`]).
    pub fn from_value(v: &[Word]) -> Option<Extent> {
        let h = ExtentHead::of(v, v.len())?;
        let mut sums = [Word::ZERO; EXT_MAX];
        sums[..index(h.len)].copy_from_slice(&v[EX_SUMS..]);
        Some(Extent { start: h.start, len: h.len, birth: h.birth, sums })
    }

    /// Its head, for [`extent_ok`].
    pub fn head(&self) -> ExtentHead {
        ExtentHead { start: self.start, len: self.len, birth: self.birth }
    }

    /// Write the value into `out`, EX_SUMS + len words: how many.
    pub fn value(&self, out: &mut [Word; VALUE_MAX]) -> usize {
        let n = EX_SUMS + index(self.len);
        out[EX_START] = self.start;
        out[EX_LEN] = self.len;
        out[EX_BIRTH] = self.birth;
        out[EX_SUMS..n].copy_from_slice(&self.sums[..index(self.len)]);
        n
    }

    /// Cut the value `v` of an extent to its first `keep` blocks, 1 to
    /// len: how many words are left of it. Done in place, for a caller
    /// that holds the value and would need a second buffer's room on the
    /// file server's stack for an [`Extent`].
    pub fn shorten(v: &mut [Word; VALUE_MAX], keep: Word) -> usize {
        v[EX_LEN] = keep;
        EX_SUMS + index(keep)
    }

    /// Its first file block, when it ends before file block `end`.
    pub fn first(&self, end: Word) -> Word {
        end - self.len
    }
}

/// Whether an extent in a leaf sealed at commit `leaf_seq` is sound: born
/// in a commit that has happened by then, and its first and last blocks
/// on the disk (`in_range`). A leaf is rewritten whenever an item in it
/// changes, so none of its extents can be born after its own commit.
pub fn extent_ok(e: &ExtentHead, leaf_seq: Word, in_range: impl Fn(Word) -> bool) -> bool {
    // A damaged start may be near a word's edge: its last block is
    // out of range then, as it was when this added i64s.
    Word::ONE <= e.birth
        && e.birth <= leaf_seq
        && in_range(e.start)
        && e.start.checked_add(e.len - Word::ONE).is_some_and(in_range)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tree::VALUE_MAX;

    fn ws(v: &[i64]) -> std::vec::Vec<Word> {
        v.iter().map(|&x| Word::new(x)).collect()
    }

    fn extent() -> Extent {
        let mut e = Extent { start: Word::new(40), len: Word::new(3), birth: Word::new(7), sums: [Word::ZERO; EXT_MAX] };
        e.sums[..3].copy_from_slice(&ws(&[5, -6, 7]));
        e
    }

    #[test]
    fn a_value_round_trips() {
        let e = extent();
        let mut v = [Word::ZERO; VALUE_MAX];
        let n = e.value(&mut v);
        assert_eq!(n, EX_SUMS + 3);
        let back = Extent::from_value(&v[..n]).unwrap();
        assert_eq!(back, e);
    }

    #[test]
    fn a_value_of_the_wrong_length_or_size_is_refused() {
        assert!(Extent::from_value(&ws(&[40, 3, 7, 0, 0])).is_none()); // 2 sums for 3 blocks
        assert!(Extent::from_value(&ws(&[40, 0, 7])).is_none()); // empty
        let mut v = ws(&[40, EXT_MAX as i64 + 1, 7]);
        v.resize(EX_SUMS + EXT_MAX + 1, Word::ZERO);
        assert!(Extent::from_value(&v).is_none()); // past EXT_MAX
    }

    #[test]
    fn a_head_is_read_from_the_first_words_and_the_length_alone() {
        // A mount reads only the first EX_SUMS words of a value and its
        // length: the head must judge the length as from_value does.
        let e = extent();
        let mut v = [Word::ZERO; VALUE_MAX];
        let n = e.value(&mut v);
        assert_eq!(ExtentHead::of(&v[..EX_SUMS], n), Some(e.head()));
        assert_eq!(ExtentHead::of(&v[..EX_SUMS], n - 1), None); // a sum short
        assert_eq!(ExtentHead::of(&v[..EX_SUMS], n + 1), None); // one too many
        assert_eq!(ExtentHead::of(&v[..2], n), None); // too few words to read it from
    }

    #[test]
    fn birth_after_its_leaf_or_out_of_range_is_not_ok() {
        let e = ExtentHead { start: Word::new(40), len: Word::new(3), birth: Word::new(7) };
        let all = |_: Word| true;
        assert!(extent_ok(&e, Word::new(7), all));
        assert!(!extent_ok(&e, Word::new(6), all));
        assert!(!extent_ok(&ExtentHead { birth: Word::ZERO, ..e }, Word::new(7), all));
        assert!(!extent_ok(&e, Word::new(7), |b| b < Word::new(42)));
    }

    /// A start at a word's edge has its last block past it: not ok, and
    /// no overflow on the way.
    #[test]
    fn a_start_at_a_words_edge_is_not_ok() {
        let e = ExtentHead { start: Word::MAX, len: Word::new(3), birth: Word::new(7) };
        assert!(!extent_ok(&e, Word::new(7), |_| true));
    }
}
