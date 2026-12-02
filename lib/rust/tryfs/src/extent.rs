//! An extent's value: where a run of a file's blocks is on the disk, the
//! commit that wrote its first block (its birth) and a sum for each
//! block. [`Extent`] is the one reader and writer of the words, and
//! [`extent_ok`] the one test of a sound one, for mount and the checker
//! both: whoever builds an extent and whoever accepts it share one
//! predicate, since two would drift.

use crate::layout::*;
use crate::tree::VALUE_MAX;

/// An extent, as its value's words.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Extent {
    /// The disk block of its first file block; the rest follow it.
    pub start: i64,
    /// Blocks in it, 1 to EXT_MAX.
    pub len: i64,
    /// The commit its first block was written in. A block added later
    /// keeps it, so it never moves later.
    pub birth: i64,
    /// The sum of each block's data: block `i`'s is `sums[i]`, those
    /// from `len` on are 0.
    pub sums: [i64; EXT_MAX as usize],
}

impl Extent {
    /// The extent a value holds, or None unless it has 1 to EXT_MAX
    /// blocks and exactly a sum for each: a value this crate wrote
    /// always does, so another is damage.
    pub fn from_value(v: &[i64]) -> Option<Extent> {
        if v.len() < EX_SUMS as usize {
            return None;
        }
        let len = v[EX_LEN as usize];
        if !(1..=EXT_MAX).contains(&len) || v.len() != EX_SUMS as usize + len as usize {
            return None;
        }
        let mut sums = [0; EXT_MAX as usize];
        sums[..len as usize].copy_from_slice(&v[EX_SUMS as usize..]);
        Some(Extent { start: v[EX_START as usize], len, birth: v[EX_BIRTH as usize], sums })
    }

    /// Write the value into `out`, EX_SUMS + len words: how many.
    pub fn value(&self, out: &mut [i64; VALUE_MAX]) -> usize {
        let n = EX_SUMS as usize + self.len as usize;
        out[EX_START as usize] = self.start;
        out[EX_LEN as usize] = self.len;
        out[EX_BIRTH as usize] = self.birth;
        out[EX_SUMS as usize..n].copy_from_slice(&self.sums[..self.len as usize]);
        n
    }

    /// Cut the value `v` of an extent to its first `keep` blocks, 1 to
    /// len: how many words are left of it. Done in place, for a caller
    /// that holds the value and would need a second buffer's room on the
    /// file server's stack for an [`Extent`].
    pub fn shorten(v: &mut [i64; VALUE_MAX], keep: i64) -> usize {
        v[EX_LEN as usize] = keep;
        EX_SUMS as usize + keep as usize
    }

    /// Its first file block, when it ends before file block `end`.
    pub fn first(&self, end: i64) -> i64 {
        end - self.len
    }
}

/// Whether an extent in a leaf sealed at commit `leaf_seq` is sound: born
/// in a commit that has happened by then, and its first and last blocks
/// on the disk (`in_range`). A leaf is rewritten whenever an item in it
/// changes, so none of its extents can be born after its own commit.
pub fn extent_ok(e: &Extent, leaf_seq: i64, in_range: impl Fn(i64) -> bool) -> bool {
    (1..=leaf_seq).contains(&e.birth) && in_range(e.start) && in_range(e.start + e.len - 1)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tree::VALUE_MAX;

    #[test]
    fn a_value_round_trips() {
        let mut e = Extent { start: 40, len: 3, birth: 7, sums: [0; EXT_MAX as usize] };
        e.sums[..3].copy_from_slice(&[5, -6, 7]);
        let mut v = [0; VALUE_MAX];
        let n = e.value(&mut v);
        assert_eq!(n, EX_SUMS as usize + 3);
        let back = Extent::from_value(&v[..n]).unwrap();
        assert_eq!((back.start, back.len, back.birth, &back.sums[..3]), (40, 3, 7, &[5, -6, 7][..]));
    }

    #[test]
    fn a_value_of_the_wrong_length_or_size_is_refused() {
        assert!(Extent::from_value(&[40, 3, 7, 0, 0]).is_none()); // 2 sums for 3 blocks
        assert!(Extent::from_value(&[40, 0, 7]).is_none()); // empty
        let mut v = std::vec![40, EXT_MAX + 1, 7];
        v.resize(EX_SUMS as usize + EXT_MAX as usize + 1, 0);
        assert!(Extent::from_value(&v).is_none()); // past EXT_MAX
    }

    #[test]
    fn birth_after_its_leaf_or_out_of_range_is_not_ok() {
        let e = Extent { start: 40, len: 3, birth: 7, sums: [0; EXT_MAX as usize] };
        let all = |_: i64| true;
        assert!(extent_ok(&e, 7, all));
        assert!(!extent_ok(&e, 6, all));
        assert!(!extent_ok(&Extent { birth: 0, ..e }, 7, all));
        assert!(!extent_ok(&e, 7, |b| b < 42));
    }
}
