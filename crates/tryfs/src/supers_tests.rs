//! The superblocks and the root table they hold: what mounts, what is
//! damage, and what this version refuses.

use trynum::Word;

use std::string::String;
use std::vec::Vec;

use crate::check::check;
use crate::data_tests::put;
use crate::fs::{Boot, Fs, Root, Super, Time, read_root, word_of, write_root};
use crate::consts::*;
use crate::fs::SUPERS;
use crate::mem::MemStore;
use crate::node;
use crate::store::Store;
use crate::tests::{cps, flip, names, new, remount, w, PAGE_LEN};
use crate::tree::Item;
use crate::Key;

/// Set word `word` of superblock `block` in a disk image, and sum it
/// again, so that the superblock is sound and only says something else.
fn set_super_word(image: &mut Vec<u8>, block: usize, word: usize, value: i64) {
    let mut st = MemStore::from_image(image).unwrap();
    let s = st.load(Word::new(block as i64)).unwrap();
    st.set_word(s, word, Word::new(value));
    let sum = st.sum_words(s, SB_WORDS as usize, SB_SUM as usize).to_i64();
    st.set_word(s, SB_SUM as usize, Word::new(sum));
    *image = st.image();
}

#[test]
fn a_new_filesystem_has_one_live_root() {
    let fs = new(10);
    assert_eq!((fs.live.kind, fs.live.root), (RT_LIVE, fs.root));
    assert_eq!(
        (fs.live.origin, fs.live.base, fs.live.attach, fs.live.owner),
        (w(0), w(0), ROOT_INO, w(0))
    );
    assert_eq!(
        fs.live.made,
        Time {
            secs: w(1_800_000_000),
            nanos: w(5)
        }
    );
    assert_eq!(fs.live.name, [Word::ZERO; NAME_WORDS]);
    assert_eq!(remount(&fs).live, fs.live);
}

#[test]
fn a_root_of_a_kind_this_version_does_not_know_refuses_the_mount() {
    for kind in [RT_LIVE, w(2)] {
        // a second live root, and an unknown kind
        let mut image = new(10).store.image();
        set_super_word(
            &mut image,
            0,
            (SB_TABLE + RT_WORDS + RT_KIND) as usize,
            kind.to_i64(),
        );
        assert_eq!(
            Fs::new(MemStore::from_image(&image).unwrap()).mount(),
            Err(E_NOFS),
            "kind {}",
            kind.to_i64()
        );
    }
}

#[test]
fn a_superblock_without_a_live_root_is_damaged() {
    // Both, or the mount falls back to the other one.
    let mut image = new(10).store.image();
    for b in 0..SUPERS {
        set_super_word(&mut image, b, (SB_TABLE + RT_KIND) as usize, RT_NONE.to_i64());
    }
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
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
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    assert_eq!(fs.mount(), Ok(()));
    assert_eq!(fs.supers, [Super::Damaged, Super::Good(w(1))]);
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
            Fs::new(MemStore::from_image(&image).unwrap()).mount(),
            Err(E_NOFS),
            "entry {i}"
        );
    }
}

#[test]
fn the_live_entry_sits_where_the_layout_says() {
    let mut fs = Fs::new(MemStore::new(10));
    fs.now = Time {
        secs: w(1_800_000_000),
        nanos: w(5),
    };
    fs.owner = (w(7), w(8));
    fs.format(w(10)).unwrap();
    let mut st = MemStore::from_image(&fs.store.image()).unwrap();
    let s = st.load(Word::new(0)).unwrap();
    let at = |k: usize| st.word(s, SB_TABLE + k).to_i64();
    assert_eq!(at(RT_KIND), RT_LIVE.to_i64());
    assert_eq!(at(RT_ROOT), fs.root.to_i64());
    // RT_SUM is the root node's sum, read raw from the node's block, and
    // not 0, so that the comparison says something.
    let rs = st.load(fs.root).unwrap();
    let root_sum = st.word(rs, N_SUM as usize).to_i64();
    assert_ne!(root_sum, 0);
    let s = st.load(Word::new(0)).unwrap();
    let at = |k: usize| st.word(s, SB_TABLE + k).to_i64();
    assert_eq!(at(RT_SUM), root_sum);
    assert_eq!(at(RT_ORIGIN), 0);
    assert_eq!(at(RT_BASE), 0);
    assert_eq!(at(RT_ATTACH), ROOT_INO.to_i64());
    assert_eq!((at(RT_TIME), at(RT_TIME + 1)), (1_800_000_000, 5));
    assert_eq!(at(RT_OWNER), 7);
    for k in 0..NAME_WORDS {
        assert_eq!(at(RT_NAME + k), 0, "name word {k}");
    }
}

#[test]
fn a_root_entry_reads_and_writes_each_field_at_its_offset() {
    let r = Root {
        kind: w(101),
        root: w(102),
        sum: w(103),
        origin: w(104),
        base: w(105),
        attach: w(106),
        made: Time {
            secs: w(107),
            nanos: w(108),
        },
        owner: w(109),
        name: core::array::from_fn(|i| w(200 + i as i64)),
    };
    let at = (SB_TABLE + 3 * RT_WORDS) as usize;
    let mut st = MemStore::new(2);
    let s = st.load(Word::new(0)).unwrap();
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
        assert_eq!(st.word(s, at + k as usize).to_i64(), v, "word {k}");
    }
    for k in 0..NAME_WORDS {
        assert_eq!(
            st.word(s, at + RT_NAME + k).to_i64(),
            200 + k as i64,
            "name word {k}"
        );
    }
    // And the other way: words placed by offset read back as the fields.
    let mut st2 = MemStore::new(2);
    let s2 = st2.load(Word::new(0)).unwrap();
    for (k, v) in expect {
        st2.set_word(s2, at + k as usize, Word::new(v));
    }
    for k in 0..NAME_WORDS {
        st2.set_word(s2, at + RT_NAME + k, w(200 + k as i64));
    }
    assert_eq!(read_root(&st2, s2, at), r);
}

#[test]
fn the_boot_record_is_kept_through_commits() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: w(5), count: w(2), page: w(1), entry: FW_BOOT });
    assert!(fs.alloc_at(w(5)) && fs.alloc_at(w(6)));
    fs.commit().unwrap();
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let again = remount(&fs);
    assert_eq!(again.boot, Some(Boot { first: w(5), count: w(2), page: w(1), entry: FW_BOOT }));
    assert!(again.in_use(w(5)) && again.in_use(w(6)) && !again.in_use(w(7)));
}

#[test]
fn a_boot_record_cannot_name_a_superblock() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: FS_SUPERS - w(1), count: w(1), page: w(1), entry: FW_BOOT });
    // Into both superblocks: a commit writes one, and the mount would fall
    // back to the other, which has no record.
    fs.commit_both().unwrap();
    assert_eq!(Fs::new(MemStore::from_image(&fs.store.image()).unwrap()).mount(), Err(E_IO));
}

#[test]
fn the_boot_record_is_written_to_words_3_to_8() {
    // Raw words, not a read back through the crate: a read and a write
    // that agreed on the wrong words would pass a round trip, and the
    // boot ROM reads these words, not this crate. Both superblocks, each
    // as its own commit wrote it.
    let mut image = new(20).store.image();
    let eight = word_of(BOOT_ENTRY) + 1;
    for b in 0..SUPERS {
        set_super_word(&mut image, b, eight, 9); // a word 8 that is not 0
    }
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    fs.boot = Some(Boot { first: w(5), count: w(2), page: w(111), entry: w(222) });
    assert!(fs.alloc_at(w(5)) && fs.alloc_at(w(6)));
    fs.commit_both().unwrap();
    let st = MemStore::from_image(&fs.store.image()).unwrap();
    for b in 0..index(FS_SUPERS) {
        let at = |o: Word| st.word(b, word_of(o));
        assert_eq!(
            [at(FS_HEAD_BOOT), at(BOOT_FIRST), at(BOOT_COUNT), at(BOOT_PAGE), at(BOOT_ENTRY)],
            [BOOT_MAGIC, w(5), w(2), w(111), w(222)],
            "block {b}"
        );
        assert_eq!(st.word(b, eight).to_i64(), 0, "block {b}'s word 8");
    }
}

#[test]
fn the_boot_record_is_read_from_words_3_to_7() {
    let mut image = new(20).store.image();
    for (at, w) in [
        (FS_HEAD_BOOT, BOOT_MAGIC),
        (BOOT_FIRST, w(5)),
        (BOOT_COUNT, w(2)),
        (BOOT_PAGE, w(111)),
        (BOOT_ENTRY, w(222)),
    ] {
        set_super_word(&mut image, 0, word_of(at), w.to_i64());
    }
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    assert_eq!(fs.boot, Some(Boot { first: w(5), count: w(2), page: w(111), entry: w(222) }));
    assert!(fs.in_use(w(5)) && fs.in_use(w(6)) && !fs.in_use(w(7)));
    // Without the magic there is no record, whatever the other words say.
    set_super_word(&mut image, 0, word_of(FS_HEAD_BOOT), 0);
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    assert_eq!(fs.boot, None);
    assert!(!fs.in_use(w(5)));
}

#[test]
fn a_changed_boot_record_is_a_change_an_abort_undoes() {
    let mut fs = new(20);
    let record = Some(Boot { first: w(5), count: w(1), page: w(1), entry: FW_BOOT });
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
    let st = MemStore::from_image(&fs.store.image()).unwrap();
    for b in 0..SUPERS {
        assert_eq!(st.word(b, word_of(FS_HEAD_BOOT)).to_i64(), 0, "block {b}");
    }
}

#[test]
fn a_boot_record_must_lie_within_the_disk() {
    for (first, count) in [(FS_SUPERS, 0), (w(19), 2)] {
        let mut fs = new(20);
        fs.boot = Some(Boot { first, count: w(count), page: w(1), entry: FW_BOOT });
        fs.commit_both().unwrap(); // both, or the mount falls back
        let got = Fs::new(MemStore::from_image(&fs.store.image()).unwrap()).mount();
        assert_eq!(got, Err(E_IO), "first {}, count {count}", first.to_i64());
    }
}

#[test]
fn format_writes_both_superblocks() {
    let fs = new(10);
    assert_eq!(fs.seq, w(2));
    assert_eq!(fs.free_blocks(), w(10 - 3)); // two superblocks and the leaf
    let again = remount(&fs);
    assert_eq!((again.supers, again.super_used), ([Super::Good(w(2)), Super::Good(w(1))], 0));
}

#[test]
fn each_commit_writes_the_other_superblock() {
    let mut fs = new(10);
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let again = remount(&fs);
    assert_eq!((again.supers, again.super_used, again.seq), ([Super::Good(w(2)), Super::Good(w(3))], 1, w(3)));
    fs.create(ROOT_INO, &cps("g"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert_eq!(remount(&fs).supers, [Super::Good(w(4)), Super::Good(w(3))]);
}

#[test]
fn a_damaged_superblock_mounts_from_the_other() {
    let mut fs = new(10);
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3, in block 1
    let mut image = fs.store.image();
    flip(&mut image, 1, SB_INODES as usize);
    let mut back = Fs::new(MemStore::from_image(&image).unwrap());
    back.mount().unwrap();
    assert_eq!((back.supers, back.super_used), ([Super::Good(w(2)), Super::Damaged], 0));
    assert!(names(&mut back, ROOT_INO.to_i64()).is_empty()); // commit 2's state
    assert_eq!(check(&mut back), ["superblock 1: damaged (its sum or its fields are wrong)"]);
}

#[test]
fn both_superblocks_damaged_is_e_io() {
    let mut image = new(10).store.image();
    flip(&mut image, 0, SB_INODES as usize);
    flip(&mut image, 1, SB_INODES as usize);
    let before = image.clone();
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    assert_eq!(fs.mount(), Err(E_IO));
    assert_eq!(fs.supers, [Super::Damaged, Super::Damaged]);
    assert_eq!(fs.store.image(), before); // mount wrote nothing
}

#[test]
fn a_superblock_in_the_wrong_block_is_damaged() {
    let fs = new(10);
    let mut image = fs.store.image();
    let bytes = 2 * index(PAGE); // in a block
    let one = image[bytes..2 * bytes].to_vec();
    image[..bytes].copy_from_slice(&one); // commit 1, odd, in block 0
    let mut back = Fs::new(MemStore::from_image(&image).unwrap());
    back.mount().unwrap();
    assert_eq!(back.supers, [Super::Damaged, Super::Good(w(1))]);
}

#[test]
fn a_disk_of_version_3_is_no_filesystem() {
    let mut image = new(10).store.image();
    for b in 0..SUPERS {
        set_super_word(&mut image, b, 1, 3); // FS_HEAD_VERSION, word 1
    }
    let before = image.clone();
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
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
    flip(&mut image, index(fs.root), N_ITEMS as usize + 2);
    let mut back = Fs::new(MemStore::from_image(&image).unwrap());
    back.mount().unwrap();
    assert_eq!((back.supers, back.super_used), ([Super::Good(w(2)), Super::TreeDamaged(w(3))], 0));
    assert!(names(&mut back, ROOT_INO.to_i64()).is_empty());
    assert_eq!(check(&mut back), ["superblock 1: commit 3's tree is damaged"]);
}

#[test]
fn a_damaged_block_0_keeps_the_kernels_blocks_and_heals() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: w(5), count: w(2), page: w(1), entry: FW_BOOT });
    assert!(fs.alloc_at(w(5)) && fs.alloc_at(w(6)));
    fs.commit_both().unwrap(); // commits 3 and 4: block 0 is the newer
    let mut image = fs.store.image();
    flip(&mut image, 0, SB_INODES as usize);
    let mut back = Fs::new(MemStore::from_image(&image).unwrap());
    back.mount().unwrap();
    assert_eq!((back.super_used, back.boot.map(|b| b.first)), (1, Some(w(5))));
    assert!(back.in_use(w(5)) && back.in_use(w(6)));
    assert_eq!(check(&mut back), [
        "superblock 0: damaged (its sum or its fields are wrong)",
        "the disk may not boot until the next commit rewrites block 0",
    ]);
    back.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    back.commit().unwrap(); // commit 4 again, into block 0
    let healed = remount(&back);
    assert_eq!(healed.supers, [Super::Good(w(4)), Super::Good(w(3))]);
    let at = index((FS_HEAD_BOOT - BLOCK_W0) / w(3)); // block 0's record, read raw, as the firmware does
    assert_eq!(MemStore::from_image(&back.store.image()).unwrap().word(0, at).to_i64(), BOOT_MAGIC.to_i64());
}

#[test]
fn fewer_than_three_blocks_is_no_filesystem() {
    let mut fs = Fs::new(MemStore::new(4));
    assert_eq!(fs.format(FS_SUPERS), Err(E_INVAL));
}

#[test]
fn newest_seq_reads_both_superblocks() {
    let mut fs = new(10);
    assert_eq!(fs.newest_seq(), Ok(w(2)));
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert_eq!(fs.newest_seq(), Ok(w(3)));
}

#[test]
fn a_failed_mount_says_which_of_two_things_went_wrong() {
    let mut fs = new(10);
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let image = fs.store.image();
    let mut bad = image.clone();
    for b in 0..SUPERS {
        flip(&mut bad, b, SB_SEQ as usize);
    }
    let mut back = Fs::new(MemStore::from_image(&bad).unwrap());
    assert_eq!(back.mount(), Err(E_IO));
    assert_eq!(back.supers, [Super::Damaged, Super::Damaged]);
    assert!(crate::check::why_not_mounted(&mut back).starts_with("both superblocks are unusable"));
    let mut bad = image.clone();
    for b in SUPERS..10 {
        flip(&mut bad, b, N_ITEMS as usize + 2);
    }
    let mut back = Fs::new(MemStore::from_image(&bad).unwrap());
    assert_eq!(back.mount(), Err(E_IO));
    assert!(matches!(back.supers, [Super::TreeDamaged(_), Super::TreeDamaged(_)]), "{:?}", back.supers);
    let why = crate::check::why_not_mounted(&mut back);
    assert!(!why.starts_with("both superblocks"), "{why}");
}

#[test]
fn reset_forgets_what_mount_learned() {
    let mut fs = new(10);
    let first = fs.root;
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let mut fs = remount(&fs);
    assert!(fs.is_held(first));
    fs.reset();
    assert_eq!((fs.supers, fs.super_used, fs.boot, fs.live), ([Super::Missing; 2], 0, None, Root::EMPTY));
    assert!(!fs.is_held(first) && !fs.in_use(first));
}

/// A format over a mounted filesystem forgets what was held: the commit
/// would otherwise free those blocks again, the new tree's among them.
#[test]
fn format_forgets_what_was_held() {
    let mut fs = new(20);
    let first = fs.root;
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert!(fs.is_held(first));
    fs.format(w(20)).unwrap();
    assert_eq!(fs.root, first, "the new leaf goes where the first one was");
    assert!(fs.in_use(fs.root) && !fs.is_held(fs.root));
    assert_eq!((fs.free_blocks(), fs.held_count()), (w(17), w(0)));
    assert!(check(&mut remount(&fs)).is_empty());
}

#[test]
fn format_keeps_the_boot_record_block_0_had() {
    let record = Boot { first: w(5), count: w(2), page: w(1), entry: FW_BOOT };
    let mut fs = new(20);
    fs.boot = Some(record);
    assert!(fs.alloc_at(w(5)) && fs.alloc_at(w(6)));
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit_both().unwrap();
    let mut again = Fs::new(MemStore::from_image(&fs.store.image()).unwrap());
    again.format(w(20)).unwrap();
    assert!(names(&mut again, ROOT_INO.to_i64()).is_empty(), "a new, empty filesystem");
    assert_eq!(again.boot, Some(record));
    // Raw, in both superblocks: the boot ROM reads block 0's words.
    let st = MemStore::from_image(&again.store.image()).unwrap();
    for b in 0..index(FS_SUPERS) {
        let at = |o: Word| st.word(b, word_of(o));
        assert_eq!(
            [at(FS_HEAD_BOOT), at(BOOT_FIRST), at(BOOT_COUNT), at(BOOT_PAGE), at(BOOT_ENTRY)],
            [BOOT_MAGIC, w(5), w(2), w(1), FW_BOOT],
            "block {b}"
        );
    }
    let back = remount(&again);
    assert!(back.in_use(w(5)) && back.in_use(w(6)) && !back.in_use(w(7)));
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
    node.mode = w(0o600);
    fs.iput(&node).unwrap();
    fs.commit().unwrap(); // commit 4, in block 0
    let four = remount(&fs);
    let blocks = (FS_SUPERS.to_i64()..60).map(w);
    let new: Vec<Word> = blocks.clone().filter(|&b| four.in_use(b) && !three.in_use(b) && b != four.root).collect();
    let shared = blocks.filter(|&b| four.in_use(b) && three.in_use(b)).count();
    assert_eq!((new.len(), shared > 0), (1, true), "one new leaf, and leaves shared before it");
    let mut image = fs.store.image();
    flip(&mut image, index(new[0]), N_ITEMS as usize + 2);
    let mut back = Fs::new(MemStore::from_image(&image).unwrap());
    back.mount().unwrap();
    assert_eq!((back.supers, back.super_used), ([Super::TreeDamaged(w(4)), Super::Good(w(3))], 1));
    assert_eq!(names(&mut back, ROOT_INO.to_i64()).len(), 300);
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
        flip(&mut image, index(b), N_ITEMS as usize + 2);
    }
    let mut back = Fs::new(MemStore::from_image(&image).unwrap());
    assert_eq!(back.mount(), Err(E_IO));
    assert_eq!(back.supers, [Super::TreeDamaged(w(2)), Super::TreeDamaged(w(3))]);
    assert_eq!(back.root, three);
    // With no sound superblock there is no tree to name.
    let mut image = fs.store.image();
    for b in 0..SUPERS {
        flip(&mut image, b, SB_INODES as usize);
    }
    let mut back = Fs::new(MemStore::from_image(&image).unwrap());
    back.root = w(7);
    assert_eq!(back.mount(), Err(E_IO));
    assert_eq!(back.root, w(0));
}

#[test]
fn a_block_0_whose_tree_is_damaged_still_boots() {
    // Its boot record and the kernel's blocks are whole, so check names
    // the tree and says nothing about booting.
    let mut fs = new(20);
    fs.boot = Some(Boot { first: w(5), count: w(2), page: w(1), entry: FW_BOOT });
    assert!(fs.alloc_at(w(5)) && fs.alloc_at(w(6)));
    fs.commit().unwrap(); // commit 3, in block 1, with the record
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 4, in block 0, a new root
    let mut image = fs.store.image();
    flip(&mut image, index(fs.root), N_ITEMS as usize + 2);
    let mut back = Fs::new(MemStore::from_image(&image).unwrap());
    back.mount().unwrap();
    assert_eq!((back.supers, back.boot.map(|b| b.first)), ([Super::TreeDamaged(w(4)), Super::Good(w(3))], Some(w(5))));
    assert_eq!(check(&mut back), ["superblock 0: commit 4's tree is damaged"]);
}

#[test]
fn a_root_of_an_unknown_kind_in_the_older_superblock_refuses_the_mount() {
    // Block 1 holds commit 1, the older: a newer version's entry there
    // refuses the mount as much as one in the newer superblock does.
    let mut image = new(10).store.image();
    set_super_word(&mut image, 1, (SB_TABLE + RT_WORDS + RT_KIND) as usize, RT_LIVE.to_i64());
    let before = image.clone();
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    assert_eq!(fs.mount(), Err(E_NOFS));
    assert_eq!(fs.supers, [Super::Good(w(2)), Super::Newer]);
    assert_eq!(fs.store.image(), before);
}

#[test]
fn a_superblock_naming_a_root_or_size_it_cannot_have_is_damaged() {
    for (word, value) in [
        (SB_ROOT as usize, FS_SUPERS - w(1)),
        (SB_ROOT as usize, w(10)), // the disk's end: new(10) has blocks 0 to 9
        (word_of(FS_HEAD_BLOCKS), FS_SUPERS),
        (word_of(FS_HEAD_BLOCKS), FS_MAX_BLOCKS + w(1)),
    ] {
        let mut image = new(10).store.image();
        set_super_word(&mut image, 0, word, value.to_i64());
        let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
        assert_eq!(fs.mount(), Ok(()), "word {word} = {}", value.to_i64());
        assert_eq!(fs.supers, [Super::Damaged, Super::Good(w(1))], "word {word} = {}", value.to_i64());
    }
}

/// A filesystem whose root is an inner node over several leaves.
fn tall() -> Fs<MemStore> {
    let mut fs = new(200);
    for i in 0..400 {
        fs.create(ROOT_INO, &cps(&std::format!("file-{i:03}")), T_FILE, MODE_FILE).unwrap();
    }
    fs.commit().unwrap();
    fs
}

#[test]
fn inner_nodes_record_each_childs_sum() {
    let mut fs = tall();
    let root = fs.root;
    let s = fs.node(root).unwrap();
    assert!(node::level(&fs.store, s).to_i64() > 0);
    let n = node::count(&fs.store, s);
    let mut pos = node::ITEMS;
    for _ in 0..n {
        let s = fs.node(root).unwrap();
        let vlen = node::vlen(&fs.store, s, pos);
        let c = node::value(&fs.store, s, pos, CH_BLOCK as usize).to_i64();
        let sum = node::value(&fs.store, s, pos, CH_SUM as usize).to_i64();
        let next = pos + node::size(&fs.store, s, pos);
        assert_eq!(vlen, CHILD_WORDS as usize);
        let cs = fs.node(w(c)).unwrap();
        assert_eq!(fs.store.word(cs, N_SUM as usize).to_i64(), sum);
        pos = next;
    }
    let rs = fs.node(root).unwrap();
    assert_eq!(fs.live.sum, fs.store.word(rs, N_SUM as usize));
    // Raw in the superblock too, and every node's own sum sound when read
    // afresh: a parent sealed before its child's sum went in would not be.
    let st = MemStore::from_image(&fs.store.image()).unwrap();
    let b = (fs.seq.to_i64() & 1) as usize;
    assert_eq!(st.word(b, (SB_TABLE + RT_SUM) as usize).to_i64(), fs.live.sum.to_i64());
    let mut again = remount(&fs);
    assert!(check(&mut again).is_empty(), "{:?}", check(&mut again));
}

/// Node `b`'s last item's child.
fn last_child(fs: &mut Fs<MemStore>, b: i64) -> i64 {
    let s = fs.node(w(b)).unwrap();
    assert!(node::level(&fs.store, s).to_i64() > 0, "node {b} is a leaf");
    let mut pos = node::ITEMS;
    for _ in 1..node::count(&fs.store, s) {
        pos += node::size(&fs.store, s, pos);
    }
    node::value(&fs.store, s, pos, CH_BLOCK as usize).to_i64()
}

/// tall(), then a file "zzz", committed: the image after, the old tree's
/// root and last leaf, the new tree's, and zzz's inode number. zzz's
/// inode is the highest key, so the new last leaf is fresh in that commit,
/// and the old one, a sound node it replaced, is still on the disk.
fn zzz() -> (Vec<u8>, [usize; 2], [usize; 2], i64) {
    let mut fs = tall();
    let before = fs.store.image();
    let r = fs.root;
    let old = [r, w(last_child(&mut fs, r.to_i64()))];
    let zzz = fs.create(ROOT_INO, &cps("zzz"), T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let r = fs.root;
    let new = [r, w(last_child(&mut fs, r.to_i64()))];
    let image = fs.store.image();
    let w = 2 * PAGE_LEN;
    let block = |im: &[u8], b: i64| im[b as usize * w..(b as usize + 1) * w].to_vec();
    for i in 0..2 {
        assert_ne!(old[i], new[i], "a new block for each");
        assert!(fs.is_held(old[i]), "the old one is held, free after the next commit");
        assert_eq!(block(&image, old[i].to_i64()), block(&before, old[i].to_i64()), "and still on the disk");
        assert_ne!(block(&image, new[i].to_i64()), block(&image, old[i].to_i64()), "and not the new one");
    }
    let s = fs.node(new[1]).unwrap();
    let mut pos = node::ITEMS;
    for _ in 1..node::count(&fs.store, s) {
        pos += node::size(&fs.store, s, pos);
    }
    let k = node::key(&fs.store, s, pos);
    assert_eq!((k.ino().to_i64(), k.kind().to_i64()), (zzz.to_i64(), K_INODE.to_i64()), "the new last leaf ends with zzz's inode");
    (image, old.map(|b| index(b)), new.map(|b| index(b)), zzz.to_i64())
}

/// [`zzz`]'s image, its new last leaf, its old one, and zzz's inode.
fn stale_leaf() -> (Vec<u8>, usize, usize, i64) {
    let (image, old, new, zzz) = zzz();
    (image, new[1], old[1], zzz)
}

/// `image` with block `from` copied over block `to`: a sound node in the
/// wrong place, as a lost or misplaced write leaves one.
fn copied(image: &[u8], from: usize, to: usize) -> Vec<u8> {
    let w = 2 * PAGE_LEN;
    let mut out = image.to_vec();
    out.copy_within(from * w..(from + 1) * w, to * w);
    out
}

#[test]
fn a_stale_child_is_caught_by_its_parent() {
    let (image, new_leaf, old_leaf, _) = stale_leaf();
    let image = copied(&image, old_leaf, new_leaf); // a sound node, the wrong one
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    assert!(matches!(fs.supers[fs.super_used ^ 1], Super::TreeDamaged(_)), "{:?}", fs.supers);
    assert!(!names(&mut fs, ROOT_INO.to_i64()).contains(&String::from("zzz")));
}

#[test]
fn a_stale_root_is_caught_by_the_superblock() {
    let (image, old, new, _) = zzz();
    let image = copied(&image, old[0], new[0]);
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    assert!(matches!(fs.supers[fs.super_used ^ 1], Super::TreeDamaged(_)), "{:?}", fs.supers);
    assert!(!names(&mut fs, ROOT_INO.to_i64()).contains(&String::from("zzz")));
}

#[test]
fn a_read_through_a_stale_child_fails() {
    let (image, new_leaf, old_leaf, zzz) = stale_leaf();
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    let node = fs.iget(w(zzz)).unwrap(); // read from the sound disk
    fs.forget_cached();
    fs.store = MemStore::from_image(&copied(&image, old_leaf, new_leaf)).unwrap(); // the disk lost a write after the mount
    // iget says E_IO for a record that is not there too: get tells a
    // stale leaf (E_IO) from one without the record (Ok(false)).
    let mut it = Item::new();
    assert_eq!(fs.get(&Key::inode(trynum::Word::new(zzz)), &mut it), Err(E_IO));
    assert_eq!(fs.iget(w(zzz)).map(|n| n.ino), Err(E_IO));
    // A write goes down the same way, and must not copy the stale leaf
    // into the next commit's tree.
    assert_eq!(fs.iput(&node), Err(E_IO));
    fs.abort();
    let bad = check(&mut fs);
    assert!(bad.iter().any(|e| e.ends_with("'s sum is not the one it records")), "{bad:?}");
}

/// Node `b`'s items' keys.
fn keys_of(fs: &mut Fs<MemStore>, b: i64) -> Vec<Key> {
    let s = fs.node(w(b)).unwrap();
    let mut pos = node::ITEMS;
    let mut out = Vec::new();
    for _ in 0..node::count(&fs.store, s) {
        out.push(node::key(&fs.store, s, pos));
        pos += node::size(&fs.store, s, pos);
    }
    out
}

#[test]
fn a_root_that_gives_way_to_a_stale_child_fails() {
    // A root left with one child gives way to it, and the next commit
    // records that child's sum as the root's: it must be the node its
    // parent recorded, or the commit would make a lost write the tree.
    let mut fs = new(50);
    let keys: Vec<Key> = (1000..1500).map(|i| Key::inode(trynum::Word::new(i))).collect();
    for k in &keys {
        fs.put(k, &[Word::new(7); INODE_WORDS as usize]).unwrap();
    }
    fs.commit().unwrap();
    let three = fs.root;
    assert_eq!(keys_of(&mut fs, three.to_i64()).len(), 2, "a root over two leaves");
    let s = fs.node(three).unwrap();
    let left = node::value(&fs.store, s, node::ITEMS, CH_BLOCK as usize).to_i64();
    let old_right = last_child(&mut fs, three.to_i64());
    let before = fs.store.image();
    // The last record: a new right leaf, the old one left on the disk.
    fs.put(&keys[499], &[Word::new(8); INODE_WORDS as usize]).unwrap();
    fs.commit().unwrap();
    let four = fs.root;
    let new_right = last_child(&mut fs, four.to_i64());
    let s = fs.node(four).unwrap();
    assert_eq!(node::value(&fs.store, s, node::ITEMS, CH_BLOCK as usize).to_i64(), left, "the same left leaf");
    assert_ne!(new_right, old_right);
    let image = fs.store.image();
    let w = 2 * PAGE_LEN;
    let block = |im: &[u8], b: i64| im[b as usize * w..(b as usize + 1) * w].to_vec();
    assert_eq!(block(&image, old_right), block(&before, old_right), "the old right leaf is on the disk");
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    let gone = keys_of(&mut fs, left);
    fs.store = MemStore::from_image(&copied(&image, old_right as usize, new_right as usize)).unwrap();
    // Every record of the left leaf: the last delete leaves the root one
    // child, the right leaf, which the disk has lost the write of.
    let (last, rest) = gone.split_last().unwrap();
    for k in rest {
        assert_eq!(fs.delete(k), Ok(true));
    }
    assert_eq!(fs.delete(last), Err(E_IO));
}

/// The root's lost write after the mount, as a_read_through_a_stale_child_fails
/// is a child's: a read through the old tree's root, sound and still on the
/// disk, must fail.
#[test]
fn a_read_through_a_stale_root_fails() {
    let (image, old, new, zzz) = zzz();
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    assert!(fs.iget(w(zzz)).is_ok(), "zzz is there on the sound disk");
    fs.forget_cached();
    fs.store = MemStore::from_image(&copied(&image, old[0], new[0])).unwrap(); // the root's write lost
    let mut it = Item::new();
    assert_eq!(fs.get(&Key::inode(trynum::Word::new(zzz)), &mut it), Err(E_IO), "a read through a stale root");
}

/// A commit that leaves the root as it is must not take a stale root's sum
/// into the root table: a lost change that moves no count would then mount
/// and check clean.
#[test]
fn a_commit_that_keeps_the_root_keeps_its_recorded_sum() {
    let mut fs = tall();
    let before = fs.store.image();
    let old_root = index(fs.root);
    let ino = fs.next_ino - w(1);
    let mut n = fs.iget(ino).unwrap();
    n.mtime = Time { secs: w(1_900_000_000), nanos: w(7) };
    fs.iput(&n).unwrap();
    fs.commit().unwrap();
    let new_root = index(fs.root);
    let image = fs.store.image();
    let bytes = 2 * index(PAGE);
    assert_ne!(old_root, new_root);
    assert_eq!(
        image[old_root * bytes..(old_root + 1) * bytes],
        before[old_root * bytes..(old_root + 1) * bytes],
        "the old root is still on the disk"
    );
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    fs.forget_cached();
    fs.store = MemStore::from_image(&copied(&image, old_root, new_root)).unwrap(); // the root's write lost
    let _ = fs.commit_both();
    let mut m = Fs::new(MemStore::from_image(&fs.store.image()).unwrap());
    let silent = m.mount().is_ok() && check(&mut m).is_empty() && m.iget(ino).map(|n| n.mtime.secs) != Ok(w(1_900_000_000));
    assert!(!silent, "the stale root mounted and checked clean with the mtime change gone");
}

/// The child a root gave way to is the root until the commit, with a sum
/// the root table does not hold yet: a read through it, in the same call,
/// still works.
#[test]
fn a_root_given_way_to_reads_before_the_commit() {
    let mut fs = new(50);
    let keys: Vec<Key> = (1000..1500).map(|i| Key::inode(trynum::Word::new(i))).collect();
    for k in &keys {
        fs.put(k, &[Word::new(7); INODE_WORDS as usize]).unwrap();
    }
    fs.commit().unwrap();
    let mut fs = remount(&fs);
    let root = fs.root;
    assert_eq!(keys_of(&mut fs, root.to_i64()).len(), 2, "a root over two leaves");
    let s = fs.node(root).unwrap();
    let left = node::value(&fs.store, s, node::ITEMS, CH_BLOCK as usize).to_i64();
    let right = last_child(&mut fs, root.to_i64());
    let gone = keys_of(&mut fs, left);
    for k in &gone {
        assert_eq!(fs.delete(k), Ok(true));
    }
    assert_eq!(fs.root, w(right), "the root gave way to the right leaf");
    assert!(!fs.is_fresh(w(right)) && fs.root != fs.live.root);
    let mut it = Item::new();
    assert_eq!(fs.get(&keys[499], &mut it), Ok(true));
    fs.commit().unwrap();
    // The records are not a filesystem's, so not check: the tree's shape
    // and sums, and the record read again.
    let mut again = remount(&fs);
    let left_over = 1 + keys.len() - gone.len(); // the root directory's inode too
    assert_eq!(crate::check::records(&mut again).map(|r| r.len()).ok(), Some(left_over));
    assert_eq!(again.get(&keys[499], &mut it), Ok(true));
}

#[test]
fn blocks_a_commit_frees_wait_one_more_commit() {
    let mut fs = new(20);
    assert_eq!((fs.free_blocks(), fs.held_count()), (w(17), w(0)));
    let first = fs.root;
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert!(fs.is_held(first) && fs.in_use(first));
    assert_eq!((fs.free_blocks(), fs.held_count()), (w(16), w(1)));
    fs.create(ROOT_INO, &cps("g"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert!(!fs.in_use(first));
    assert_eq!((fs.free_blocks(), fs.held_count()), (w(16), w(1)));
}

#[test]
fn a_remount_holds_what_the_older_tree_alone_uses() {
    let mut fs = new(20);
    let first = fs.root;
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let again = remount(&fs);
    assert!(again.is_held(first));
    assert_eq!(again.held_count(), w(1));
    assert_eq!(again.supers, [Super::Good(w(2)), Super::Good(w(3))]);
}

/// The older tree's data blocks are held too, in the mount that freed
/// them and in a mount afresh, which finds them through its extents.
#[test]
fn a_remount_holds_the_data_blocks_the_older_tree_alone_uses() {
    let mut fs = new(20);
    let f = fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    let data = put(&mut fs, f.ino.to_i64(), 0, &[]).unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = PAGE;
    fs.iput(&node).unwrap();
    fs.commit_both().unwrap(); // commits 3 and 4 name the file, nothing held
    let leaf = fs.root;
    fs.unlink(ROOT_INO, &cps("f")).unwrap();
    fs.commit().unwrap(); // commit 5: the leaf and the data block freed
    let again = remount(&fs);
    for (what, fs) in [("one mount", &fs), ("a mount afresh", &again)] {
        assert!(fs.is_held(data) && fs.in_use(data), "{what}");
        assert!(fs.is_held(leaf) && fs.in_use(leaf), "{what}");
        assert_eq!(fs.held_count(), w(2), "{what}");
    }
    assert_eq!(again.supers, [Super::Good(w(4)), Super::Good(w(5))]);
}

/// Damage the older tree alone: the newer mounts, the older is reported
/// and what its walk held stays held, and the next commit, which writes
/// over the older superblock, heals it.
#[test]
fn a_damaged_older_tree_is_reported_and_heals() {
    let mut fs = new(20);
    let first = fs.root; // commit 2's root, in commit 3's hold alone
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3, in block 1
    let mut image = fs.store.image();
    flip(&mut image, index(first), N_ITEMS as usize + 2);
    let mut back = Fs::new(MemStore::from_image(&image).unwrap());
    back.mount().unwrap();
    assert_eq!((back.supers, back.super_used), ([Super::TreeDamaged(w(2)), Super::Good(w(3))], 1));
    assert!(back.is_held(first));
    assert_eq!(check(&mut back), ["superblock 0: commit 2's tree is damaged"]);
    back.create(ROOT_INO, &cps("g"), T_FILE, MODE_FILE).unwrap();
    back.commit().unwrap(); // commit 4, into block 0
    let mut healed = remount(&back);
    assert_eq!(healed.supers, [Super::Good(w(4)), Super::Good(w(3))]);
    assert!(check(&mut healed).is_empty());
}

/// The older tree's walk compares each node with the sum its parent
/// records, as the mount's does: a sound node in the wrong place there,
/// a lost write of it, damages the older tree.
#[test]
fn a_stale_node_in_the_older_tree_is_caught() {
    let (image, old, new, _) = zzz();
    let mut whole = Fs::new(MemStore::from_image(&image).unwrap());
    whole.mount().unwrap();
    assert_eq!(whole.supers, [Super::Good(w(4)), Super::Good(w(3))], "sound before the copy");
    let image = copied(&image, new[1], old[1]); // the old last leaf, now the new one's words
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    assert_eq!((fs.supers, fs.super_used), ([Super::Good(w(4)), Super::TreeDamaged(w(3))], 0));
}

/// An older tree whose root names its old last leaf twice, its sums all
/// sound: the leaf is held at the first and used twice at the second.
#[test]
fn a_node_the_older_tree_uses_twice_damages_it() {
    let (image, old, _, _) = zzz();
    let mut st = MemStore::from_image(&image).unwrap();
    let s = st.load(Word::new(old[1] as i64)).unwrap();
    let leaf_sum = st.word(s, N_SUM as usize).to_i64();
    let s = st.load(Word::new(old[0] as i64)).unwrap();
    let at = node::value_at(&st, s, node::ITEMS);
    assert_ne!(st.word(s, at + CH_BLOCK as usize).to_i64(), old[1] as i64, "the first child is another leaf");
    st.set_word(s, at + CH_BLOCK as usize, Word::new(old[1] as i64));
    st.set_word(s, at + CH_SUM as usize, Word::new(leaf_sum));
    node::seal(&mut st, s, Word::new(3));
    let root_sum = st.word(s, N_SUM as usize).to_i64();
    let mut image = st.image();
    set_super_word(&mut image, 1, (SB_TABLE + RT_SUM) as usize, root_sum); // commit 3's
    let mut fs = Fs::new(MemStore::from_image(&image).unwrap());
    fs.mount().unwrap();
    assert_eq!((fs.supers, fs.super_used), ([Super::Good(w(4)), Super::TreeDamaged(w(3))], 0));
}

/// An older tree with two extents naming one block no tree else uses.
#[test]
fn a_data_block_the_older_tree_uses_twice_damages_it() {
    let mut fs = new(30);
    let d = 10;
    assert!(!fs.in_use(w(d)));
    let extent = crate::extent::Extent { start: Word::new(d), len: Word::ONE, birth: Word::ONE, sums: [Word::ZERO; EXT_MAX as usize] };
    let mut e = [Word::ZERO; crate::tree::VALUE_MAX];
    let n = extent.value(&mut e);
    let keys = [Key::extent(trynum::Word::new((ROOT_INO + w(1)).to_i64()), trynum::Word::new(1)), Key::extent(trynum::Word::new((ROOT_INO + w(2)).to_i64()), trynum::Word::new(1))];
    for k in &keys {
        fs.put(k, &e[..n]).unwrap();
    }
    fs.commit().unwrap(); // commit 3, its leaf in the older tree alone after the next
    for k in &keys {
        assert_eq!(fs.delete(k), Ok(true));
    }
    fs.commit().unwrap(); // commit 4
    let again = remount(&fs);
    assert_eq!((again.supers, again.super_used), ([Super::Good(w(4)), Super::TreeDamaged(w(3))], 0));
}

/// A mount learns what is held afresh, whatever the Fs held before: the
/// file server mounts its Fs again after a commit the disk refused.
#[test]
fn a_mount_forgets_what_was_held_before() {
    let mut fs = new(20);
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert_eq!(fs.held_count(), w(1));
    fs.store = MemStore::from_image(&new(20).store.image()).unwrap(); // a disk nothing is held on
    fs.mount().unwrap();
    assert_eq!((fs.supers, fs.held_count()), ([Super::Good(w(2)), Super::Good(w(1))], w(0)));
}

/// A commit that moves the boot record leaves the older superblock naming
/// the old kernel's blocks, and when that is block 0 the boot ROM still
/// reads them. The commit holds them in memory; a mount afresh must hold
/// them too, or the first transaction after a reboot may write over the
/// kernel block 0 boots.
#[test]
fn a_remount_holds_the_blocks_the_older_boot_record_alone_names() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: w(5), count: w(2), page: w(1), entry: FW_BOOT });
    assert!(fs.alloc_at(w(5)) && fs.alloc_at(w(6)));
    fs.commit_both().unwrap(); // commits 3 and 4: block 0 is the newer
    fs.release(w(5));
    fs.release(w(6));
    assert!(fs.alloc_at(w(8)) && fs.alloc_at(w(9)));
    fs.boot = Some(Boot { first: w(8), count: w(2), page: w(1), entry: FW_BOOT });
    fs.commit().unwrap(); // commit 5, into block 1: block 0 still names 5 and 6
    assert!(fs.is_held(w(5)) && fs.is_held(w(6)), "precondition: the commit holds the old kernel's blocks");
    let again = remount(&fs);
    assert_eq!((again.supers, again.super_used), ([Super::Good(w(4)), Super::Good(w(5))], 1));
    assert_eq!(
        (again.in_use(w(5)), again.in_use(w(6)), again.held_count()),
        (true, true, fs.held_count()),
        "a mount afresh holds what the commit held"
    );
}

/// super_used names the superblock holding the state the Fs has: the one
/// the mount took, then the one each commit writes, which a mount afresh
/// would take. The host tool reports it after changes in one batch.
#[test]
fn super_used_follows_each_commit() {
    let mut fs = new(10);
    assert_eq!((fs.seq, fs.super_used), (w(2), 0), "format's second commit is block 0's");
    fs.create(ROOT_INO, &cps("a"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert_eq!((fs.seq, fs.super_used), (w(3), 1));
    assert_eq!(remount(&fs).super_used, fs.super_used);
    fs.commit_both().unwrap(); // nothing changed: the second commit alone
    assert_eq!((fs.seq, fs.super_used), (w(4), 0));
    assert_eq!(remount(&fs).super_used, fs.super_used);
}

#[test]
fn a_mount_that_fails_on_the_roots_sum_says_so() {
    let mut fs = new(10);
    fs.create(ROOT_INO, &cps("f"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3, in block 1
    let root = fs.root;
    let mut st = MemStore::from_image(&fs.store.image()).unwrap();
    let s = st.load(root).unwrap();
    node::seal(&mut st, s, Word::new(99));
    let mut image = st.image();
    flip(&mut image, 0, SB_INODES as usize);
    let mut back = Fs::new(MemStore::from_image(&image).unwrap());
    assert_eq!(back.mount(), Err(E_IO));
    assert_eq!(back.supers, [Super::Damaged, Super::TreeDamaged(w(3))]);
    let why = crate::check::why_not_mounted(&mut back);
    assert!(why.contains("root"), "the message names neither the root nor its sum: {why}");
}

/// Two committed trees whose roots are inner nodes and share a leaf:
/// the image, the older root, the newest, and the shared leaf. A file
/// made last changes only the first leaf (the root directory's inode)
/// and the last, so with enough leaves some between are both trees'.
fn two_trees() -> (MemStore, i64, i64, i64) {
    let mut fs = new(200);
    for i in 0..1200 {
        fs.create(ROOT_INO, &cps(&std::format!("file-{i:04}")), T_FILE, MODE_FILE).unwrap();
    }
    fs.commit().unwrap();
    let old = fs.root;
    fs.create(ROOT_INO, &cps("zzz"), T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let newest = fs.root;
    assert_ne!(old, newest);
    let mut st = MemStore::from_image(&fs.store.image()).unwrap();
    let children = |st: &mut MemStore, root: i64| {
        let s = st.load(Word::new(root)).unwrap();
        assert!(node::level(st, s).to_i64() > 0);
        let mut pos = node::ITEMS;
        let mut out = Vec::new();
        for _ in 0..node::count(st, s) {
            out.push(node::value(st, s, pos, CH_BLOCK as usize).to_i64());
            pos += node::size(st, s, pos);
        }
        out
    };
    let older = children(&mut st, old.to_i64());
    let leaf = children(&mut st, newest.to_i64()).into_iter().find(|c| older.contains(c)).expect("a leaf both trees share");
    (st, old.to_i64(), newest.to_i64(), leaf)
}

/// `st` with node `b` sealed again for another commit: a sound node, but
/// not the one its parent or the root table records.
fn resealed(mut st: MemStore, b: i64) -> MemStore {
    let s = st.load(Word::new(b)).unwrap();
    node::seal(&mut st, s, Word::new(99));
    MemStore::from_image(&st.image()).unwrap()
}

/// Mount `st`'s image, which must fail with both trees tried and found
/// damaged, and say why as the checker does.
fn both_trees_fail(st: &MemStore, newest: i64) -> String {
    let mut back = Fs::new(MemStore::from_image(&st.image()).unwrap());
    assert_eq!(back.mount(), Err(E_IO));
    assert!(
        back.supers.iter().all(|s| matches!(s, Super::TreeDamaged(_))),
        "both trees tried and damaged: {:?}",
        back.supers
    );
    assert_eq!(back.root, w(newest), "the newest superblock's root, for the checker");
    crate::check::why_not_mounted(&mut back)
}

/// Both trees damaged at a leaf they share: the mount tries the newest,
/// then the older, and fails. The checker compares the newest root with
/// the newest superblock's RT_SUM, which it matches, and finds the leaf;
/// compared with the older superblock's, the last one the mount took, it
/// would blame the root.
#[test]
fn a_mount_that_fails_on_both_trees_blames_the_shared_leaf_not_the_root() {
    let (st, _, newest, leaf) = two_trees();
    let why = both_trees_fail(&resealed(st, leaf), newest);
    assert!(why.contains(&std::format!("child {leaf}'s sum")), "{why}");
}

/// The newest root a lost write and the older tree damaged too: the
/// checker names the root, after a mount that took both superblocks.
#[test]
fn a_mount_that_fails_on_both_trees_and_the_roots_sum_says_so() {
    let (st, _, newest, leaf) = two_trees();
    let why = both_trees_fail(&resealed(resealed(st, leaf), newest), newest);
    assert!(why.starts_with(&std::format!("the root, node {newest}")), "{why}");
}

/// A sound older superblock's boot record is checked against that
/// superblock's own size, not the mounted one's, so it can name blocks
/// past this disk. They are no blocks of this disk: the free count, and
/// the kept counts behind it, must not take them.
#[test]
fn a_block_the_older_superblock_names_past_this_disk_is_not_counted() {
    let mut fs = new(40);
    fs.boot = Some(Boot { first: w(30), count: w(2), page: w(1), entry: FW_BOOT });
    assert!(fs.alloc_at(w(30)) && fs.alloc_at(w(31)));
    fs.commit_both().unwrap();
    let mut image = fs.store.image();
    let older = 1 - fs.super_used;
    set_super_word(&mut image, older, word_of(FS_HEAD_BLOCKS), 60);
    set_super_word(&mut image, older, word_of(BOOT_FIRST), 45);
    let mut again = Fs::new(MemStore::from_image(&image).unwrap());
    again.mount().unwrap();
    assert!(matches!(again.supers[older], Super::Good(_)), "precondition: the older superblock is sound");
    assert_eq!(again.blocks, w(40), "precondition: the newer superblock is mounted");
    let mut st = MemStore::from_image(&image).unwrap();
    let s = st.load(Word::new(older as i64)).unwrap();
    assert_eq!(st.word(s, word_of(BOOT_FIRST)).to_i64(), 45, "precondition: its boot record names blocks past the disk");
    let free = (0..again.blocks.to_i64()).filter(|&b| !again.in_use(w(b))).count() as i64;
    assert_eq!(again.free_blocks(), w(free), "free blocks are this disk's");
    crate::tests::counts_ok(&again);
}
