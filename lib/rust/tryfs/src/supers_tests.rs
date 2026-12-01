//! The superblocks and the root table they hold: what mounts, what is
//! damage, and what this version refuses.

use std::vec::Vec;

use crate::fs::{Boot, Fs, Root, Time, read_root, word_of, write_root};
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
    fs.commit().unwrap();
    assert_eq!(Fs::new(MemStore::from_image(&fs.store.image())).mount(), Err(E_IO));
}

#[test]
fn the_boot_record_is_written_to_words_3_to_8() {
    // Raw words, not a read back through the crate: a read and a write
    // that agreed on the wrong words would pass a round trip, and the
    // boot ROM reads these words, not this crate.
    let mut image = new(20).store.image();
    let eight = word_of(BOOT_ENTRY) + 1;
    set_super_word(&mut image, 0, eight, 9); // a word 8 that is not 0
    let mut fs = Fs::new(MemStore::from_image(&image));
    fs.mount().unwrap();
    fs.boot = Some(Boot { first: 5, count: 2, page: 111, entry: 222 });
    assert!(fs.alloc_at(5) && fs.alloc_at(6));
    fs.commit().unwrap();
    let mut st = MemStore::from_image(&fs.store.image());
    let s = st.load(0).unwrap();
    let w = |at: i64| st.word(s, word_of(at));
    assert_eq!(
        [w(FS_HEAD_BOOT), w(BOOT_FIRST), w(BOOT_COUNT), w(BOOT_PAGE), w(BOOT_ENTRY)],
        [BOOT_MAGIC, 5, 2, 111, 222]
    );
    assert_eq!(st.word(s, eight), 0, "word 8");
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
    // And a record taken away goes from the disk.
    fs.boot = None;
    fs.commit().unwrap();
    let again = remount(&fs);
    assert_eq!(again.boot, None);
    let mut st = MemStore::from_image(&fs.store.image());
    let s = st.load(0).unwrap();
    assert_eq!(st.word(s, word_of(FS_HEAD_BOOT)), 0);
}

#[test]
fn a_boot_record_must_lie_within_the_disk() {
    for (first, count) in [(FS_SUPERS, 0), (19, 2)] {
        let mut fs = new(20);
        fs.boot = Some(Boot { first, count, page: 1, entry: FW_BOOT });
        fs.commit().unwrap();
        let got = Fs::new(MemStore::from_image(&fs.store.image())).mount();
        assert_eq!(got, Err(E_IO), "first {first}, count {count}");
    }
}
