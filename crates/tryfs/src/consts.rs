//! include/layout.s's numbers as tryfs uses them, from the typed views
//! build.rs writes: a value (a magic, an error, a kind, a count of
//! blocks) is a `Word`, and a word offset or a size used as an index is
//! a `usize`, so that a constant index needs no run-time conversion.
//! Every `E_` is here, since the callers' errors are tryfs's
//! [`crate::Error`]. The names are `layout`'s, so a module moves over
//! with one `use`. `layout` stays as it is, for the callers.

use trynum::Word;

/// A word that is a position or a length in a block, or a count of items,
/// as an index. Every node is verified before one is read from it, so a
/// word that is negative or past a `usize` here is a bug: a debug build
/// aborts on it, and a release build takes it as the base did (`as
/// usize`), since a check on every length read cost fsd 6% of its steps.
#[inline(always)]
pub fn index(w: Word) -> usize {
    debug_assert!(w.to_usize().is_some(), "tryfs: a word is not an index");
    w.to_i64() as usize
}

/// The word of a position, a length or a count. Any `usize` on detrytus
/// fits a word, so the 0 is never taken there (the build drops the
/// branch); a host `usize` past a word is a bug, and a debug build aborts.
#[inline(always)]
pub fn word(i: usize) -> Word {
    debug_assert!(Word::from_usize(i).is_some(), "tryfs: an index past a word");
    Word::from_usize(i).unwrap_or(Word::ZERO)
}

pub use crate::layout::word::*;

// The one choice that is tryfs's, not the layout's: which of its numbers
// are positions and sizes, taken as `usize`. A name here shadows the glob's
// `Word` of the same name. `layout::index` holds each, and a build error
// stops a negative one.
pub use crate::layout::index::{
    BLOCK_WORDS, CH_BLOCK, CH_SUM, CHILD_WORDS, DE_INO, DE_TYPE, DIRENT_WORDS, EX_BIRTH, EX_LEN,
    EX_START, EX_SUMS, EXT_MAX, IN_ATIME, IN_BTIME, IN_CTIME, IN_GID, IN_LINKS, IN_MODE, IN_MTIME,
    IN_PARENT, IN_SIZE, IN_TYPE, IN_UID, INODE_WORDS, IT_KEY, IT_KLEN, IT_VLEN, KEY_MAX, N_COUNT,
    N_ITEMS, N_LEVEL, N_SEQ, N_SUM, N_USED, NAME_MAX, NAME_WORDS, ROOT_MAX, RT_ATTACH, RT_BASE,
    RT_KIND, RT_NAME, RT_ORIGIN, RT_OWNER, RT_ROOT, RT_SUM, RT_TIME, RT_WORDS, SB_INODES,
    SB_NEXT_INO, SB_ROOT, SB_SEQ, SB_SUM, SB_TABLE, SB_WORDS,
};

// The checks are debug_asserts, so these run in a debug build only.
#[cfg(all(test, debug_assertions))]
mod tests {
    use super::*;

    #[test]
    #[should_panic(expected = "tryfs: a word is not an index")]
    fn a_negative_word_is_no_index_in_tests() {
        index(-Word::ONE);
    }

    #[test]
    #[should_panic(expected = "tryfs: an index past a word")]
    fn an_index_past_a_word_aborts_in_tests() {
        word(usize::MAX);
    }
}
