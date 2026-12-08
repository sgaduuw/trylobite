//! The sums that tell a damaged block from a good one: the superblock and
//! every node carry one, worked out over their words as
//! `s = s * FS_SUM_RADIX + w` from 0, kept within a word's range as a
//! 27-trit register would keep it, by adding or taking away 3^27. Two
//! is a unit modulo 3^27, so every word counts, wherever it is.

use trynum::Word;

/// The sum so far, `s`, with one more word `w`: `2s + w` wrapped into a
/// word, two `wadd`s on detrytus. Wrapping is the algorithm, so it must
/// not abort where a debug build checks `+` for overflow.
#[inline]
pub fn step(s: Word, w: Word) -> Word {
    s.wrapping_add(s).wrapping_add(w)
}

#[cfg(test)]
mod tests {
    use super::*;

    const WORD_MAX: i64 = 3_812_798_742_493;
    /// 3^27: the range a word wraps in.
    const WRAP: i64 = 2 * WORD_MAX + 1;

    fn step(s: i64, w: i64) -> i64 {
        super::step(Word::new(s), Word::new(w)).to_i64()
    }

    #[test]
    fn stays_within_a_word() {
        let mut s = 0;
        for w in [WORD_MAX, WORD_MAX, -WORD_MAX, 7, WORD_MAX, WORD_MAX, WORD_MAX] {
            s = step(s, w);
            assert!((-WORD_MAX..=WORD_MAX).contains(&s));
        }
    }

    /// Sums of fixed sequences, wrapping included, as constants. They come
    /// from the Python model in tools/fs.py (`superblock_sum`'s loop), not
    /// from `step`, so a change to the sum's result fails here however it
    /// is written: every node and superblock on every disk carries one.
    #[test]
    fn sums_are_what_they_always_were() {
        let sum = |ws: &[i64]| ws.iter().fold(0, |s, &w| step(s, w));
        let w = WORD_MAX;
        assert_eq!(sum(&[w, w, -w, 7, w, w, w]), -3_812_798_742_481);
        let b: std::vec::Vec<i64> = (0..6561).map(|i| i * 7919 % 1000 - 500).collect();
        assert_eq!(sum(&b), -3_450_761_376_034);
        let c: std::vec::Vec<i64> = (0..100).map(|i| if i % 2 == 0 { w } else { -w }).collect();
        assert_eq!(sum(&c), -2_624_131_546_294);
        assert_eq!(sum(&[-w; 30]), -3_812_261_871_582);
        let e: std::vec::Vec<i64> = (0..6561).map(|i| i * 123_456_789_012 % WRAP - w).collect();
        assert_eq!(sum(&e), 1_998_873_675_254);
    }

    #[test]
    fn notices_one_changed_word_anywhere() {
        let words: std::vec::Vec<i64> = (0..6561).map(|i| i * 7919 % 1000 - 500).collect();
        let sum = |ws: &[i64]| ws.iter().fold(0, |s, &w| step(s, w));
        let good = sum(&words);
        for at in [0, 1, 3279, 6560] {
            let mut bad = words.clone();
            bad[at] += 1;
            assert_ne!(sum(&bad), good, "a change at word {at} went unnoticed");
        }
    }
}
