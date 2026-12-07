//! One node of the tree, in a slot: its header (NODE_MAGIC, N_LEVEL,
//! N_COUNT, N_USED, N_SEQ, N_SUM), then its items one after another in
//! key order from word N_ITEMS, each [klen, vlen, key..., value...].
//! An item is found by its position: the word it starts at.

use core::cmp::Ordering;

use crate::key::{KEY_WORDS, Key};
use crate::layout::*;
use crate::consts::E_IO;
use crate::store::{Slot, Store};
use crate::Result;

pub const ITEMS: usize = N_ITEMS as usize;
/// Words the items may take.
pub const ROOM: usize = BLOCK_WORDS as usize - ITEMS;

#[inline(always)]
pub fn level<S: Store>(st: &S, s: Slot) -> i64 {
    st.word(s, N_LEVEL as usize)
}

#[inline(always)]
pub fn count<S: Store>(st: &S, s: Slot) -> usize {
    st.word(s, N_COUNT as usize) as usize
}

#[inline(always)]
pub fn used<S: Store>(st: &S, s: Slot) -> usize {
    st.word(s, N_USED as usize) as usize
}

/// Where the items end.
#[inline(always)]
pub fn end<S: Store>(st: &S, s: Slot) -> usize {
    ITEMS + used(st, s)
}

#[inline(always)]
pub fn klen<S: Store>(st: &S, s: Slot, pos: usize) -> usize {
    st.word(s, pos + IT_KLEN as usize) as usize
}

#[inline(always)]
pub fn vlen<S: Store>(st: &S, s: Slot, pos: usize) -> usize {
    st.word(s, pos + IT_VLEN as usize) as usize
}

/// Words the item at `pos` takes.
#[inline(always)]
pub fn size<S: Store>(st: &S, s: Slot, pos: usize) -> usize {
    IT_KEY as usize + klen(st, s, pos) + vlen(st, s, pos)
}

/// Where the item at `pos`'s value starts.
#[inline(always)]
pub fn value_at<S: Store>(st: &S, s: Slot, pos: usize) -> usize {
    pos + IT_KEY as usize + klen(st, s, pos)
}

/// Word `i` of the value of the item at `pos`.
#[inline(always)]
pub fn value<S: Store>(st: &S, s: Slot, pos: usize, i: usize) -> i64 {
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
        k.w[i] = st.word(s, pos + IT_KEY as usize + i);
    }
    k.len = n;
}

/// Compare the key of the item at `pos` with `k`.
#[inline(always)]
pub fn cmp_key<S: Store>(st: &S, s: Slot, pos: usize, k: &[i64]) -> Ordering {
    let n = klen(st, s, pos);
    let at = pos + IT_KEY as usize;
    for i in 0..n.min(k.len()) {
        let w = st.word(s, at + i);
        if w != k[i] {
            return if w < k[i] { Ordering::Less } else { Ordering::Greater };
        }
    }
    n.cmp(&k.len())
}

/// In a leaf: the position of the first item whose key is `k` or more
/// (more than `k` when `strict`), or where the items end, and whether
/// that item's key is `k`.
pub fn find<S: Store>(st: &S, s: Slot, k: &[i64], strict: bool) -> (usize, bool) {
    find_from(st, s, ITEMS, k, strict)
}

/// [`find`]'s answer, the walk starting at `from`: ITEMS or the position
/// of an item, as where an earlier search in the leaf ended (one at or
/// past the end is taken as ITEMS). Items are in
/// key order, so those before `from` are less than the item at `from`;
/// when that item is no more than `k`, they are less than `k` too, and
/// skipped. When it is more, the walk starts again from the first item:
/// the answer is find's whatever `from` is.
pub fn find_from<S: Store>(st: &S, s: Slot, from: usize, k: &[i64], strict: bool) -> (usize, bool) {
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
            Some(k0) if kl > 0 => match st.word(s, pos + IT_KEY as usize).cmp(&k0) {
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
        pos += IT_KEY as usize + kl + vlen(st, s, pos);
    }
    (end, false)
}

/// In an inner node: the position of the item whose child holds `k`
/// (the last whose key is `k` or less, or the first), and of the item
/// after it, if there is one.
pub fn child_for<S: Store>(st: &S, s: Slot, k: &[i64]) -> (usize, Option<usize>) {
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
    has_room(st, s, IT_KEY as usize + k.len + vlen)
}

/// Room for `words` more words of items?
#[inline(always)]
pub fn has_room<S: Store>(st: &S, s: Slot, words: usize) -> bool {
    used(st, s) + words <= ROOM
}

/// Put an item at `pos`, moving those after it along; the caller has
/// made sure it fits.
pub fn insert<S: Store>(st: &mut S, s: Slot, pos: usize, k: &Key, v: &[i64]) {
    place(st, s, pos, k, v.len(), Some(v));
}

/// The same with a value of `vlen` zeros: an inline value, too long to
/// build on the stack first, which its caller then writes in place.
pub fn insert_zeroed<S: Store>(st: &mut S, s: Slot, pos: usize, k: &Key, vlen: usize) {
    place(st, s, pos, k, vlen, None);
}

/// Put an item of `vlen` words of value at `pos`: `v`'s, or zeros.
fn place<S: Store>(st: &mut S, s: Slot, pos: usize, k: &Key, vlen: usize, v: Option<&[i64]>) {
    let size = IT_KEY as usize + k.len + vlen;
    let end = end(st, s);
    st.item_added(s, pos, size);
    st.move_words(s, pos, pos + size, end - pos);
    st.set_word(s, pos + IT_KLEN as usize, k.len as i64);
    st.set_word(s, pos + IT_VLEN as usize, vlen as i64);
    for i in 0..k.len {
        st.set_word(s, pos + IT_KEY as usize + i, k.w[i]);
    }
    let at = pos + IT_KEY as usize + k.len;
    for i in 0..vlen {
        // The words moved along are still there: a zero value is written.
        st.set_word(s, at + i, v.map_or(0, |v| v[i]));
    }
    st.set_word(s, N_COUNT as usize, (count(st, s) + 1) as i64);
    st.set_word(s, N_USED as usize, (used(st, s) + size) as i64);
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
            st.set_word(s, i, 0);
        }
    } else {
        let cut = old - vlen;
        st.move_words(s, tail, tail - cut, end - tail);
        for i in end - cut..end {
            st.set_word(s, i, 0); // a node's unused words are zero
        }
    }
    st.set_word(s, pos + IT_VLEN as usize, vlen as i64);
    st.set_word(s, N_USED as usize, (used(st, s) + vlen - old) as i64);
}

/// Take away the item at `pos`, moving those after it back.
pub fn remove<S: Store>(st: &mut S, s: Slot, pos: usize) {
    let size = size(st, s, pos);
    let end = end(st, s);
    st.item_removed(s, pos, size);
    st.move_words(s, pos + size, pos, end - pos - size);
    for i in end - size..end {
        st.set_word(s, i, 0); // a node's unused words are zero
    }
    st.set_word(s, N_COUNT as usize, (count(st, s) - 1) as i64);
    st.set_word(s, N_USED as usize, (used(st, s) - size) as i64);
}

/// Make the zeroed block in slot `s` an empty node at `level`.
pub fn init<S: Store>(st: &mut S, s: Slot, level: i64) {
    st.set_word(s, 0, NODE_MAGIC);
    st.set_word(s, N_LEVEL as usize, level);
    st.set_node(s);
}

/// The sum of the node in slot `s`: its header and items, N_SUM counted
/// as 0.
pub fn sum_of<S: Store>(st: &S, s: Slot) -> i64 {
    let end = end(st, s).min(BLOCK_WORDS as usize);
    st.sum_words(s, end, N_SUM as usize)
}

/// Fill in a node's sequence number and sum, just before it is written.
pub fn seal<S: Store>(st: &mut S, s: Slot, seq: i64) {
    st.set_word(s, N_SEQ as usize, seq);
    let sum = sum_of(st, s);
    st.set_word(s, N_SUM as usize, sum);
}

/// Whether an item's key and value lengths, whole words, are what an item
/// may have: a key of at most KEY_WORDS words, a value of at most ROOM.
pub(crate) fn lengths_sound(klen: i64, vlen: i64) -> bool {
    (0..=KEY_WORDS as i64).contains(&klen) && (0..=ROOM as i64).contains(&vlen)
}

/// Check what a node read from the disk says about itself: E_IO if its
/// magic word, sizes or sum are wrong.
pub fn verify<S: Store>(st: &S, s: Slot) -> Result<()> {
    // The counts as whole words: `as usize` keeps 32 bits on the file
    // server's machine, and a word of 2^32 + 5 would pass for 5.
    let (n, u) = (st.word(s, N_COUNT as usize), st.word(s, N_USED as usize));
    let bad = st.word(s, 0) != NODE_MAGIC
        || !(0..8).contains(&level(st, s))
        || !(0..=ROOM as i64).contains(&u)
        || !(0..=u).contains(&n)
        || st.word(s, N_SUM as usize) != sum_of(st, s);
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
        if pos + IT_KEY as usize > end {
            return Err(E_IO);
        }
        // The lengths as whole words, as the counts above: `as usize` on
        // the file server's machine (and the on-machine fsck's) keeps 32 bits.
        let (kl, vl) = (st.word(s, pos + IT_KLEN as usize), st.word(s, pos + IT_VLEN as usize));
        if !lengths_sound(kl, vl) {
            return Err(E_IO);
        }
        pos += IT_KEY as usize + kl as usize + vl as usize;
    }
    if pos != end {
        return Err(E_IO);
    }
    Ok(())
}

#[cfg(test)]
mod length_tests {
    use super::*;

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
