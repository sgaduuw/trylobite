//! Keys: words compared one by one, a shorter key first when it is the
//! start of a longer one. Every key starts with an inode number and a
//! kind (K_INODE, K_DIRENT, K_EXTENT, K_INLINE), so an inode's records
//! sit together, its own first.
//!
//! A balanced-ternary word compares as its trits do, most significant
//! first, negatives included, so a key is in effect one long trit
//! string. A directory entry's key carries its name, three code points
//! to a word with the first the most significant ([`pack`]): code
//! points are balanced digits of base 3^9, so names sort as strings and
//! a directory reads in name order.

use core::cmp::Ordering;

use trynum::{Tryte, Word};

use crate::consts::*;

pub const KEY_WORDS: usize = KEY_MAX;
pub const NAME_LEN: usize = NAME_MAX;

#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct Key {
    pub len: usize,
    pub w: [Word; KEY_WORDS],
}

impl Key {
    pub const fn empty() -> Key {
        Key { len: 0, w: [Word::ZERO; KEY_WORDS] }
    }

    /// The key of inode `ino`'s own record.
    pub fn inode(ino: Word) -> Key {
        let mut k = Key::empty();
        k.w[0] = ino;
        k.w[1] = K_INODE;
        k.len = 2;
        k
    }

    /// The key of the extent of inode `ino` that ends at file block
    /// `end` (it holds blocks below `end`).
    pub fn extent(ino: Word, end: Word) -> Key {
        let mut k = Key::empty();
        k.w[0] = ino;
        k.w[1] = K_EXTENT;
        k.w[2] = end;
        k.len = 3;
        k
    }

    /// The key of inode `ino`'s inline value: after its extents, which a
    /// file with one has none of.
    pub fn inline(ino: Word) -> Key {
        let mut k = Key::empty();
        k.w[0] = ino;
        k.w[1] = K_INLINE;
        k.len = 2;
        k
    }

    /// The key of directory `dir`'s entry `name`, code points; the first
    /// key of its entries with no name.
    pub fn dirent(dir: Word, name: &[Tryte]) -> Key {
        let mut k = Key::empty();
        k.w[0] = dir;
        k.w[1] = K_DIRENT;
        k.len = 2 + pack(name, &mut k.w[2..]);
        k
    }

    pub fn ino(&self) -> Word {
        self.w[0]
    }

    pub fn kind(&self) -> Word {
        self.w[1]
    }

    pub fn words(&self) -> &[Word] {
        &self.w[..self.len]
    }

    /// The name of a directory entry's key, as code points, into `out`:
    /// how many.
    pub fn name(&self, out: &mut [Tryte; NAME_LEN]) -> usize {
        unpack(&self.w[2..self.len], out, trytes)
    }

    /// The same, splitting each word with `split` (see [`trytes`]).
    pub fn name_with(&self, out: &mut [Tryte; NAME_LEN], split: impl Fn(Word) -> [Tryte; 3]) -> usize {
        unpack(&self.w[2..self.len], out, split)
    }
}

/// Compare two keys given as words.
pub fn cmp(a: &[Word], b: &[Word]) -> Ordering {
    let n = a.len().min(b.len());
    for i in 0..n {
        if a[i] != b[i] {
            return a[i].cmp(&b[i]);
        }
    }
    a.len().cmp(&b.len())
}

/// Pack code points into words, three to a word, the first the most
/// significant, the last word padded with 0: how many words. A tryte is
/// 9 trits, so each code point is a shift of 9 from the next.
pub fn pack(name: &[Tryte], out: &mut [Word]) -> usize {
    let mut n = 0;
    for c in name.chunks(3) {
        let t = |k: usize| c.get(k).map_or(Word::ZERO, |&t| Word::from(t));
        out[n] = (t(0).shl_trits(9) + t(1)).shl_trits(9) + t(2);
        n += 1;
    }
    n
}

/// A word's three trytes, low first: its balanced digits of base 3^9.
/// The file server reads them with one instruction each instead
/// (Key::name_with).
pub fn trytes(w: Word) -> [Tryte; 3] {
    let (c2, rest) = low(w);
    let (c1, rest) = low(rest);
    let (c0, _) = low(rest);
    [c2, c1, c0]
}

/// The tryte at the bottom of `w`, and what is above it. Dropping 9
/// trits rounds to nearest, so what is left below is a tryte.
fn low(w: Word) -> (Tryte, Word) {
    let rest = w.shr_trits(9);
    let t = Tryte::try_from_word(w - rest.shl_trits(9)).expect("tryfs: a word's low trits are not a tryte");
    (t, rest)
}

/// Unpack words of a name into code points, stopping at the first 0:
/// how many.
pub fn unpack(words: &[Word], out: &mut [Tryte; NAME_LEN], split: impl Fn(Word) -> [Tryte; 3]) -> usize {
    let mut n = 0;
    // By index, not by iterator: core's iterators over a slice of words
    // and an array of trytes stayed calls in the file server (#222).
    for i in 0..words.len() {
        let [c2, c1, c0] = split(words[i]);
        let cs = [c0, c1, c2];
        for j in 0..cs.len() {
            if cs[j] == Tryte::ZERO || n == NAME_LEN {
                return n;
            }
            out[n] = cs[j];
            n += 1;
        }
    }
    n
}

#[cfg(test)]
mod tests {
    use super::*;

    fn name(s: &str) -> std::vec::Vec<Tryte> {
        s.chars().map(|c| Tryte::new(c as i32)).collect()
    }

    #[test]
    fn names_sort_as_strings() {
        let mut names = ["b", "a", "ab", "abc", "abcd", "Z", "_x", "a.b", "zz", "\u{2603}"];
        let mut keys: std::vec::Vec<Key> = names.iter().map(|n| Key::dirent(Word::new(5), &name(n))).collect();
        keys.sort_by(|a, b| cmp(a.words(), b.words()));
        names.sort();
        for (k, n) in keys.iter().zip(names) {
            let mut out = [Tryte::ZERO; NAME_LEN];
            let len = k.name(&mut out);
            assert_eq!(&out[..len], &name(n)[..]);
        }
    }

    #[test]
    fn an_inode_comes_before_its_entries_and_extents() {
        let i = Key::inode(Word::new(7));
        let d = Key::dirent(Word::new(7), &name("a"));
        let e = Key::extent(Word::new(7), Word::ONE);
        let next = Key::inode(Word::new(8));
        assert_eq!(cmp(i.words(), d.words()), Ordering::Less);
        assert_eq!(cmp(d.words(), e.words()), Ordering::Less);
        assert_eq!(cmp(e.words(), next.words()), Ordering::Less);
        assert_eq!(cmp(Key::dirent(Word::new(7), &[]).words(), d.words()), Ordering::Less);
    }

    #[test]
    fn the_longest_name_fits_a_key() {
        let long = std::vec![Tryte::new(0x2603); NAME_LEN];
        let k = Key::dirent(Word::ONE, &long);
        assert_eq!(k.len, KEY_WORDS);
        let mut out = [Tryte::ZERO; NAME_LEN];
        assert_eq!(k.name(&mut out), NAME_LEN);
        assert_eq!(&out[..], &long[..]);
    }

    /// Order at a word's edges, as numbers, and a prefix first.
    #[test]
    fn keys_compare_at_a_words_edges() {
        let w = Word::MAX;
        let ws = [-w, -Word::ONE, Word::ZERO, Word::ONE, w];
        for (i, a) in ws.iter().enumerate() {
            for (j, b) in ws.iter().enumerate() {
                assert_eq!(cmp(&[*a], &[*b]), i.cmp(&j), "{a:?} against {b:?}");
            }
        }
        assert_eq!(cmp(&[Word::ONE], &[Word::ONE, -w]), Ordering::Less);
        assert_eq!(cmp(&[Word::ONE, -w], &[Word::ONE]), Ordering::Greater);
        assert_eq!(cmp(&[], &[-w]), Ordering::Less);
        assert_eq!(cmp(&[w, -w], &[w, -w]), Ordering::Equal);
    }

    /// The largest and smallest trytes pack to the words they always
    /// did, and come back out, negatives included.
    #[test]
    fn trytes_pack_and_unpack_at_the_edges() {
        let t = Tryte::MAX; // 9841
        let one = Tryte::ONE;
        let mut out = [Word::ZERO; KEY_WORDS];
        assert_eq!(pack(&[t, -t, one], &mut out), 1);
        assert_eq!(out[0], Word::new(3_812_411_331_847));
        assert_eq!(pack(&[-t, t, -one], &mut out), 1);
        assert_eq!(out[0], Word::new(-3_812_411_331_847));
        assert_eq!(pack(&[one], &mut out), 1);
        assert_eq!(out[0], Word::new(387_420_489));
        assert_eq!(trytes(Word::MAX), [t, t, t]);
        assert_eq!(trytes(-Word::MAX), [-t, -t, -t]);
        assert_eq!(trytes(-Word::ONE), [-one, Tryte::ZERO, Tryte::ZERO]);
        assert_eq!(trytes(Word::ZERO), [Tryte::ZERO; 3]);
        let long = std::vec![-t; NAME_LEN];
        let five = Tryte::new(5);
        let names: [&[Tryte]; 5] = [&[t, -t, one], &[-t, t, -one], &[one], &[-one, -one, -one, five], &long];
        for n in names {
            let words = pack(n, &mut out);
            let mut back = [Tryte::ZERO; NAME_LEN];
            let len = unpack(&out[..words], &mut back, trytes);
            assert_eq!(&back[..len], n);
        }
    }
}
