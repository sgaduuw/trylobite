//! When a log's files are rotated, and which are renamed and deleted.
//! `current` is written; `1` is the newest rotated file, and higher
//! numbers are older.

use alloc::vec::Vec;
use trynum::Word;

const DAY: Word = Word::new(86_400);
const KIB: Word = Word::new(1024);

/// The number of a rotated file by its name: digits with no leading 0. A
/// name logd did not give is None, and is left alone.
pub fn number_of(name: &str) -> Option<Word> {
    let plain = (1..=6).contains(&name.len()) && !name.starts_with('0') && name.bytes().all(|c| c.is_ascii_digit());
    plain.then(|| name.bytes().fold(Word::ZERO, |n, c| n * Word::new(10) + Word::from(c - b'0')))
}

/// Whether `current`, holding `held` bytes, is rotated before `more` go
/// in, with a limit of `size` KiB. Never when empty: a line longer than
/// the limit has to go somewhere.
pub fn due(held: Word, more: Word, size: Word) -> bool {
    held > Word::ZERO && held + more > size * KIB
}

/// The rotated files to rename to the number above, in this order, before
/// `current` becomes `1`: those from 1 up to the first number with no
/// file, highest first. No rename then lands on a file, which the file
/// server would refuse while anyone reads it, and one that stopped part
/// way is made good by the next.
pub fn to_shift(have: &[Word]) -> Vec<Word> {
    let mut run = Vec::new();
    let mut n = Word::ONE;
    while have.contains(&n) {
        run.push(n);
        n = n + Word::ONE;
    }
    run.reverse();
    run
}

/// Whether the rotated file `number`, last written at `modified`, goes:
/// past `keep`, or older than `age` days (0 is no limit).
pub fn expired(number: Word, modified: Word, now: Word, keep: Word, age: Word) -> bool {
    number > keep || (age > Word::ZERO && now - modified > age * DAY)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn w(n: i64) -> Word {
        Word::new(n)
    }

    #[test]
    fn numbers_logd_gives() {
        assert_eq!(number_of("1"), Some(w(1)));
        assert_eq!(number_of("243"), Some(w(243)));
        for other in ["current", "", "0", "01", "1.z", "-1", "+1", "1234567", "１"] {
            assert_eq!(number_of(other), None, "{other}");
        }
    }

    #[test]
    fn due_when_the_limit_would_be_passed() {
        assert!(!due(w(1000), w(24), w(1)));
        assert!(due(w(1000), w(25), w(1)));
        assert!(!due(w(0), w(4000), w(1)));
    }

    #[test]
    fn age_and_count() {
        let now = w(100 * 86_400);
        let old = w(90 * 86_400);
        assert!(!expired(w(4), old, now, w(4), w(0)));
        assert!(expired(w(5), old, now, w(4), w(0)));
        assert!(!expired(w(1), old, now, w(4), w(10))); // ten days exactly
        assert!(expired(w(1), old - w(1), now, w(4), w(10)));
        assert!(!expired(w(1), now, old, w(4), w(1))); // the clock went back
    }

    /// A log's directory: the number and content of each file, `current`
    /// being 0. A rename onto a file is refused, as when it is open.
    struct Dir(Vec<(Word, usize)>);

    impl Dir {
        fn rename(&mut self, from: Word, to: Word) {
            assert!(!self.0.iter().any(|f| f.0 == to), "onto a file");
            self.0.iter_mut().find(|f| f.0 == from).unwrap().0 = to;
        }

        /// Rotate, stopping after `steps`; `busy` is the content of a
        /// file someone reads, which is not deleted. Whether it finished.
        fn rotate(&mut self, keep: Word, busy: Option<usize>, mut steps: usize) -> bool {
            let mut step = || {
                steps = steps.wrapping_sub(1);
                steps != usize::MAX
            };
            let have: Vec<Word> = self.0.iter().map(|f| f.0).filter(|&n| n > w(0)).collect();
            for n in to_shift(&have) {
                if !step() {
                    return false;
                }
                self.rename(n, n + w(1));
            }
            if !step() {
                return false;
            }
            self.rename(w(0), w(1));
            self.0.retain(|&(n, what)| !expired(n, w(0), w(0), keep, w(0)) || Some(what) == busy);
            true
        }

        /// Contents, newest first.
        fn contents(&self) -> Vec<usize> {
            let mut all = self.0.clone();
            all.sort_unstable_by_key(|f| f.0);
            all.iter().map(|f| f.1).collect()
        }
    }

    const ALL: usize = 1000;

    #[test]
    fn the_newest_are_kept_in_order() {
        let mut dir = Dir(Vec::new());
        for i in 1..=10 {
            dir.0.push((w(0), i));
            assert!(dir.rotate(w(4), None, ALL));
        }
        assert_eq!(dir.contents(), [10, 9, 8, 7]);
        // keep lowered: the next rotation leaves that many.
        dir.0.push((w(0), 11));
        dir.rotate(w(2), None, ALL);
        assert_eq!(dir.contents(), [11, 10]);
    }

    #[test]
    fn a_file_being_read_stops_nothing_and_goes_once_it_is_free() {
        let mut dir = Dir(Vec::new());
        for i in 1..=9 {
            dir.0.push((w(0), i));
            assert!(dir.rotate(w(3), Some(2), ALL));
        }
        assert_eq!(dir.contents(), [9, 8, 7, 2]);
        dir.0.push((w(0), 10));
        dir.rotate(w(3), None, ALL);
        assert_eq!(dir.contents(), [10, 9, 8]);
    }

    #[test]
    fn a_rotation_cut_short_loses_nothing() {
        for stop in 0..=4 {
            let mut dir = Dir((0..=4).map(|n| (w(n), 5 - n as usize)).collect());
            assert!(!dir.rotate(w(4), None, stop), "{stop} was not short");
            assert_eq!(dir.contents(), [5, 4, 3, 2, 1], "after {stop}");
            assert!(dir.rotate(w(4), None, ALL));
            assert_eq!(dir.contents(), [5, 4, 3, 2], "after {stop} and again");
        }
    }
}
