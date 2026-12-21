// crates/tryfs/src/tree.rs, as far as the modules ported so far need
// it: the longest value an item holds, which an extent's is sized by.
// The tree itself comes with the file system (the port's next step).

use layout::INODE_WORDS;

// Words in the longest value, an inode's. An extent's, EX_SUMS +
// EXT_MAX words, is exactly as long (extent.tst's test
// an_extent_fills_the_longest_value holds that, as tree.rs's assert
// does).
pub const VALUE_MAX: Word = INODE_WORDS;
