//! The superblocks and the root table they hold: what mounts, what is
//! damage, and what this version refuses.

use std::vec::Vec;

use crate::fs::{Fs, Time};
use crate::layout::*;
use crate::mem::MemStore;
use crate::store::Store;
use crate::tests::{cps, new, remount};

/// Damage word `word` of block `block` in a disk image: its low tryte's
/// low byte xored with 1, a bit the disk lost.
fn flip(image: &mut [u8], block: usize, word: usize) {
    image[(block * PAGE as usize + 3 * word) * 2] ^= 1;
}

/// Set word `word` of superblock `block` in a disk image, and sum it
/// again, so that the superblock is sound and only says something else.
fn set_super_word(image: &mut Vec<u8>, block: usize, word: usize, value: i64) {
    let mut st = MemStore::from_image(image);
    let s = st.load(block as i64).unwrap();
    st.set_word(s, word, value);
    let sum = st.sum_words(s, SB_WORDS as usize, SB_SUM as usize);
    st.set_word(s, SB_SUM as usize, sum);
    *image = st.image();
}

#[test]
fn a_new_filesystem_has_one_live_root() {
    let fs = new(10);
    assert_eq!((fs.live.kind, fs.live.root), (RT_LIVE, fs.root));
    assert_eq!((fs.live.origin, fs.live.base, fs.live.attach, fs.live.owner), (0, 0, ROOT_INO, 0));
    assert_eq!(fs.live.made, Time { secs: 1_800_000_000, nanos: 5 });
    assert_eq!(fs.live.name, [0; NAME_WORDS as usize]);
    assert_eq!(remount(&fs).live, fs.live);
}

#[test]
fn a_root_of_a_kind_this_version_does_not_know_refuses_the_mount() {
    for kind in [RT_LIVE, 2] {
        // a second live root, and an unknown kind
        let mut image = new(10).store.image();
        set_super_word(&mut image, 0, (SB_TABLE + RT_WORDS + RT_KIND) as usize, kind);
        assert_eq!(Fs::new(MemStore::from_image(&image)).mount(), Err(E_NOFS), "kind {kind}");
    }
}

#[test]
fn a_superblock_without_a_live_root_is_damaged() {
    let mut image = new(10).store.image();
    set_super_word(&mut image, 0, (SB_TABLE + RT_KIND) as usize, RT_NONE);
    assert_eq!(Fs::new(MemStore::from_image(&image)).mount(), Err(E_IO));
}

#[test]
fn the_whole_root_table_is_summed() {
    // The last word of the last entry: a sum that stopped short of the
    // table's end would let a damaged entry pass for a sound one.
    let mut image = new(10).store.image();
    flip(&mut image, 0, SB_WORDS as usize - 1);
    assert_eq!(Fs::new(MemStore::from_image(&image)).mount(), Err(E_IO));
}

#[test]
fn a_commit_the_disk_refuses_leaves_the_live_root_as_it_was() {
    let mut fs = new(10);
    let before = fs.live;
    fs.store.cut_after(0, 0);
    fs.create(ROOT_INO, &cps("d"), T_DIR, MODE_DIR).unwrap();
    assert_ne!(fs.root, before.root, "the change moves the root");
    assert_eq!(fs.commit(), Err(E_IO));
    assert_eq!(fs.live, before);
}
