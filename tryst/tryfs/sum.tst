// crates/tryfs/src/sum.rs: the sums that tell a damaged block from a
// good one. The superblock and every node carry one, worked out over
// their words as `s = s * FS_SUM_RADIX + w` from 0, kept within a
// word's range as a 27-trit register would keep it, by adding or taking
// away 3^27. Two is a unit modulo 3^27, so every word counts, wherever
// it is.

// The sum so far, `s`, with one more word `w`: `2s + w` wrapped into a
// word, two `wadd`s. Wrapping is the algorithm, so it must not trap
// where a test build checks `+` for overflow (docs/tryst.md section 21).
pub fn step(s: Word, w: Word) -> Word {
    s.wrapping_add(s).wrapping_add(w)
}

// Tests.

const WORD_MAX: Word = 3812798742493;
// 3^27: the range a word wraps in, past a word itself.
const WRAP: DWord = 2 * (WORD_MAX as DWord) + 1;
// The length of the long sequences, a block's words.
const LONG: Word = 6561;

fn sum(ws: [Word]) -> Word {
    let mut s = 0;
    for i in 0..ws.len() {
        s = step(s, ws[i]);
    }
    s
}

// The Rust tests' `(0..6561).map(|i| i * 7919 % 1000 - 500)`.
fn mixed() -> [Word; LONG] {
    let mut ws = [0; LONG];
    for i in 0..LONG {
        ws[i] = i * 7919 % 1000 - 500;
    }
    ws
}

#[test]
fn stays_within_a_word() {
    let ws = [WORD_MAX, WORD_MAX, -WORD_MAX, 7, WORD_MAX, WORD_MAX, WORD_MAX];
    let mut s = 0;
    for i in 0..ws.len() {
        s = step(s, ws[i]);
        assert(-WORD_MAX <= s && s <= WORD_MAX);
    }
}

// Sums of fixed sequences, wrapping included, as constants. They come
// from the Python model in tools/fs.py (`superblock_sum`'s loop), not
// from `step`, so a change to the sum's result fails here however it is
// written: every node and superblock on every disk carries one.
#[test]
fn sums_are_what_they_always_were() {
    let w = WORD_MAX;
    assert_eq(sum([w, w, -w, 7, w, w, w][..]), -3812798742481);
    let b = mixed();
    assert_eq(sum(b[..]), -3450761376034);
    let mut c = [0; 100];
    for i in 0..100 {
        c[i] = if i % 2 == 0 { w } else { -w };
    }
    assert_eq(sum(c[..]), -2624131546294);
    assert_eq(sum([-w; 30][..]), -3812261871582);
    // i * 123,456,789,012 is past a word from i = 31 on: worked out in
    // DWords, as the Rust worked it out in i64s.
    let mut e = [0; LONG];
    for i in 0..LONG {
        e[i] = ((i as DWord) * 123456789012 % WRAP - (w as DWord)) as Word;
    }
    assert_eq(sum(e[..]), 1998873675254);
}

#[test]
fn notices_one_changed_word_anywhere() {
    let words = mixed();
    let good = sum(words[..]);
    let at = [0, 1, 3279, 6560];
    for k in 0..at.len() {
        let mut bad = words;
        bad[at[k]] += 1;
        assert(sum(bad[..]) != good);
    }
}
