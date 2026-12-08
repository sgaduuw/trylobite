//! include/layout.s's numbers as tryfs uses them: a value (a magic, an
//! error, a kind, a count of blocks) is a `Word`, and a word offset or a
//! size used as an index is a `usize`, so that a constant index needs no
//! run-time conversion. Every `E_` that tryfs or a caller uses is here,
//! since the callers' errors are tryfs's [`crate::Error`]. The names are
//! `layout`'s, so a module moves over with one `use`. `layout` stays as
//! it is, for the callers.

use trynum::Word;

use crate::layout;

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

/// `pub const X: Word = Word::new(layout::X);` for each name. `Word::new`
/// rejects a number past a word when the constant is built.
macro_rules! words {
    ($($n:ident),* $(,)?) => { $(pub const $n: Word = Word::new(layout::$n);)* };
}

/// `pub const X: usize` for each name: `layout::X` as an index, and a
/// build error if it is negative, rather than a huge `usize`.
macro_rules! offsets {
    ($($n:ident),* $(,)?) => {
        $(pub const $n: usize = {
            assert!(layout::$n >= 0);
            layout::$n as usize
        };)*
    };
}

words!(
    PAGE, FW_BOOT, DISK_BLOCKS, E_NOMEM, E_NOFS, E_NOENT, E_NOTDIR, E_ISDIR,
    E_INVAL, E_NAMETOOLONG, E_FAULT, E_IO, E_EXIST, E_NOSPC, E_NOTEMPTY,
    E_FBIG, E_ACCES, E_NOPROC, E_NOBLOCK, E_BADF, E_MFILE, E_NOEXEC, E_BUSY,
    E_NOROOM, E_PERM, E_INTR, O_TRUNC, SEEK_SET, SEEK_CUR, BLOCK_W0,
    FS_HEAD_MAGIC, FS_HEAD_VERSION, FS_HEAD_BLOCKS, FS_MAGIC, FS_HEAD_BOOT,
    BOOT_MAGIC, BOOT_FIRST, BOOT_COUNT, BOOT_PAGE, BOOT_ENTRY, FS_VERSION,
    FS_SUPERS, FS_MAX_BLOCKS, RESERVE_BLOCKS, RESERVE_SHARE, NODE_MAGIC,
    FS_SUM_RADIX, K_INODE, K_DIRENT, K_EXTENT, K_INLINE, INLINE_MAX, RT_NONE,
    RT_LIVE, NO_BLOCK, T_FILE, T_DIR, ROOT_INO, NO_INO, MODE_FILE, MODE_DIR,
    MODE_MAX, MODE_SETUID, MODE_SETGID,
);

offsets!(
    BLOCK_WORDS, SB_SEQ, SB_NEXT_INO, SB_INODES, SB_SUM, SB_TABLE, N_LEVEL,
    N_COUNT, N_USED, N_SEQ, N_SUM, N_ITEMS, IT_KLEN, IT_VLEN, IT_KEY, CH_BLOCK,
    CH_SUM, CHILD_WORDS, KEY_MAX, NAME_MAX, NAME_WORDS, IN_TYPE, IN_MODE,
    IN_UID, IN_GID, IN_LINKS, IN_SIZE, IN_ATIME, IN_MTIME, IN_CTIME, IN_BTIME,
    IN_PARENT, INODE_WORDS, DE_INO, DE_TYPE, DIRENT_WORDS, EX_START, EX_LEN,
    EX_BIRTH, EX_SUMS, EXT_MAX, RT_KIND, RT_ROOT, RT_SUM, RT_ORIGIN, RT_BASE,
    RT_ATTACH, RT_TIME, RT_OWNER, RT_NAME, RT_WORDS, ROOT_MAX, SB_ROOT,
    SB_WORDS,
);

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
