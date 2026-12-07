//! include/layout.s's numbers as tryfs uses them: a value (a magic, an
//! error, a kind, a count of blocks) is a `Word`, and a word offset or a
//! size used as an index is a `usize`, so that a constant index needs no
//! run-time conversion. Every `E_` is here, the callers' too, since their
//! errors are tryfs's [`crate::Error`]. The names are `layout`'s, so a
//! module moves over with one `use`. `layout` stays as it is, for the
//! callers.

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

pub const PAGE: Word = Word::new(layout::PAGE);
pub const FW_BOOT: Word = Word::new(layout::FW_BOOT);
pub const DISK_BLOCKS: Word = Word::new(layout::DISK_BLOCKS);
pub const E_NOMEM: Word = Word::new(layout::E_NOMEM);
pub const E_NOFS: Word = Word::new(layout::E_NOFS);
pub const E_NOENT: Word = Word::new(layout::E_NOENT);
pub const E_NOTDIR: Word = Word::new(layout::E_NOTDIR);
pub const E_ISDIR: Word = Word::new(layout::E_ISDIR);
pub const E_INVAL: Word = Word::new(layout::E_INVAL);
pub const E_NAMETOOLONG: Word = Word::new(layout::E_NAMETOOLONG);
pub const E_FAULT: Word = Word::new(layout::E_FAULT);
pub const E_IO: Word = Word::new(layout::E_IO);
pub const E_EXIST: Word = Word::new(layout::E_EXIST);
pub const E_NOSPC: Word = Word::new(layout::E_NOSPC);
pub const E_NOTEMPTY: Word = Word::new(layout::E_NOTEMPTY);
pub const E_FBIG: Word = Word::new(layout::E_FBIG);
pub const E_ACCES: Word = Word::new(layout::E_ACCES);
pub const E_NOCALL: Word = Word::new(layout::E_NOCALL);
pub const E_FULL: Word = Word::new(layout::E_FULL);
pub const E_NOPROC: Word = Word::new(layout::E_NOPROC);
pub const E_RANGE: Word = Word::new(layout::E_RANGE);
pub const E_SELF: Word = Word::new(layout::E_SELF);
pub const E_NOSLOT: Word = Word::new(layout::E_NOSLOT);
pub const E_NOPROG: Word = Word::new(layout::E_NOPROG);
pub const E_NOCHILD: Word = Word::new(layout::E_NOCHILD);
pub const E_NOHART: Word = Word::new(layout::E_NOHART);
pub const E_NOBLOCK: Word = Word::new(layout::E_NOBLOCK);
pub const E_BADF: Word = Word::new(layout::E_BADF);
pub const E_MFILE: Word = Word::new(layout::E_MFILE);
pub const E_NOEXEC: Word = Word::new(layout::E_NOEXEC);
pub const E_BUSY: Word = Word::new(layout::E_BUSY);
pub const E_NOROOM: Word = Word::new(layout::E_NOROOM);
pub const E_PERM: Word = Word::new(layout::E_PERM);
pub const E_PIPE: Word = Word::new(layout::E_PIPE);
pub const E_TIMEDOUT: Word = Word::new(layout::E_TIMEDOUT);
pub const E_NOROUTE: Word = Word::new(layout::E_NOROUTE);
pub const E_REFUSED: Word = Word::new(layout::E_REFUSED);
pub const E_RESET: Word = Word::new(layout::E_RESET);
pub const E_AGAIN: Word = Word::new(layout::E_AGAIN);
pub const E_INTR: Word = Word::new(layout::E_INTR);
pub const E_2BIG: Word = Word::new(layout::E_2BIG);
pub const O_TRUNC: Word = Word::new(layout::O_TRUNC);
pub const SEEK_SET: Word = Word::new(layout::SEEK_SET);
pub const SEEK_CUR: Word = Word::new(layout::SEEK_CUR);
pub const BLOCK_W0: Word = Word::new(layout::BLOCK_W0);
pub const FS_HEAD_MAGIC: Word = Word::new(layout::FS_HEAD_MAGIC);
pub const FS_HEAD_VERSION: Word = Word::new(layout::FS_HEAD_VERSION);
pub const FS_HEAD_BLOCKS: Word = Word::new(layout::FS_HEAD_BLOCKS);
pub const FS_MAGIC: Word = Word::new(layout::FS_MAGIC);
pub const FS_HEAD_BOOT: Word = Word::new(layout::FS_HEAD_BOOT);
pub const BOOT_MAGIC: Word = Word::new(layout::BOOT_MAGIC);
pub const BOOT_FIRST: Word = Word::new(layout::BOOT_FIRST);
pub const BOOT_COUNT: Word = Word::new(layout::BOOT_COUNT);
pub const BOOT_PAGE: Word = Word::new(layout::BOOT_PAGE);
pub const BOOT_ENTRY: Word = Word::new(layout::BOOT_ENTRY);
pub const FS_VERSION: Word = Word::new(layout::FS_VERSION);
pub const FS_SUPERS: Word = Word::new(layout::FS_SUPERS);
pub const FS_MAX_BLOCKS: Word = Word::new(layout::FS_MAX_BLOCKS);
pub const RESERVE_BLOCKS: Word = Word::new(layout::RESERVE_BLOCKS);
pub const RESERVE_SHARE: Word = Word::new(layout::RESERVE_SHARE);
pub const NODE_MAGIC: Word = Word::new(layout::NODE_MAGIC);
pub const FS_SUM_RADIX: Word = Word::new(layout::FS_SUM_RADIX);
pub const K_INODE: Word = Word::new(layout::K_INODE);
pub const K_DIRENT: Word = Word::new(layout::K_DIRENT);
pub const K_EXTENT: Word = Word::new(layout::K_EXTENT);
pub const K_INLINE: Word = Word::new(layout::K_INLINE);
pub const INLINE_MAX: Word = Word::new(layout::INLINE_MAX);
pub const RT_NONE: Word = Word::new(layout::RT_NONE);
pub const RT_LIVE: Word = Word::new(layout::RT_LIVE);
pub const NO_BLOCK: Word = Word::new(layout::NO_BLOCK);
pub const T_FILE: Word = Word::new(layout::T_FILE);
pub const T_DIR: Word = Word::new(layout::T_DIR);
pub const ROOT_INO: Word = Word::new(layout::ROOT_INO);
pub const NO_INO: Word = Word::new(layout::NO_INO);
pub const MODE_FILE: Word = Word::new(layout::MODE_FILE);
pub const MODE_DIR: Word = Word::new(layout::MODE_DIR);
pub const MODE_MAX: Word = Word::new(layout::MODE_MAX);
pub const MODE_SETUID: Word = Word::new(layout::MODE_SETUID);
pub const MODE_SETGID: Word = Word::new(layout::MODE_SETGID);

pub const BLOCK_WORDS: usize = layout::BLOCK_WORDS as usize;
pub const SB_SEQ: usize = layout::SB_SEQ as usize;
pub const SB_NEXT_INO: usize = layout::SB_NEXT_INO as usize;
pub const SB_INODES: usize = layout::SB_INODES as usize;
pub const SB_SUM: usize = layout::SB_SUM as usize;
pub const SB_TABLE: usize = layout::SB_TABLE as usize;
pub const N_LEVEL: usize = layout::N_LEVEL as usize;
pub const N_COUNT: usize = layout::N_COUNT as usize;
pub const N_USED: usize = layout::N_USED as usize;
pub const N_SEQ: usize = layout::N_SEQ as usize;
pub const N_SUM: usize = layout::N_SUM as usize;
pub const N_ITEMS: usize = layout::N_ITEMS as usize;
pub const IT_KLEN: usize = layout::IT_KLEN as usize;
pub const IT_VLEN: usize = layout::IT_VLEN as usize;
pub const IT_KEY: usize = layout::IT_KEY as usize;
pub const CH_BLOCK: usize = layout::CH_BLOCK as usize;
pub const CH_SUM: usize = layout::CH_SUM as usize;
pub const CHILD_WORDS: usize = layout::CHILD_WORDS as usize;
pub const KEY_MAX: usize = layout::KEY_MAX as usize;
pub const NAME_MAX: usize = layout::NAME_MAX as usize;
pub const NAME_WORDS: usize = layout::NAME_WORDS as usize;
pub const IN_TYPE: usize = layout::IN_TYPE as usize;
pub const IN_MODE: usize = layout::IN_MODE as usize;
pub const IN_UID: usize = layout::IN_UID as usize;
pub const IN_GID: usize = layout::IN_GID as usize;
pub const IN_LINKS: usize = layout::IN_LINKS as usize;
pub const IN_SIZE: usize = layout::IN_SIZE as usize;
pub const IN_ATIME: usize = layout::IN_ATIME as usize;
pub const IN_MTIME: usize = layout::IN_MTIME as usize;
pub const IN_CTIME: usize = layout::IN_CTIME as usize;
pub const IN_BTIME: usize = layout::IN_BTIME as usize;
pub const IN_PARENT: usize = layout::IN_PARENT as usize;
pub const INODE_WORDS: usize = layout::INODE_WORDS as usize;
pub const DE_INO: usize = layout::DE_INO as usize;
pub const DE_TYPE: usize = layout::DE_TYPE as usize;
pub const DIRENT_WORDS: usize = layout::DIRENT_WORDS as usize;
pub const EX_START: usize = layout::EX_START as usize;
pub const EX_LEN: usize = layout::EX_LEN as usize;
pub const EX_BIRTH: usize = layout::EX_BIRTH as usize;
pub const EX_SUMS: usize = layout::EX_SUMS as usize;
pub const EXT_MAX: usize = layout::EXT_MAX as usize;
pub const RT_KIND: usize = layout::RT_KIND as usize;
pub const RT_ROOT: usize = layout::RT_ROOT as usize;
pub const RT_SUM: usize = layout::RT_SUM as usize;
pub const RT_ORIGIN: usize = layout::RT_ORIGIN as usize;
pub const RT_BASE: usize = layout::RT_BASE as usize;
pub const RT_ATTACH: usize = layout::RT_ATTACH as usize;
pub const RT_TIME: usize = layout::RT_TIME as usize;
pub const RT_OWNER: usize = layout::RT_OWNER as usize;
pub const RT_NAME: usize = layout::RT_NAME as usize;
pub const RT_WORDS: usize = layout::RT_WORDS as usize;
pub const ROOT_MAX: usize = layout::ROOT_MAX as usize;
pub const SB_ROOT: usize = layout::SB_ROOT as usize;
pub const SB_WORDS: usize = layout::SB_WORDS as usize;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    #[should_panic(expected = "tryfs: a word is not an index")]
    #[cfg(debug_assertions)]
    fn a_negative_word_is_no_index_in_tests() {
        index(-Word::ONE);
    }

    #[test]
    #[should_panic(expected = "tryfs: an index past a word")]
    #[cfg(debug_assertions)]
    fn an_index_past_a_word_aborts_in_tests() {
        word(usize::MAX);
    }

    /// Every offset is `layout`'s number, none a negative one cut into a
    /// huge `usize`; every value is `layout`'s word.
    #[test]
    fn each_constant_is_layouts() {
        assert_eq!(PAGE.to_i64(), layout::PAGE, "PAGE");
        assert_eq!(FW_BOOT.to_i64(), layout::FW_BOOT, "FW_BOOT");
        assert_eq!(DISK_BLOCKS.to_i64(), layout::DISK_BLOCKS, "DISK_BLOCKS");
        assert_eq!(E_NOMEM.to_i64(), layout::E_NOMEM, "E_NOMEM");
        assert_eq!(E_NOFS.to_i64(), layout::E_NOFS, "E_NOFS");
        assert_eq!(E_NOENT.to_i64(), layout::E_NOENT, "E_NOENT");
        assert_eq!(E_NOTDIR.to_i64(), layout::E_NOTDIR, "E_NOTDIR");
        assert_eq!(E_ISDIR.to_i64(), layout::E_ISDIR, "E_ISDIR");
        assert_eq!(E_INVAL.to_i64(), layout::E_INVAL, "E_INVAL");
        assert_eq!(E_NAMETOOLONG.to_i64(), layout::E_NAMETOOLONG, "E_NAMETOOLONG");
        assert_eq!(E_FAULT.to_i64(), layout::E_FAULT, "E_FAULT");
        assert_eq!(E_IO.to_i64(), layout::E_IO, "E_IO");
        assert_eq!(E_EXIST.to_i64(), layout::E_EXIST, "E_EXIST");
        assert_eq!(E_NOSPC.to_i64(), layout::E_NOSPC, "E_NOSPC");
        assert_eq!(E_NOTEMPTY.to_i64(), layout::E_NOTEMPTY, "E_NOTEMPTY");
        assert_eq!(E_FBIG.to_i64(), layout::E_FBIG, "E_FBIG");
        assert_eq!(E_ACCES.to_i64(), layout::E_ACCES, "E_ACCES");
        assert_eq!(E_NOCALL.to_i64(), layout::E_NOCALL, "E_NOCALL");
        assert_eq!(E_FULL.to_i64(), layout::E_FULL, "E_FULL");
        assert_eq!(E_NOPROC.to_i64(), layout::E_NOPROC, "E_NOPROC");
        assert_eq!(E_RANGE.to_i64(), layout::E_RANGE, "E_RANGE");
        assert_eq!(E_SELF.to_i64(), layout::E_SELF, "E_SELF");
        assert_eq!(E_NOSLOT.to_i64(), layout::E_NOSLOT, "E_NOSLOT");
        assert_eq!(E_NOPROG.to_i64(), layout::E_NOPROG, "E_NOPROG");
        assert_eq!(E_NOCHILD.to_i64(), layout::E_NOCHILD, "E_NOCHILD");
        assert_eq!(E_NOHART.to_i64(), layout::E_NOHART, "E_NOHART");
        assert_eq!(E_NOBLOCK.to_i64(), layout::E_NOBLOCK, "E_NOBLOCK");
        assert_eq!(E_BADF.to_i64(), layout::E_BADF, "E_BADF");
        assert_eq!(E_MFILE.to_i64(), layout::E_MFILE, "E_MFILE");
        assert_eq!(E_NOEXEC.to_i64(), layout::E_NOEXEC, "E_NOEXEC");
        assert_eq!(E_BUSY.to_i64(), layout::E_BUSY, "E_BUSY");
        assert_eq!(E_NOROOM.to_i64(), layout::E_NOROOM, "E_NOROOM");
        assert_eq!(E_PERM.to_i64(), layout::E_PERM, "E_PERM");
        assert_eq!(E_PIPE.to_i64(), layout::E_PIPE, "E_PIPE");
        assert_eq!(E_TIMEDOUT.to_i64(), layout::E_TIMEDOUT, "E_TIMEDOUT");
        assert_eq!(E_NOROUTE.to_i64(), layout::E_NOROUTE, "E_NOROUTE");
        assert_eq!(E_REFUSED.to_i64(), layout::E_REFUSED, "E_REFUSED");
        assert_eq!(E_RESET.to_i64(), layout::E_RESET, "E_RESET");
        assert_eq!(E_AGAIN.to_i64(), layout::E_AGAIN, "E_AGAIN");
        assert_eq!(E_INTR.to_i64(), layout::E_INTR, "E_INTR");
        assert_eq!(E_2BIG.to_i64(), layout::E_2BIG, "E_2BIG");
        assert_eq!(O_TRUNC.to_i64(), layout::O_TRUNC, "O_TRUNC");
        assert_eq!(SEEK_SET.to_i64(), layout::SEEK_SET, "SEEK_SET");
        assert_eq!(SEEK_CUR.to_i64(), layout::SEEK_CUR, "SEEK_CUR");
        assert_eq!(BLOCK_W0.to_i64(), layout::BLOCK_W0, "BLOCK_W0");
        assert_eq!(FS_HEAD_MAGIC.to_i64(), layout::FS_HEAD_MAGIC, "FS_HEAD_MAGIC");
        assert_eq!(FS_HEAD_VERSION.to_i64(), layout::FS_HEAD_VERSION, "FS_HEAD_VERSION");
        assert_eq!(FS_HEAD_BLOCKS.to_i64(), layout::FS_HEAD_BLOCKS, "FS_HEAD_BLOCKS");
        assert_eq!(FS_MAGIC.to_i64(), layout::FS_MAGIC, "FS_MAGIC");
        assert_eq!(FS_HEAD_BOOT.to_i64(), layout::FS_HEAD_BOOT, "FS_HEAD_BOOT");
        assert_eq!(BOOT_MAGIC.to_i64(), layout::BOOT_MAGIC, "BOOT_MAGIC");
        assert_eq!(BOOT_FIRST.to_i64(), layout::BOOT_FIRST, "BOOT_FIRST");
        assert_eq!(BOOT_COUNT.to_i64(), layout::BOOT_COUNT, "BOOT_COUNT");
        assert_eq!(BOOT_PAGE.to_i64(), layout::BOOT_PAGE, "BOOT_PAGE");
        assert_eq!(BOOT_ENTRY.to_i64(), layout::BOOT_ENTRY, "BOOT_ENTRY");
        assert_eq!(FS_VERSION.to_i64(), layout::FS_VERSION, "FS_VERSION");
        assert_eq!(FS_SUPERS.to_i64(), layout::FS_SUPERS, "FS_SUPERS");
        assert_eq!(FS_MAX_BLOCKS.to_i64(), layout::FS_MAX_BLOCKS, "FS_MAX_BLOCKS");
        assert_eq!(RESERVE_BLOCKS.to_i64(), layout::RESERVE_BLOCKS, "RESERVE_BLOCKS");
        assert_eq!(RESERVE_SHARE.to_i64(), layout::RESERVE_SHARE, "RESERVE_SHARE");
        assert_eq!(NODE_MAGIC.to_i64(), layout::NODE_MAGIC, "NODE_MAGIC");
        assert_eq!(FS_SUM_RADIX.to_i64(), layout::FS_SUM_RADIX, "FS_SUM_RADIX");
        assert_eq!(K_INODE.to_i64(), layout::K_INODE, "K_INODE");
        assert_eq!(K_DIRENT.to_i64(), layout::K_DIRENT, "K_DIRENT");
        assert_eq!(K_EXTENT.to_i64(), layout::K_EXTENT, "K_EXTENT");
        assert_eq!(K_INLINE.to_i64(), layout::K_INLINE, "K_INLINE");
        assert_eq!(INLINE_MAX.to_i64(), layout::INLINE_MAX, "INLINE_MAX");
        assert_eq!(RT_NONE.to_i64(), layout::RT_NONE, "RT_NONE");
        assert_eq!(RT_LIVE.to_i64(), layout::RT_LIVE, "RT_LIVE");
        assert_eq!(NO_BLOCK.to_i64(), layout::NO_BLOCK, "NO_BLOCK");
        assert_eq!(T_FILE.to_i64(), layout::T_FILE, "T_FILE");
        assert_eq!(T_DIR.to_i64(), layout::T_DIR, "T_DIR");
        assert_eq!(ROOT_INO.to_i64(), layout::ROOT_INO, "ROOT_INO");
        assert_eq!(NO_INO.to_i64(), layout::NO_INO, "NO_INO");
        assert_eq!(MODE_FILE.to_i64(), layout::MODE_FILE, "MODE_FILE");
        assert_eq!(MODE_DIR.to_i64(), layout::MODE_DIR, "MODE_DIR");
        assert_eq!(MODE_MAX.to_i64(), layout::MODE_MAX, "MODE_MAX");
        assert_eq!(MODE_SETUID.to_i64(), layout::MODE_SETUID, "MODE_SETUID");
        assert_eq!(MODE_SETGID.to_i64(), layout::MODE_SETGID, "MODE_SETGID");
        assert_eq!(i64::try_from(BLOCK_WORDS), Ok(layout::BLOCK_WORDS), "BLOCK_WORDS");
        assert_eq!(i64::try_from(SB_SEQ), Ok(layout::SB_SEQ), "SB_SEQ");
        assert_eq!(i64::try_from(SB_NEXT_INO), Ok(layout::SB_NEXT_INO), "SB_NEXT_INO");
        assert_eq!(i64::try_from(SB_INODES), Ok(layout::SB_INODES), "SB_INODES");
        assert_eq!(i64::try_from(SB_SUM), Ok(layout::SB_SUM), "SB_SUM");
        assert_eq!(i64::try_from(SB_TABLE), Ok(layout::SB_TABLE), "SB_TABLE");
        assert_eq!(i64::try_from(N_LEVEL), Ok(layout::N_LEVEL), "N_LEVEL");
        assert_eq!(i64::try_from(N_COUNT), Ok(layout::N_COUNT), "N_COUNT");
        assert_eq!(i64::try_from(N_USED), Ok(layout::N_USED), "N_USED");
        assert_eq!(i64::try_from(N_SEQ), Ok(layout::N_SEQ), "N_SEQ");
        assert_eq!(i64::try_from(N_SUM), Ok(layout::N_SUM), "N_SUM");
        assert_eq!(i64::try_from(N_ITEMS), Ok(layout::N_ITEMS), "N_ITEMS");
        assert_eq!(i64::try_from(IT_KLEN), Ok(layout::IT_KLEN), "IT_KLEN");
        assert_eq!(i64::try_from(IT_VLEN), Ok(layout::IT_VLEN), "IT_VLEN");
        assert_eq!(i64::try_from(IT_KEY), Ok(layout::IT_KEY), "IT_KEY");
        assert_eq!(i64::try_from(CH_BLOCK), Ok(layout::CH_BLOCK), "CH_BLOCK");
        assert_eq!(i64::try_from(CH_SUM), Ok(layout::CH_SUM), "CH_SUM");
        assert_eq!(i64::try_from(CHILD_WORDS), Ok(layout::CHILD_WORDS), "CHILD_WORDS");
        assert_eq!(i64::try_from(KEY_MAX), Ok(layout::KEY_MAX), "KEY_MAX");
        assert_eq!(i64::try_from(NAME_MAX), Ok(layout::NAME_MAX), "NAME_MAX");
        assert_eq!(i64::try_from(NAME_WORDS), Ok(layout::NAME_WORDS), "NAME_WORDS");
        assert_eq!(i64::try_from(IN_TYPE), Ok(layout::IN_TYPE), "IN_TYPE");
        assert_eq!(i64::try_from(IN_MODE), Ok(layout::IN_MODE), "IN_MODE");
        assert_eq!(i64::try_from(IN_UID), Ok(layout::IN_UID), "IN_UID");
        assert_eq!(i64::try_from(IN_GID), Ok(layout::IN_GID), "IN_GID");
        assert_eq!(i64::try_from(IN_LINKS), Ok(layout::IN_LINKS), "IN_LINKS");
        assert_eq!(i64::try_from(IN_SIZE), Ok(layout::IN_SIZE), "IN_SIZE");
        assert_eq!(i64::try_from(IN_ATIME), Ok(layout::IN_ATIME), "IN_ATIME");
        assert_eq!(i64::try_from(IN_MTIME), Ok(layout::IN_MTIME), "IN_MTIME");
        assert_eq!(i64::try_from(IN_CTIME), Ok(layout::IN_CTIME), "IN_CTIME");
        assert_eq!(i64::try_from(IN_BTIME), Ok(layout::IN_BTIME), "IN_BTIME");
        assert_eq!(i64::try_from(IN_PARENT), Ok(layout::IN_PARENT), "IN_PARENT");
        assert_eq!(i64::try_from(INODE_WORDS), Ok(layout::INODE_WORDS), "INODE_WORDS");
        assert_eq!(i64::try_from(DE_INO), Ok(layout::DE_INO), "DE_INO");
        assert_eq!(i64::try_from(DE_TYPE), Ok(layout::DE_TYPE), "DE_TYPE");
        assert_eq!(i64::try_from(DIRENT_WORDS), Ok(layout::DIRENT_WORDS), "DIRENT_WORDS");
        assert_eq!(i64::try_from(EX_START), Ok(layout::EX_START), "EX_START");
        assert_eq!(i64::try_from(EX_LEN), Ok(layout::EX_LEN), "EX_LEN");
        assert_eq!(i64::try_from(EX_BIRTH), Ok(layout::EX_BIRTH), "EX_BIRTH");
        assert_eq!(i64::try_from(EX_SUMS), Ok(layout::EX_SUMS), "EX_SUMS");
        assert_eq!(i64::try_from(EXT_MAX), Ok(layout::EXT_MAX), "EXT_MAX");
        assert_eq!(i64::try_from(RT_KIND), Ok(layout::RT_KIND), "RT_KIND");
        assert_eq!(i64::try_from(RT_ROOT), Ok(layout::RT_ROOT), "RT_ROOT");
        assert_eq!(i64::try_from(RT_SUM), Ok(layout::RT_SUM), "RT_SUM");
        assert_eq!(i64::try_from(RT_ORIGIN), Ok(layout::RT_ORIGIN), "RT_ORIGIN");
        assert_eq!(i64::try_from(RT_BASE), Ok(layout::RT_BASE), "RT_BASE");
        assert_eq!(i64::try_from(RT_ATTACH), Ok(layout::RT_ATTACH), "RT_ATTACH");
        assert_eq!(i64::try_from(RT_TIME), Ok(layout::RT_TIME), "RT_TIME");
        assert_eq!(i64::try_from(RT_OWNER), Ok(layout::RT_OWNER), "RT_OWNER");
        assert_eq!(i64::try_from(RT_NAME), Ok(layout::RT_NAME), "RT_NAME");
        assert_eq!(i64::try_from(RT_WORDS), Ok(layout::RT_WORDS), "RT_WORDS");
        assert_eq!(i64::try_from(ROOT_MAX), Ok(layout::ROOT_MAX), "ROOT_MAX");
        assert_eq!(i64::try_from(SB_ROOT), Ok(layout::SB_ROOT), "SB_ROOT");
        assert_eq!(i64::try_from(SB_WORDS), Ok(layout::SB_WORDS), "SB_WORDS");
    }
}
