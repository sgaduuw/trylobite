// crates/tryfs/src/node.rs: one node of the tree, in a slot: its header
// (NODE_MAGIC, N_LEVEL, N_COUNT, N_USED, N_SEQ, N_SUM), then its items
// one after another in key order from word N_ITEMS, each [klen, vlen,
// key..., value...]. An item is found by its position: the word it
// starts at.
//
// The Rust reads a count or a length through `index`, a usize; here
// every one is a Word, and an index made of a bad one is refused by
// Tryst's indexing (docs/tryst.md section 4). verify judges them first,
// as whole words, before any of them indexes.

use layout::BLOCK_WORDS;
use layout::NODE_MAGIC;
use layout::N_LEVEL;
use layout::N_COUNT;
use layout::N_USED;
use layout::N_SEQ;
use layout::N_SUM;
use layout::N_ITEMS;
use layout::IT_KLEN;
use layout::IT_VLEN;
use layout::IT_KEY;
use layout::E_IO;
use key::KEY_WORDS;
use key::Key;
use store::Store;

pub const ITEMS: Word = N_ITEMS;
// Words the items may take.
pub const ROOM: Word = BLOCK_WORDS - ITEMS;

pub fn level[S: Store](st: S, s: Word) -> Word {
    st.word(s, N_LEVEL)
}

pub fn count[S: Store](st: S, s: Word) -> Word {
    st.word(s, N_COUNT)
}

pub fn used[S: Store](st: S, s: Word) -> Word {
    st.word(s, N_USED)
}

// Where the items end.
pub fn end[S: Store](st: S, s: Word) -> Word {
    ITEMS + used(st, s)
}

pub fn klen[S: Store](st: S, s: Word, pos: Word) -> Word {
    st.word(s, pos + IT_KLEN)
}

pub fn vlen[S: Store](st: S, s: Word, pos: Word) -> Word {
    st.word(s, pos + IT_VLEN)
}

// Words the item at `pos` takes.
pub fn size[S: Store](st: S, s: Word, pos: Word) -> Word {
    IT_KEY + klen(st, s, pos) + vlen(st, s, pos)
}

// Where the item at `pos`'s value starts.
pub fn value_at[S: Store](st: S, s: Word, pos: Word) -> Word {
    pos + IT_KEY + klen(st, s, pos)
}

// Word `i` of the value of the item at `pos`.
pub fn value[S: Store](st: S, s: Word, pos: Word, i: Word) -> Word {
    st.word(s, value_at(st, s, pos) + i)
}

// The key of the item at `pos`.
pub fn key[S: Store](st: S, s: Word, pos: Word) -> Key {
    let mut k = Key::empty();
    key_into(st, s, pos, inout k);
    k
}

// The same, into `k`, whose words past its length are left as they were.
pub fn key_into[S: Store](st: S, s: Word, pos: Word, inout k: Key) {
    let n = klen(st, s, pos).min(KEY_WORDS);
    for i in 0..n {
        k.w[i] = st.word(s, pos + IT_KEY + i);
    }
    k.len = n;
}

// Compare the key of the item at `pos` with `k`.
pub fn cmp_key[S: Store](st: S, s: Word, pos: Word, k: [Word]) -> Trit {
    let n = klen(st, s, pos);
    let at = pos + IT_KEY;
    for i in 0..n.min(k.len()) {
        let w = st.word(s, at + i);
        if w != k[i] {
            return w <=> k[i];
        }
    }
    n <=> k.len()
}

// In a leaf: the position of the first item whose key is `k` or more
// (more than `k` when `strict`), or where the items end, and whether
// that item's key is `k`.
pub fn find[S: Store](st: S, s: Word, k: [Word], strict: bool) -> (Word, bool) {
    find_from(st, s, ITEMS, k, strict)
}

// find's answer, the walk starting at `at`: ITEMS or the position of an
// item, as where an earlier search in the leaf ended (one at or past the
// end is taken as ITEMS). Items are in key order, so those before `at`
// are less than the item at `at`; when that item is no more than `k`,
// they are less than `k` too, and skipped. When it is more, the walk
// starts again from the first item: the answer is find's whatever `at`
// is.
pub fn find_from[S: Store](st: S, s: Word, at: Word, k: [Word], strict: bool) -> (Word, bool) {
    if let Some(found) = st.find(s, at, k, strict) {
        return found;
    }
    let end = end(st, s);
    // A start at or past the end is from the first item, as fs_find has it.
    let mut start = if at < end { at } else { ITEMS };
    let mut pos = start;
    while pos < end {
        // Most items differ from k in their first word, their inode: a
        // leaf is searched a word an item until the inode is k's.
        let kl = klen(st, s, pos);
        let o = if k.len() > 0 && kl > 0 {
            match st.word(s, pos + IT_KEY) <=> k[0] {
                Trit::Zero => cmp_key(st, s, pos, k),
                o => o,
            }
        } else {
            cmp_key(st, s, pos, k)
        };
        match o {
            Trit::Neg => {}
            Trit::Zero => {
                if !strict {
                    return (pos, true);
                }
            }
            Trit::Pos => {
                if pos == start && start != ITEMS {
                    // The first item looked at is past k already: so may
                    // be some before it.
                    start = ITEMS;
                    pos = ITEMS;
                    continue;
                }
                return (pos, false);
            }
        }
        pos += IT_KEY + kl + vlen(st, s, pos);
    }
    (end, false)
}

// In an inner node: the position of the item whose child holds `k` (the
// last whose key is `k` or less, or the first), and of the item after
// it, if there is one.
pub fn child_for[S: Store](st: S, s: Word, k: [Word]) -> (Word, Option[Word]) {
    let end = end(st, s);
    let mut pos = ITEMS;
    loop {
        let next = pos + size(st, s, pos);
        if next >= end {
            return (pos, None);
        }
        if cmp_key(st, s, next, k) == Trit::Pos {
            return (pos, Some(next));
        }
        pos = next;
    }
}

// Room for an item of key `k` and `vlen` words of value?
pub fn fits[S: Store](st: S, s: Word, k: Key, vlen: Word) -> bool {
    has_room(st, s, IT_KEY + k.len + vlen)
}

// Room for `words` more words of items?
pub fn has_room[S: Store](st: S, s: Word, words: Word) -> bool {
    used(st, s) + words <= ROOM
}

// Put an item at `pos`, moving those after it along; the caller has made
// sure it fits.
pub fn insert[S: Store](inout st: S, s: Word, pos: Word, k: Key, v: [Word]) {
    place(inout st, s, pos, k, v.len(), v, false);
}

// The same with a value of `vlen` zeros: an inline value, too long to
// build on the stack first, which its caller then writes in place.
pub fn insert_zeroed[S: Store](inout st: S, s: Word, pos: Word, k: Key, vlen: Word) {
    let none: [Word; 1] = [0];
    place(inout st, s, pos, k, vlen, none[0..0], true);
}

// Put an item of `vlen` words of value at `pos`: `v`'s, or with `zeros`
// zeros. The Rust takes `Option<&[Word]>`, None for zeros; a slice
// cannot be a type argument in Tryst (docs/tryst.md section 13), so a
// flag says which, and `v` is not read with it.
fn place[S: Store](inout st: S, s: Word, pos: Word, k: Key, vlen: Word, v: [Word], zeros: bool) {
    let size = IT_KEY + k.len + vlen;
    let end = end(st, s);
    st.item_added(s, pos, size);
    st.move_words(s, pos, pos + size, end - pos);
    st.set_word(s, pos + IT_KLEN, k.len);
    st.set_word(s, pos + IT_VLEN, vlen);
    for i in 0..k.len {
        st.set_word(s, pos + IT_KEY + i, k.w[i]);
    }
    let at = pos + IT_KEY + k.len;
    for i in 0..vlen {
        // The words moved along are still there: a zero value is written.
        let w = if zeros { 0 } else { v[i] };
        st.set_word(s, at + i, w);
    }
    let n = count(st, s) + 1;
    st.set_word(s, N_COUNT, n);
    let u = used(st, s) + size;
    st.set_word(s, N_USED, u);
}

// Make the value of the item at `pos` `vlen` words, moving the items
// after it along: the words it keeps stay, new ones are zero. The caller
// has made sure a growth fits. (`want` is the Rust's `vlen`, which here
// would hide the function of that name.)
pub fn resize[S: Store](inout st: S, s: Word, pos: Word, want: Word) {
    let old = vlen(st, s, pos);
    let end = end(st, s);
    let size = size(st, s, pos);
    st.item_resized(s, pos, size, size + want - old);
    let tail = value_at(st, s, pos) + old; // the next item's first word
    if want >= old {
        let grow = want - old;
        st.move_words(s, tail, tail + grow, end - tail);
        for i in tail..tail + grow {
            st.set_word(s, i, 0);
        }
    } else {
        let cut = old - want;
        st.move_words(s, tail, tail - cut, end - tail);
        for i in end - cut..end {
            st.set_word(s, i, 0); // a node's unused words are zero
        }
    }
    st.set_word(s, pos + IT_VLEN, want);
    let u = used(st, s) + want - old;
    st.set_word(s, N_USED, u);
}

// Take away the item at `pos`, moving those after it back.
pub fn remove[S: Store](inout st: S, s: Word, pos: Word) {
    let size = size(st, s, pos);
    let end = end(st, s);
    st.item_removed(s, pos, size);
    st.move_words(s, pos + size, pos, end - pos - size);
    for i in end - size..end {
        st.set_word(s, i, 0); // a node's unused words are zero
    }
    let n = count(st, s) - 1;
    st.set_word(s, N_COUNT, n);
    let u = used(st, s) - size;
    st.set_word(s, N_USED, u);
}

// Make the zeroed block in slot `s` an empty node at `level`.
pub fn init[S: Store](inout st: S, s: Word, level: Word) {
    st.set_word(s, 0, NODE_MAGIC);
    st.set_word(s, N_LEVEL, level);
    st.set_node(s);
}

// The sum of the node in slot `s`: its header and items, N_SUM counted
// as 0.
pub fn sum_of[S: Store](st: S, s: Word) -> Word {
    let end = end(st, s).min(BLOCK_WORDS);
    st.sum_words(s, end, N_SUM)
}

// Fill in a node's sequence number and sum, just before it is written.
pub fn seal[S: Store](inout st: S, s: Word, seq: Word) {
    st.set_word(s, N_SEQ, seq);
    let sum = sum_of(st, s);
    st.set_word(s, N_SUM, sum);
}

// Whether an item's key and value lengths, whole words, are what an item
// may have: a key of at most KEY_WORDS words, a value of at most ROOM.
pub fn lengths_sound(klen: Word, vlen: Word) -> bool {
    0 <= klen && klen <= KEY_WORDS && 0 <= vlen && vlen <= ROOM
}

// Check what a node read from the disk says about itself: E_IO if its
// magic word, sizes or sum are wrong.
pub fn verify[S: Store](st: S, s: Word) -> Result[(), Word] {
    // The counts as whole words: a word of 2^32 + 5 must not pass for 5,
    // and nothing may index with a bad one.
    let n = st.word(s, N_COUNT);
    let u = st.word(s, N_USED);
    let l = level(st, s);
    let bad = st.word(s, 0) != NODE_MAGIC
        || l < 0
        || l >= 8
        || u < 0
        || u > ROOM
        || n < 0
        || n > u
        || st.word(s, N_SUM) != sum_of(st, s);
    if bad {
        return Err(E_IO);
    }
    // The items must add up to N_USED.
    if let Some(sound) = st.verify_items(s) {
        return if sound { Ok(()) } else { Err(E_IO) };
    }
    let end = end(st, s);
    let mut pos = ITEMS;
    for _ in 0..n {
        if pos + IT_KEY > end {
            return Err(E_IO);
        }
        // The lengths as whole words, as the counts above.
        let kl = st.word(s, pos + IT_KLEN);
        let vl = st.word(s, pos + IT_VLEN);
        if !lengths_sound(kl, vl) {
            return Err(E_IO);
        }
        pos += IT_KEY + kl + vl;
    }
    if pos != end {
        return Err(E_IO);
    }
    Ok(())
}

// Tests.

// A length as a 32-bit usize reads it, which is what the file server's
// and the on-machine fsck's `as usize` of a word did: the low 32 bits of
// 2^32 + 3 and of -2^32 + 3 are both 3. The Rust works it out with a
// cast, binary arithmetic Tryst does not have, so the words and their
// readings are written out.
const TWO_32: Word = 4294967296;

#[test]
fn a_length_is_judged_as_a_whole_word() {
    let sound = [(0, 0), (1, 3), (KEY_WORDS, ROOM)];
    for i in 0..sound.len() {
        assert(lengths_sound(sound[i].0, sound[i].1));
    }
    let bad_keys = [-1, KEY_WORDS + 1, TWO_32, TWO_32 + 3, -TWO_32 + 3];
    for i in 0..bad_keys.len() {
        assert(!lengths_sound(bad_keys[i], 3));
    }
    let bad_values = [-1, ROOM + 1, TWO_32, TWO_32 + 3, -TWO_32 + 3];
    for i in 0..bad_values.len() {
        assert(!lengths_sound(2, bad_values[i]));
    }
    // The words a 32-bit reading takes for sound ones.
    let wide = [TWO_32 + 3, -TWO_32 + 3];
    let low32 = 3;
    for i in 0..wide.len() {
        assert(lengths_sound(low32, 3));
        assert(!lengths_sound(wide[i], 3));
        assert(!lengths_sound(2, wide[i]));
    }
}
