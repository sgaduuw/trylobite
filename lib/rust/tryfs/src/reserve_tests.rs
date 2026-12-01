//! The blocks a full disk keeps back for the calls that free space.

use crate::fs::Fs;
use crate::layout::*;
use crate::mem::MemStore;

#[test]
fn the_reserve_is_a_share_of_the_disk_up_to_reserve_blocks() {
    // Only the count matters: a 19,683-block image would take 775 MB.
    let mut fs = Fs::new(MemStore::new(3));
    for (blocks, want) in [
        (3, 0),
        (26, 0),
        (27, 1),
        (150, 5),
        (243, 9),
        (728, 26),
        (729, 27),
        (FS_MAX_BLOCKS, 27),
    ] {
        fs.blocks = blocks;
        assert_eq!(fs.reserve(), want, "{blocks} blocks");
    }
}
