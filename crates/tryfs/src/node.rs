//! One node of the tree, in a slot: its header (NODE_MAGIC, N_LEVEL,
//! N_COUNT, N_USED, N_SEQ, N_SUM), then its items one after another in
//! key order from word N_ITEMS, each [klen, vlen, key..., value...].
//! An item is found by its position: the word it starts at.

use core::cmp::Ordering;

use trynum::Word;

use crate::consts::*;
use crate::key::{KEY_WORDS, Key};
use crate::store::{Slot, Store};
use crate::Result;

pub const ITEMS: usize = N_ITEMS;
/// Words the items may take.
pub const ROOM: usize = BLOCK_WORDS - ITEMS;

#[inline(always)]
pub fn level<S: Store>(st: &S, s: Slot) -> Word {
    st.word(s, N_LEVEL)
}

#[inline(always)]
pub fn count<S: Store>(st: &S, s: Slot) -> usize {
    index(st.word(s, N_COUNT))
}

#[inline(always)]
pub fn used<S: Store>(st: &S, s: Slot) -> usize {
    index(st.word(s, N_USED))
}

/// Where the items end.
#[inline(always)]
pub fn end<S: Store>(st: &S, s: Slot) -> usize {
    ITEMS + used(st, s)
}

#[inline(always)]
pub fn klen<S: Store>(st: &S, s: Slot, pos: usize) -> usize {
    index(st.word(s, pos + IT_KLEN))
}

#[inline(always)]
pub fn vlen<S: Store>(st: &S, s: Slot, pos: usize) -> usize {
    index(st.word(s, pos + IT_VLEN))
}

/// Words the item at `pos` takes.
#[inline(always)]
pub fn size<S: Store>(st: &S, s: Slot, pos: usize) -> usize {
    IT_KEY + klen(st, s, pos) + vlen(st, s, pos)
}

/// Where the item at `pos`'s value starts.
#[inline(always)]
pub fn value_at<S: Store>(st: &S, s: Slot, pos: usize) -> usize {
    pos + IT_KEY + klen(st, s, pos)
}

/// Word `i` of the value of the item at `pos`.
#[inline(always)]
pub fn value<S: Store>(st: &S, s: Slot, pos: usize, i: usize) -> Word {
    st.word(s, value_at(st, s, pos) + i)
}

/// The key of the item at `pos`.
pub fn key<S: Store>(st: &S, s: Slot, pos: usize) -> Key {
    let mut k = Key::empty();
    key_into(st, s, pos, &mut k);
    k
}

/// The same, into `k`, whose words past its length are left as they were.
pub fn key_into<S: Store>(st: &S, s: Slot, pos: usize, k: &mut Key) {
    let n = klen(st, s, pos).min(KEY_WORDS);
    for i in 0..n {
        k.w[i] = st.word(s, pos + IT_KEY + i);
    }
    k.len = n;
}

/// Compare the key of the item at `pos` with `k`.
#[inline(always)]
pub fn cmp_key<S: Store>(st: &S, s: Slot, pos: usize, k: &[Word]) -> Ordering {
    let n = klen(st, s, pos);
    let at = pos + IT_KEY;
    for i in 0..n.min(k.len()) {
        let w = st.word(s, at + i);
        if w != k[i] {
            return w.cmp(&k[i]);
        }
    }
    n.cmp(&k.len())
}

/// In a leaf: the position of the first item whose key is `k` or more
/// (more than `k` when `strict`), or where the items end, and whether
/// that item's key is `k`.
pub fn find<S: Store>(st: &S, s: Slot, k: &[Word], strict: bool) -> (usize, bool) {
    find_from(st, s, ITEMS, k, strict)
}

/// [`find`]'s answer, the walk starting at `from`: ITEMS or the position
/// of an item, as where an earlier search in the leaf ended (one at or
/// past the end is taken as ITEMS). Items are in
/// key order, so those before `from` are less than the item at `from`;
/// when that item is no more than `k`, they are less than `k` too, and
/// skipped. When it is more, the walk starts again from the first item:
/// the answer is find's whatever `from` is.
pub fn find_from<S: Store>(st: &S, s: Slot, from: usize, k: &[Word], strict: bool) -> (usize, bool) {
    if let Some(found) = st.find(s, from, k, strict) {
        return found;
    }
    let end = end(st, s);
    // A start at or past the end is from the first item, as fs_find has it.
    let mut from = if from < end { from } else { ITEMS };
    let mut pos = from;
    let k0 = k.first().copied();
    while pos < end {
        // Most items differ from k in their first word, their inode: a
        // leaf is searched a word an item until the inode is k's.
        let kl = klen(st, s, pos);
        let o = match k0 {
            Some(k0) if kl > 0 => match st.word(s, pos + IT_KEY).cmp(&k0) {
                Ordering::Equal => cmp_key(st, s, pos, k),
                o => o,
            },
            _ => cmp_key(st, s, pos, k),
        };
        match o {
            Ordering::Less => {}
            Ordering::Equal if strict => {}
            Ordering::Greater if pos == from && from != ITEMS => {
                // The first item looked at is past k already: so may be
                // some before it.
                from = ITEMS;
                pos = ITEMS;
                continue;
            }
            o => return (pos, o == Ordering::Equal),
        }
        pos += IT_KEY + kl + vlen(st, s, pos);
    }
    (end, false)
}

/// In an inner node: the position of the item whose child holds `k`
/// (the last whose key is `k` or less, or the first), and of the item
/// after it, if there is one.
pub fn child_for<S: Store>(st: &S, s: Slot, k: &[Word]) -> (usize, Option<usize>) {
    let end = end(st, s);
    let mut pos = ITEMS;
    loop {
        let next = pos + size(st, s, pos);
        if next >= end {
            return (pos, None);
        }
        if cmp_key(st, s, next, k) == Ordering::Greater {
            return (pos, Some(next));
        }
        pos = next;
    }
}

/// Room for an item of key `k` and `v` words of value?
pub fn fits<S: Store>(st: &S, s: Slot, k: &Key, vlen: usize) -> bool {
    has_room(st, s, IT_KEY + k.len + vlen)
}

/// Room for `words` more words of items?
#[inline(always)]
pub fn has_room<S: Store>(st: &S, s: Slot, words: usize) -> bool {
    used(st, s) + words <= ROOM
}

/// Put an item at `pos`, moving those after it along; the caller has
/// made sure it fits.
pub fn insert<S: Store>(st: &mut S, s: Slot, pos: usize, k: &Key, v: &[Word]) {
    place(st, s, pos, k, v.len(), Some(v));
}

/// The same with a value of `vlen` zeros: an inline value, too long to
/// build on the stack first, which its caller then writes in place.
pub fn insert_zeroed<S: Store>(st: &mut S, s: Slot, pos: usize, k: &Key, vlen: usize) {
    place(st, s, pos, k, vlen, None);
}

/// Put an item of `vlen` words of value at `pos`: `v`'s, or zeros.
fn place<S: Store>(st: &mut S, s: Slot, pos: usize, k: &Key, vlen: usize, v: Option<&[Word]>) {
    let size = IT_KEY + k.len + vlen;
    let end = end(st, s);
    st.item_added(s, pos, size);
    st.move_words(s, pos, pos + size, end - pos);
    st.set_word(s, pos + IT_KLEN, word(k.len));
    st.set_word(s, pos + IT_VLEN, word(vlen));
    for i in 0..k.len {
        st.set_word(s, pos + IT_KEY + i, k.w[i]);
    }
    let at = pos + IT_KEY + k.len;
    for i in 0..vlen {
        // The words moved along are still there: a zero value is written.
        st.set_word(s, at + i, v.map_or(Word::ZERO, |v| v[i]));
    }
    st.set_word(s, N_COUNT, word(count(st, s) + 1));
    st.set_word(s, N_USED, word(used(st, s) + size));
}

/// Make the value of the item at `pos` `vlen` words, moving the items
/// after it along: the words it keeps stay, new ones are zero. The
/// caller has made sure a growth fits.
pub fn resize<S: Store>(st: &mut S, s: Slot, pos: usize, vlen: usize) {
    let old = self::vlen(st, s, pos);
    let end = end(st, s);
    let size = size(st, s, pos);
    st.item_resized(s, pos, size, size + vlen - old);
    let tail = value_at(st, s, pos) + old; // the next item's first word
    if vlen >= old {
        let grow = vlen - old;
        st.move_words(s, tail, tail + grow, end - tail);
        for i in tail..tail + grow {
            st.set_word(s, i, Word::ZERO);
        }
    } else {
        let cut = old - vlen;
        st.move_words(s, tail, tail - cut, end - tail);
        for i in end - cut..end {
            st.set_word(s, i, Word::ZERO); // a node's unused words are zero
        }
    }
    st.set_word(s, pos + IT_VLEN, word(vlen));
    st.set_word(s, N_USED, word(used(st, s) + vlen - old));
}

/// Take away the item at `pos`, moving those after it back.
pub fn remove<S: Store>(st: &mut S, s: Slot, pos: usize) {
    let size = size(st, s, pos);
    let end = end(st, s);
    st.item_removed(s, pos, size);
    st.move_words(s, pos + size, pos, end - pos - size);
    for i in end - size..end {
        st.set_word(s, i, Word::ZERO); // a node's unused words are zero
    }
    st.set_word(s, N_COUNT, word(count(st, s) - 1));
    st.set_word(s, N_USED, word(used(st, s) - size));
}

/// Make the zeroed block in slot `s` an empty node at `level`.
pub fn init<S: Store>(st: &mut S, s: Slot, level: Word) {
    st.set_word(s, 0, NODE_MAGIC);
    st.set_word(s, N_LEVEL, level);
    st.set_node(s);
}

/// The sum of the node in slot `s`: its header and items, N_SUM counted
/// as 0.
pub fn sum_of<S: Store>(st: &S, s: Slot) -> Word {
    let end = end(st, s).min(BLOCK_WORDS);
    st.sum_words(s, end, N_SUM)
}

/// Fill in a node's sequence number and sum, just before it is written.
pub fn seal<S: Store>(st: &mut S, s: Slot, seq: Word) {
    st.set_word(s, N_SEQ, seq);
    let sum = sum_of(st, s);
    st.set_word(s, N_SUM, sum);
}

/// Whether an item's key and value lengths, whole words, are what an item
/// may have: a key of at most KEY_WORDS words, a value of at most ROOM.
/// Bounds spelt out here and in [`verify`], both hot: a `Word` range's
/// `contains` stays a call through core's `&Word` comparisons in fsd.
pub(crate) fn lengths_sound(klen: Word, vlen: Word) -> bool {
    Word::ZERO <= klen && klen <= word(KEY_WORDS) && Word::ZERO <= vlen && vlen <= word(ROOM)
}

/// Check what a node read from the disk says about itself: E_IO if its
/// magic word, sizes or sum are wrong.
pub fn verify<S: Store>(st: &S, s: Slot) -> Result<()> {
    // The counts as whole words: a word of 2^32 + 5 must not pass for 5,
    // and the accessors' `index` must never see a bad one.
    let (n, u, l) = (st.word(s, N_COUNT), st.word(s, N_USED), level(st, s));
    let bad = st.word(s, 0) != NODE_MAGIC
        || l < Word::ZERO
        || l >= Word::new(8)
        || u < Word::ZERO
        || u > word(ROOM)
        || n < Word::ZERO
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
    for _ in 0..count(st, s) {
        if pos + IT_KEY > end {
            return Err(E_IO);
        }
        // The lengths as whole words, as the counts above.
        let (kl, vl) = (st.word(s, pos + IT_KLEN), st.word(s, pos + IT_VLEN));
        if !lengths_sound(kl, vl) {
            return Err(E_IO);
        }
        pos += IT_KEY + index(kl) + index(vl);
    }
    if pos != end {
        return Err(E_IO);
    }
    Ok(())
}

#[cfg(test)]
mod length_tests {
    use super::*;

    fn lengths_sound(klen: i64, vlen: i64) -> bool {
        super::lengths_sound(Word::new(klen), Word::new(vlen))
    }

    /// A length as a 32-bit usize reads it, which is what the file server's
    /// and the on-machine fsck's `as usize` of a word did.
    fn low32(w: i64) -> i64 {
        w as u32 as i64
    }

    #[test]
    fn a_length_is_judged_as_a_whole_word() {
        for (klen, vlen) in [(0, 0), (1, 3), (KEY_WORDS as i64, ROOM as i64)] {
            assert!(lengths_sound(klen, vlen));
        }
        for bad in [-1, KEY_WORDS as i64 + 1, 1 << 32, (1 << 32) + 3, -(1 << 32) + 3] {
            assert!(!lengths_sound(bad, 3), "key length {bad}");
        }
        for bad in [-1, ROOM as i64 + 1, 1 << 32, (1 << 32) + 3, -(1 << 32) + 3] {
            assert!(!lengths_sound(2, bad), "value length {bad}");
        }
        // The words a 32-bit reading takes for sound ones.
        for wide in [(1i64 << 32) + 3, -(1i64 << 32) + 3] {
            assert!(lengths_sound(low32(wide), 3), "the low 32 bits of {wide}");
            assert!(!lengths_sound(wide, 3));
            assert!(!lengths_sound(2, wide));
        }
    }
}
