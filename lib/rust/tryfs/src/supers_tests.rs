//! The superblocks and the root table they hold: what mounts, what is
//! damage, and what this version refuses.

use std::vec::Vec;

use crate::check::check;
use crate::fs::{Boot, Fs, Root, Super, Time, read_root, word_of, write_root};
use crate::layout::*;
use crate::mem::MemStore;
use crate::store::Store;
use crate::tests::{cps, names, new, remount};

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
    assert_eq!(
        (fs.live.origin, fs.live.base, fs.live.attach, fs.live.owner),
        (0, 0, ROOT_INO, 0)
    );
    assert_eq!(
        fs.live.made,
        Time {
            secs: 1_800_000_000,
            nanos: 5
        }
    );
    assert_eq!(fs.live.name, [0; NAME_WORDS as usize]);
    assert_eq!(remount(&fs).live, fs.live);
}

#[test]
fn a_root_of_a_kind_this_version_does_not_know_refuses_the_mount() {
    for kind in [RT_LIVE, 2] {
        // a second live root, and an unknown kind
        let mut image = new(10).store.image();
        set_super_word(
            &mut image,
            0,
            (SB_TABLE + RT_WORDS + RT_KIND) as usize,
            kind,
        );
        assert_eq!(
            Fs::new(MemStore::from_image(&image)).mount(),
            Err(E_NOFS),
            "kind {kind}"
        );
    }
}

#[test]
fn a_superblock_without_a_live_root_is_damaged() {
    // Both, or the mount falls back to the other one.
    let mut image = new(10).store.image();
    for b in 0..FS_SUPERS as usize {
        set_super_word(&mut image, b, (SB_TABLE + RT_KIND) as usize, RT_NONE);
    }
    let mut fs = Fs::new(MemStore::from_image(&image));
    assert_eq!(fs.mount(), Err(E_IO));
    assert_eq!(fs.supers, [Super::Damaged, Super::Damaged]);
}

#[test]
fn the_whole_root_table_is_summed() {
    // The last word of the last entry: a sum that stopped short of the
    // table's end would let a damaged entry pass for a sound one. Block
    // 1 is sound, so the mount falls back to it.
    let mut image = new(10).store.image();
    flip(&mut image, 0, SB_WORDS as usize - 1);
    let mut fs = Fs::new(MemStore::from_image(&image));
    assert_eq!(fs.mount(), Ok(()));
    assert_eq!(fs.supers, [Super::Damaged, Super::Good(1)]);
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

#[test]
fn every_entry_past_the_live_one_is_checked_for_its_kind() {
    for i in [1, ROOT_MAX - 1] {
        let mut image = new(10).store.image();
        set_super_word(
            &mut image,
            0,
            (SB_TABLE + i * RT_WORDS + RT_KIND) as usize,
            2,
        );
        assert_eq!(
            Fs::new(MemStore::from_image(&image)).mount(),
            Err(E_NOFS),
            "entry {i}"
        );
    }
}

#[test]
fn the_live_entry_sits_where_the_layout_says() {
    let mut fs = Fs::new(MemStore::new(10));
    fs.now = Time {
        secs: 1_800_000_000,
        nanos: 5,
    };
    fs.owner = (7, 8);
    fs.format(10).unwrap();
    let mut st = MemStore::from_image(&fs.store.image());
    let s = st.load(0).unwrap();
    let w = |k: i64| st.word(s, (SB_TABLE + k) as usize);
    assert_eq!(w(RT_KIND), RT_LIVE);
    assert_eq!(w(RT_ROOT), fs.root);
    assert_eq!(w(RT_SUM), 0);
    assert_eq!(w(RT_ORIGIN), 0);
    assert_eq!(w(RT_BASE), 0);
    assert_eq!(w(RT_ATTACH), ROOT_INO);
    assert_eq!((w(RT_TIME), w(RT_TIME + 1)), (1_800_000_000, 5));
    assert_eq!(w(RT_OWNER), 7);
    for k in 0..NAME_WORDS {
        assert_eq!(w(RT_NAME + k), 0, "name word {k}");
    }
}

#[test]
fn a_root_entry_reads_and_writes_each_field_at_its_offset() {
    let r = Root {
        kind: 101,
        root: 102,
        sum: 103,
        origin: 104,
        base: 105,
        attach: 106,
        made: Time {
            secs: 107,
            nanos: 108,
        },
        owner: 109,
        name: core::array::from_fn(|i| 200 + i as i64),
    };
    let at = (SB_TABLE + 3 * RT_WORDS) as usize;
    let mut st = MemStore::new(2);
    let s = st.load(0).unwrap();
    write_root(&mut st, s, at, &r);
    let expect = [
        (RT_KIND, 101),
        (RT_ROOT, 102),
        (RT_SUM, 103),
        (RT_ORIGIN, 104),
        (RT_BASE, 105),
        (RT_ATTACH, 106),
        (RT_TIME, 107),
        (RT_TIME + 1, 108),
        (RT_OWNER, 109),
    ];
    for (k, v) in expect {
        assert_eq!(st.word(s, at + k as usize), v, "word {k}");
    }
    for k in 0..NAME_WORDS {
        assert_eq!(
            st.word(s, at + (RT_NAME + k) as usize),
            200 + k,
            "name word {k}"
        );
    }
    // And the other way: words placed by offset read back as the fields.
    let mut st2 = MemStore::new(2);
    let s2 = st2.load(0).unwrap();
    for (k, v) in expect {
        st2.set_word(s2, at + k as usize, v);
    }
    for k in 0..NAME_WORDS {
        st2.set_word(s2, at + (RT_NAME + k) as usize, 200 + k);
    }
    assert_eq!(read_root(&st2, s2, at), r);
}

#[test]
fn the_boot_record_is_kept_through_commits() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: 5, count: 2, page: 1, entry: FW_BOOT });
    assert!(fs.alloc_at(5) && fs.alloc_at(6));
    fs.commit().unwrap();
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let again = remount(&fs);
    assert_eq!(again.boot, Some(Boot { first: 5, count: 2, page: 1, entry: FW_BOOT }));
    assert!(again.in_use(5) && again.in_use(6) && !again.in_use(7));
}

#[test]
fn a_boot_record_cannot_name_a_superblock() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: FS_SUPERS - 1, count: 1, page: 1, entry: FW_BOOT });
    // Into both superblocks: a commit writes one, and the mount would fall
    // back to the other, which has no record.
    fs.commit_both().unwrap();
    assert_eq!(Fs::new(MemStore::from_image(&fs.store.image())).mount(), Err(E_IO));
}

#[test]
fn the_boot_record_is_written_to_words_3_to_8() {
    // Raw words, not a read back through the crate: a read and a write
    // that agreed on the wrong words would pass a round trip, and the
    // boot ROM reads these words, not this crate. Both superblocks, each
    // as its own commit wrote it.
    let mut image = new(20).store.image();
    let eight = word_of(BOOT_ENTRY) + 1;
    for b in 0..FS_SUPERS as usize {
        set_super_word(&mut image, b, eight, 9); // a word 8 that is not 0
    }
    let mut fs = Fs::new(MemStore::from_image(&image));
    fs.mount().unwrap();
    fs.boot = Some(Boot { first: 5, count: 2, page: 111, entry: 222 });
    assert!(fs.alloc_at(5) && fs.alloc_at(6));
    fs.commit_both().unwrap();
    let st = MemStore::from_image(&fs.store.image());
    for b in 0..FS_SUPERS as usize {
        let w = |at: i64| st.word(b, word_of(at));
        assert_eq!(
            [w(FS_HEAD_BOOT), w(BOOT_FIRST), w(BOOT_COUNT), w(BOOT_PAGE), w(BOOT_ENTRY)],
            [BOOT_MAGIC, 5, 2, 111, 222],
            "block {b}"
        );
        assert_eq!(st.word(b, eight), 0, "block {b}'s word 8");
    }
}

#[test]
fn the_boot_record_is_read_from_words_3_to_7() {
    let mut image = new(20).store.image();
    for (at, w) in [
        (FS_HEAD_BOOT, BOOT_MAGIC),
        (BOOT_FIRST, 5),
        (BOOT_COUNT, 2),
        (BOOT_PAGE, 111),
        (BOOT_ENTRY, 222),
    ] {
        set_super_word(&mut image, 0, word_of(at), w);
    }
    let mut fs = Fs::new(MemStore::from_image(&image));
    fs.mount().unwrap();
    assert_eq!(fs.boot, Some(Boot { first: 5, count: 2, page: 111, entry: 222 }));
    assert!(fs.in_use(5) && fs.in_use(6) && !fs.in_use(7));
    // Without the magic there is no record, whatever the other words say.
    set_super_word(&mut image, 0, word_of(FS_HEAD_BOOT), 0);
    let mut fs = Fs::new(MemStore::from_image(&image));
    fs.mount().unwrap();
    assert_eq!(fs.boot, None);
    assert!(!fs.in_use(5));
}

#[test]
fn a_changed_boot_record_is_a_change_an_abort_undoes() {
    let mut fs = new(20);
    let record = Some(Boot { first: 5, count: 1, page: 1, entry: FW_BOOT });
    fs.boot = record;
    assert!(fs.changed());
    fs.abort();
    assert_eq!(fs.boot, None);
    assert!(!fs.changed());
    fs.boot = record;
    fs.commit().unwrap();
    fs.boot = None;
    fs.abort();
    assert_eq!(fs.boot, record);
    // And a record taken away goes from the disk: from both superblocks
    // once both are written (commit 3, in block 1, had it).
    fs.boot = None;
    fs.commit_both().unwrap();
    let again = remount(&fs);
    assert_eq!(again.boot, None);
    let st = MemStore::from_image(&fs.store.image());
    for b in 0..FS_SUPERS as usize {
        assert_eq!(st.word(b, word_of(FS_HEAD_BOOT)), 0, "block {b}");
    }
}

#[test]
fn a_boot_record_must_lie_within_the_disk() {
    for (first, count) in [(FS_SUPERS, 0), (19, 2)] {
        let mut fs = new(20);
        fs.boot = Some(Boot { first, count, page: 1, entry: FW_BOOT });
        fs.commit_both().unwrap(); // both, or the mount falls back
        let got = Fs::new(MemStore::from_image(&fs.store.image())).mount();
        assert_eq!(got, Err(E_IO), "first {first}, count {count}");
    }
}

#[test]
fn format_writes_both_superblocks() {
    let fs = new(10);
    assert_eq!(fs.seq, 2);
    assert_eq!(fs.free_blocks(), 10 - 3); // two superblocks and the leaf
    let again = remount(&fs);
    assert_eq!((again.supers, again.super_used), ([Super::Good(2), Super::Good(1)], 0));
}

#[test]
fn each_commit_writes_the_other_superblock() {
    let mut fs = new(10);
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let again = remount(&fs);
    assert_eq!((again.supers, again.super_used, again.seq), ([Super::Good(2), Super::Good(3)], 1, 3));
    fs.create(ROOT_INO, &cps("g"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert_eq!(remount(&fs).supers, [Super::Good(4), Super::Good(3)]);
}

#[test]
fn a_damaged_superblock_mounts_from_the_other() {
    let mut fs = new(10);
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3, in block 1
    let mut image = fs.store.image();
    flip(&mut image, 1, SB_INODES as usize);
    let mut back = Fs::new(MemStore::from_image(&image));
    back.mount().unwrap();
    assert_eq!((back.supers, back.super_used), ([Super::Good(2), Super::Damaged], 0));
    assert!(names(&mut back, ROOT_INO).is_empty()); // commit 2's state
    assert_eq!(check(&mut back), ["superblock 1: damaged (its sum or its fields are wrong)"]);
}

#[test]
fn both_superblocks_damaged_is_e_io() {
    let mut image = new(10).store.image();
    flip(&mut image, 0, SB_INODES as usize);
    flip(&mut image, 1, SB_INODES as usize);
    let before = image.clone();
    let mut fs = Fs::new(MemStore::from_image(&image));
    assert_eq!(fs.mount(), Err(E_IO));
    assert_eq!(fs.supers, [Super::Damaged, Super::Damaged]);
    assert_eq!(fs.store.image(), before); // mount wrote nothing
}

#[test]
fn a_superblock_in_the_wrong_block_is_damaged() {
    let fs = new(10);
    let mut image = fs.store.image();
    let w = 2 * PAGE as usize; // bytes in a block
    let one = image[w..2 * w].to_vec();
    image[..w].copy_from_slice(&one); // commit 1, odd, in block 0
    let mut back = Fs::new(MemStore::from_image(&image));
    back.mount().unwrap();
    assert_eq!(back.supers, [Super::Damaged, Super::Good(1)]);
}

#[test]
fn a_disk_of_version_3_is_no_filesystem() {
    let mut image = new(10).store.image();
    for b in 0..FS_SUPERS as usize {
        set_super_word(&mut image, b, 1, 3); // FS_HEAD_VERSION, word 1
    }
    let before = image.clone();
    let mut fs = Fs::new(MemStore::from_image(&image));
    assert_eq!(fs.mount(), Err(E_NOFS));
    assert_eq!(fs.supers, [Super::Missing, Super::Missing]);
    assert_eq!(fs.store.image(), before);
}

#[test]
fn the_newest_tree_damaged_mounts_the_one_before() {
    let mut fs = new(10);
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3: its root is fs.root
    let mut image = fs.store.image();
    flip(&mut image, fs.root as usize, N_ITEMS as usize + 2);
    let mut back = Fs::new(MemStore::from_image(&image));
    back.mount().unwrap();
    assert_eq!((back.supers, back.super_used), ([Super::Good(2), Super::TreeDamaged(3)], 0));
    assert!(names(&mut back, ROOT_INO).is_empty());
    assert_eq!(check(&mut back), ["superblock 1: commit 3's tree is damaged"]);
}

#[test]
fn a_damaged_block_0_keeps_the_kernels_blocks_and_heals() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: 5, count: 2, page: 1, entry: FW_BOOT });
    assert!(fs.alloc_at(5) && fs.alloc_at(6));
    fs.commit_both().unwrap(); // commits 3 and 4: block 0 is the newer
    let mut image = fs.store.image();
    flip(&mut image, 0, SB_INODES as usize);
    let mut back = Fs::new(MemStore::from_image(&image));
    back.mount().unwrap();
    assert_eq!((back.super_used, back.boot.map(|b| b.first)), (1, Some(5)));
    assert!(back.in_use(5) && back.in_use(6));
    assert_eq!(check(&mut back), [
        "superblock 0: damaged (its sum or its fields are wrong)",
        "the disk may not boot until the next commit rewrites block 0",
    ]);
    back.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    back.commit().unwrap(); // commit 4 again, into block 0
    let healed = remount(&back);
    assert_eq!(healed.supers, [Super::Good(4), Super::Good(3)]);
    let at = ((FS_HEAD_BOOT - BLOCK_W0) / 3) as usize; // block 0's record, read raw, as the firmware does
    assert_eq!(MemStore::from_image(&back.store.image()).word(0, at), BOOT_MAGIC);
}

#[test]
fn fewer_than_three_blocks_is_no_filesystem() {
    let mut fs = Fs::new(MemStore::new(4));
    assert_eq!(fs.format(FS_SUPERS), Err(E_INVAL));
}

#[test]
fn newest_seq_reads_both_superblocks() {
    let mut fs = new(10);
    assert_eq!(fs.newest_seq(), Ok(2));
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert_eq!(fs.newest_seq(), Ok(3));
}

#[test]
fn reset_forgets_what_mount_learned() {
    let mut fs = remount(&new(10));
    fs.reset();
    assert_eq!((fs.supers, fs.super_used, fs.boot, fs.live), ([Super::Missing; 2], 0, None, Root::EMPTY));
}

#[test]
fn format_keeps_the_boot_record_block_0_had() {
    let record = Boot { first: 5, count: 2, page: 1, entry: FW_BOOT };
    let mut fs = new(20);
    fs.boot = Some(record);
    assert!(fs.alloc_at(5) && fs.alloc_at(6));
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit_both().unwrap();
    let mut again = Fs::new(MemStore::from_image(&fs.store.image()));
    again.format(20).unwrap();
    assert!(names(&mut again, ROOT_INO).is_empty(), "a new, empty filesystem");
    assert_eq!(again.boot, Some(record));
    // Raw, in both superblocks: the boot ROM reads block 0's words.
    let st = MemStore::from_image(&again.store.image());
    for b in 0..FS_SUPERS as usize {
        let w = |at: i64| st.word(b, word_of(at));
        assert_eq!(
            [w(FS_HEAD_BOOT), w(BOOT_FIRST), w(BOOT_COUNT), w(BOOT_PAGE), w(BOOT_ENTRY)],
            [BOOT_MAGIC, 5, 2, 1, FW_BOOT],
            "block {b}"
        );
    }
    let back = remount(&again);
    assert!(back.in_use(5) && back.in_use(6) && !back.in_use(7));
}

#[test]
fn a_fallback_walks_its_tree_afresh() {
    // Copy-on-write copies only the path to a change, so the newer tree
    // shares leaves with the older, and a walk of the newer that stops at
    // the damage has marked some of them already. Walked again on top of
    // those marks, the older tree would look like blocks used twice.
    let mut fs = new(60);
    let mut last = None;
    for i in 0..300 {
        last = Some(fs.create(ROOT_INO, &cps(&std::format!("m{i:03}")), T_FILE, MODE_FILE).unwrap());
    }
    fs.commit().unwrap(); // commit 3, in block 1
    let three = remount(&fs);
    // The newest inode's record: the last key, so the last leaf alone
    // changes, and the walk reaches it after every shared one.
    let mut node = last.unwrap();
    node.mode = 0o600;
    fs.iput(&node).unwrap();
    fs.commit().unwrap(); // commit 4, in block 0
    let four = remount(&fs);
    let blocks = FS_SUPERS..60;
    let new: Vec<i64> = blocks.clone().filter(|&b| four.in_use(b) && !three.in_use(b) && b != four.root).collect();
    let shared = blocks.filter(|&b| four.in_use(b) && three.in_use(b)).count();
    assert_eq!((new.len(), shared > 0), (1, true), "one new leaf, and leaves shared before it");
    let mut image = fs.store.image();
    flip(&mut image, new[0] as usize, N_ITEMS as usize + 2);
    let mut back = Fs::new(MemStore::from_image(&image));
    back.mount().unwrap();
    assert_eq!((back.supers, back.super_used), ([Super::TreeDamaged(4), Super::Good(3)], 1));
    assert_eq!(names(&mut back, ROOT_INO).len(), 300);
}

#[test]
fn a_failed_mount_leaves_the_newest_sound_root_to_report_on() {
    // sbin/fsck walks `root` after a failed mount to say where the damage
    // is: the newest sound superblock's tree, not the last one tried.
    let mut fs = new(10);
    let two = fs.root;
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3, in block 1
    let three = fs.root;
    assert_ne!(two, three);
    let mut image = fs.store.image();
    for b in [two, three] {
        flip(&mut image, b as usize, N_ITEMS as usize + 2);
    }
    let mut back = Fs::new(MemStore::from_image(&image));
    assert_eq!(back.mount(), Err(E_IO));
    assert_eq!(back.supers, [Super::TreeDamaged(2), Super::TreeDamaged(3)]);
    assert_eq!(back.root, three);
    // With no sound superblock there is no tree to name.
    let mut image = fs.store.image();
    for b in 0..FS_SUPERS as usize {
        flip(&mut image, b, SB_INODES as usize);
    }
    let mut back = Fs::new(MemStore::from_image(&image));
    back.root = 7;
    assert_eq!(back.mount(), Err(E_IO));
    assert_eq!(back.root, 0);
}

#[test]
fn a_block_0_whose_tree_is_damaged_still_boots() {
    // Its boot record and the kernel's blocks are whole, so check names
    // the tree and says nothing about booting.
    let mut fs = new(20);
    fs.boot = Some(Boot { first: 5, count: 2, page: 1, entry: FW_BOOT });
    assert!(fs.alloc_at(5) && fs.alloc_at(6));
    fs.commit().unwrap(); // commit 3, in block 1, with the record
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 4, in block 0, a new root
    let mut image = fs.store.image();
    flip(&mut image, fs.root as usize, N_ITEMS as usize + 2);
    let mut back = Fs::new(MemStore::from_image(&image));
    back.mount().unwrap();
    assert_eq!((back.supers, back.boot.map(|b| b.first)), ([Super::TreeDamaged(4), Super::Good(3)], Some(5)));
    assert_eq!(check(&mut back), ["superblock 0: commit 4's tree is damaged"]);
}

#[test]
fn a_root_of_an_unknown_kind_in_the_older_superblock_refuses_the_mount() {
    // Block 1 holds commit 1, the older: a newer version's entry there
    // refuses the mount as much as one in the newer superblock does.
    let mut image = new(10).store.image();
    set_super_word(&mut image, 1, (SB_TABLE + RT_WORDS + RT_KIND) as usize, RT_LIVE);
    let before = image.clone();
    let mut fs = Fs::new(MemStore::from_image(&image));
    assert_eq!(fs.mount(), Err(E_NOFS));
    assert_eq!(fs.supers, [Super::Good(2), Super::Newer]);
    assert_eq!(fs.store.image(), before);
}

#[test]
fn a_superblock_naming_a_root_or_size_it_cannot_have_is_damaged() {
    for (word, value) in [
        (SB_ROOT as usize, FS_SUPERS - 1),
        (SB_ROOT as usize, 10), // the disk's end: new(10) has blocks 0 to 9
        (word_of(FS_HEAD_BLOCKS), FS_SUPERS),
        (word_of(FS_HEAD_BLOCKS), FS_MAX_BLOCKS + 1),
    ] {
        let mut image = new(10).store.image();
        set_super_word(&mut image, 0, word, value);
        let mut fs = Fs::new(MemStore::from_image(&image));
        assert_eq!(fs.mount(), Ok(()), "word {word} = {value}");
        assert_eq!(fs.supers, [Super::Damaged, Super::Good(1)], "word {word} = {value}");
    }
}
