// crates/tryfs/src/key.rs: keys, words compared one by one, a shorter
// key first when it is the start of a longer one. Every key starts with
// an inode number and a kind (K_INODE, K_DIRENT, K_EXTENT, K_INLINE), so
// an inode's records sit together, its own first.
//
// A balanced-ternary word compares as its trits do, most significant
// first, negatives included, so a key is in effect one long trit
// string. A directory entry's key carries its name, three code points
// to a word with the first the most significant (`pack`): code points
// are balanced digits of base 3^9, so names sort as strings and a
// directory reads in name order.
//
// Rust's `Ordering` is a `Trit` here, the result of `<=>`: `Neg` for
// less, `Zero` for equal, `Pos` for greater.

use layout::KEY_MAX;
use layout::NAME_MAX;
use layout::K_INODE;
use layout::K_DIRENT;
use layout::K_EXTENT;
use layout::K_INLINE;

pub const KEY_WORDS: Word = KEY_MAX;
pub const NAME_LEN: Word = NAME_MAX;

#[derive(Copy, Clone, Eq)]
pub struct Key {
    pub len: Word,
    pub w: [Word; KEY_WORDS],
}

impl Key {
    pub const fn empty() -> Key {
        Key { len: 0, w: [0; KEY_WORDS] }
    }

    // The key of inode `ino`'s own record.
    pub fn inode(ino: Word) -> Key {
        let mut k = Key::empty();
        k.w[0] = ino;
        k.w[1] = K_INODE;
        k.len = 2;
        k
    }

    // The key of the extent of inode `ino` that ends at file block `end`
    // (it holds blocks below `end`).
    pub fn extent(ino: Word, end: Word) -> Key {
        let mut k = Key::empty();
        k.w[0] = ino;
        k.w[1] = K_EXTENT;
        k.w[2] = end;
        k.len = 3;
        k
    }

    // The key of inode `ino`'s inline value: after its extents, which a
    // file with one has none of.
    pub fn inline(ino: Word) -> Key {
        let mut k = Key::empty();
        k.w[0] = ino;
        k.w[1] = K_INLINE;
        k.len = 2;
        k
    }

    // The key of directory `dir`'s entry `name`, code points; the first
    // key of its entries with no name.
    pub fn dirent(dir: Word, name: [Tryte]) -> Key {
        let mut k = Key::empty();
        k.w[0] = dir;
        k.w[1] = K_DIRENT;
        let n = pack(name, inout k.w[2..]);
        k.len = 2 + n;
        k
    }

    pub fn ino(self) -> Word {
        self.w[0]
    }

    pub fn kind(self) -> Word {
        self.w[1]
    }

    pub fn words(self) -> [Word] from self {
        self.w[0..self.len]
    }

    // The name of a directory entry's key, as code points, into `out`:
    // how many. The Rust's `name_with`, the same with the caller's own
    // way to split a word (the file server's, one instruction a tryte),
    // takes a closure, which Tryst has not yet (stage 3).
    pub fn name(self, inout out: [Tryte; NAME_LEN]) -> Word {
        unpack(self.w[2..self.len], inout out)
    }
}

// Compare two keys given as words.
pub fn cmp(a: [Word], b: [Word]) -> Trit {
    let n = a.len().min(b.len());
    for i in 0..n {
        if a[i] != b[i] {
            return a[i] <=> b[i];
        }
    }
    a.len() <=> b.len()
}

// Pack code points into words, three to a word, the first the most
// significant, the last word padded with 0: how many words. A tryte is
// 9 trits, so each code point is a shift of 9 from the next.
pub fn pack(name: [Tryte], inout out: [Word]) -> Word {
    let mut n = 0;
    let mut i = 0;
    while i < name.len() {
        let first = name[i] as Word;
        let second = if i + 1 < name.len() { name[i + 1] as Word } else { 0 };
        let third = if i + 2 < name.len() { name[i + 2] as Word } else { 0 };
        out[n] = (((first << 9) + second) << 9) + third;
        n += 1;
        i += 3;
    }
    n
}

// A word's three trytes, low first: its balanced digits of base 3^9.
pub fn trytes(w: Word) -> [Tryte; 3] {
    let (c2, rest) = low(w);
    let (c1, rest) = low(rest);
    let (c0, _) = low(rest);
    [c2, c1, c0]
}

// The tryte at the bottom of `w`, and what is above it. Dropping 9 trits
// rounds to nearest, so what is left below is a tryte.
fn low(w: Word) -> (Tryte, Word) {
    let rest = w >> 9;
    let t = (w - (rest << 9)).to_tryte().expect("tryfs: a word's low trits are not a tryte");
    (t, rest)
}

// Unpack words of a name into code points, stopping at the first 0: how
// many.
pub fn unpack(words: [Word], inout out: [Tryte; NAME_LEN]) -> Word {
    let mut n = 0;
    for i in 0..words.len() {
        let t = trytes(words[i]);
        let cs = [t[2], t[1], t[0]];
        for j in 0..3 {
            if cs[j] == 0 || n == NAME_LEN {
                return n;
            }
            out[n] = cs[j];
            n += 1;
        }
    }
    n
}

// Tests.

const WORD_MAX: Word = 3812798742493;
const TRYTE_MAX: Tryte = 9841;

// A name of the tests, as its code points: the Rust tests' `&str`s,
// held where a list of slices cannot be. A name sorts as a string when
// its unused code points are 0, below every code point it has, so the
// derived order (code point by code point, `c` first) is the strings'.
#[derive(Copy, Clone, Eq, Ord)]
struct Name { c: [Tryte; 4], len: Word }

impl Name {
    fn of(s: [Tryte]) -> Name {
        let mut n = Name { c: [0; 4], len: s.len() };
        for i in 0..s.len() {
            n.c[i] = s[i];
        }
        n
    }

    fn text(self) -> [Tryte] from self {
        self.c[0..self.len]
    }
}

// Insertion sorts, one by the names' own order and one by `cmp` on the
// keys' words: a sort that takes the order as an argument would need a
// closure (stage 3).
fn sort_names(inout a: [Name]) {
    for i in 1..a.len() {
        let mut j = i;
        while j > 0 && a[j] < a[j - 1] {
            let t = a[j];
            a[j] = a[j - 1];
            a[j - 1] = t;
            j -= 1;
        }
    }
}

fn sort_keys(inout a: [Key]) {
    for i in 1..a.len() {
        let mut j = i;
        while j > 0 && cmp(a[j].words(), a[j - 1].words()) == Trit::Neg {
            let t = a[j];
            a[j] = a[j - 1];
            a[j - 1] = t;
            j -= 1;
        }
    }
}

#[test]
fn names_sort_as_strings() {
    // "☃" is U+2603, one tryte (docs/tryst.md section 10).
    let mut names = [
        Name::of("b"), Name::of("a"), Name::of("ab"), Name::of("abc"), Name::of("abcd"),
        Name::of("Z"), Name::of("_x"), Name::of("a.b"), Name::of("zz"), Name::of("☃"),
    ];
    let mut keys = [Key::empty(); 10];
    for i in 0..names.len() {
        keys[i] = Key::dirent(5, names[i].text());
    }
    sort_keys(inout keys[..]);
    sort_names(inout names[..]);
    for i in 0..keys.len() {
        let mut out: [Tryte; NAME_LEN] = [0; NAME_LEN];
        let len = keys[i].name(inout out);
        assert_eq(len, names[i].len);
        for j in 0..len {
            assert_eq(out[j], names[i].c[j]);
        }
    }
}

#[test]
fn an_inode_comes_before_its_entries_and_extents() {
    let i = Key::inode(7);
    let d = Key::dirent(7, "a");
    let e = Key::extent(7, 1);
    let next = Key::inode(8);
    assert_eq(cmp(i.words(), d.words()), Trit::Neg);
    assert_eq(cmp(d.words(), e.words()), Trit::Neg);
    assert_eq(cmp(e.words(), next.words()), Trit::Neg);
    let first = Key::dirent(7, "");
    assert_eq(cmp(first.words(), d.words()), Trit::Neg);
}

#[test]
fn the_longest_name_fits_a_key() {
    let long: [Tryte; NAME_LEN] = [0x2603; NAME_LEN];
    let k = Key::dirent(1, long[..]);
    assert_eq(k.len, KEY_WORDS);
    let mut out: [Tryte; NAME_LEN] = [0; NAME_LEN];
    assert_eq(k.name(inout out), NAME_LEN);
    assert(out == long);
}

// Order at a word's edges, as numbers, and a prefix first.
#[test]
fn keys_compare_at_a_words_edges() {
    let w = WORD_MAX;
    let ws = [-w, -1, 0, 1, w];
    for i in 0..ws.len() {
        for j in 0..ws.len() {
            assert_eq(cmp(ws[i..i + 1], ws[j..j + 1]), i <=> j);
        }
    }
    assert_eq(cmp([1][..], [1, -w][..]), Trit::Neg);
    assert_eq(cmp([1, -w][..], [1][..]), Trit::Pos);
    assert_eq(cmp(ws[0..0], [-w][..]), Trit::Neg);
    assert_eq(cmp([w, -w][..], [w, -w][..]), Trit::Zero);
}

// `name` packed and unpacked again comes back whole.
fn round_trip(name: [Tryte]) {
    let mut out = [0; KEY_WORDS];
    let words = pack(name, inout out[..]);
    let mut back: [Tryte; NAME_LEN] = [0; NAME_LEN];
    let len = unpack(out[0..words], inout back);
    assert_eq(len, name.len());
    for i in 0..len {
        assert_eq(back[i], name[i]);
    }
}

// The largest and smallest trytes pack to the words they always did,
// and come back out, negatives included.
#[test]
fn trytes_pack_and_unpack_at_the_edges() {
    let t = TRYTE_MAX;
    let one: Tryte = 1;
    let mut out = [0; KEY_WORDS];
    assert_eq(pack([t, -t, one][..], inout out[..]), 1);
    assert_eq(out[0], 3812411331847);
    assert_eq(pack([-t, t, -one][..], inout out[..]), 1);
    assert_eq(out[0], -3812411331847);
    assert_eq(pack([one][..], inout out[..]), 1);
    assert_eq(out[0], 387420489);
    assert(trytes(WORD_MAX) == [t, t, t]);
    assert(trytes(-WORD_MAX) == [-t, -t, -t]);
    assert(trytes(-1) == [-one, 0, 0]);
    assert(trytes(0) == [0, 0, 0]);
    let long: [Tryte; NAME_LEN] = [-t; NAME_LEN];
    let five: Tryte = 5;
    round_trip([t, -t, one][..]);
    round_trip([-t, t, -one][..]);
    round_trip([one][..]);
    round_trip([-one, -one, -one, five][..]);
    round_trip(long[..]);
}
