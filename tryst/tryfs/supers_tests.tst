// crates/tryfs/src/supers_tests.rs: the superblocks and the root table
// they hold: what mounts, what is damage, and what this version refuses.
//
// What differs from the Rust:
// - An image is a MemStore holding a copy of a disk (mem.tst), so the
//   Rust's `MemStore::from_image(&image)` is the image itself, and a
//   change to an image's words is flushed, so that it is the disk's and
//   not a call's for a mount to discard. A block copied within an image
//   (`copied`) is the store's copy_to; two blocks compared are compared
//   word by word (`same_block`).
// - A list the Rust collects (keys, children, blocks) is a fixed array
//   and a count.
// - The checker's findings are a `check::Found` (check.tst), compared
//   with the Rust's literal messages by `finds`.

use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
use layout::T_DIR;
use layout::MODE_DIR;
use layout::PAGE;
use layout::BLOCK_WORDS;
use layout::FS_SUPERS;
use layout::FS_MAX_BLOCKS;
use layout::FS_HEAD_BLOCKS;
use layout::FS_HEAD_BOOT;
use layout::BOOT_MAGIC;
use layout::BOOT_FIRST;
use layout::BOOT_COUNT;
use layout::BOOT_PAGE;
use layout::BOOT_ENTRY;
use layout::FW_BOOT;
use layout::SB_WORDS;
use layout::SB_SUM;
use layout::SB_SEQ;
use layout::SB_INODES;
use layout::SB_TABLE;
use layout::SB_ROOT;
use layout::RT_KIND;
use layout::RT_ROOT;
use layout::RT_SUM;
use layout::RT_ORIGIN;
use layout::RT_BASE;
use layout::RT_ATTACH;
use layout::RT_TIME;
use layout::RT_OWNER;
use layout::RT_NAME;
use layout::RT_WORDS;
use layout::RT_NONE;
use layout::RT_LIVE;
use layout::ROOT_MAX;
use layout::NAME_WORDS;
use layout::N_ITEMS;
use layout::N_SUM;
use layout::CH_BLOCK;
use layout::CH_SUM;
use layout::CHILD_WORDS;
use layout::K_INODE;
use layout::INODE_WORDS;
use layout::EXT_MAX;
use layout::E_IO;
use layout::E_NOFS;
use layout::E_INVAL;
use check;
use check::CheckError;
use extent::Extent;
use fs::Fs;
use fs::Boot;
use fs::Root;
use fs::Super;
use fs::Time;
use fs::SUPERS;
use fs::read_root;
use fs::write_root;
use fs::word_of;
use fs::super_block;
use key::Key;
use key::NAME_LEN;
use mem::MemStore;
use node;
use store::Store;
use tree::Item;
use tree::VALUE_MAX;
use common::new;
use common::remount;
use common::counts_ok;
use common::err_of;
use common::same;
use common::numbered;
use common::names;
use common::count_names;
use common::contains;
use common::saying;
use common::put;
use common::LISTED;

// Set word `word` of superblock `block` in a disk image, and sum it
// again, so that the superblock is sound and only says something else.
fn set_super_word(inout image: MemStore, block: Word, word: Word, value: Word) {
    let s = image.load(block).unwrap();
    image.set_word(s, word, value);
    let sum = image.sum_words(s, SB_WORDS, SB_SUM);
    image.set_word(s, SB_SUM, sum);
    image.flush().unwrap();
}

// Whether the superblocks are `a` and `b`, as mounting found them.
fn supers_are(fs: Fs[MemStore], a: Super, b: Super) -> bool {
    fs.supers[0] == a && fs.supers[1] == b
}

fn tree_damaged(s: Super) -> bool {
    match s {
        Super::TreeDamaged(_) => true,
        _ => false,
    }
}

// Whether the checker finds just `want`: the Rust's `check(fs) == [want]`.
fn finds(inout fs: Fs[MemStore], want: [Tryte]) -> bool {
    let bad = check::check(inout fs);
    if bad.n != 1 {
        return false;
    }
    let t = bad.text(0);
    same(t.text(), want)
}

// Whether block `ab` of `a` holds the words block `bb` of `b` does: the
// Rust's comparison of two slices of images. A MemStore's slot is its
// block.
fn same_block(a: MemStore, ab: Word, b: MemStore, bb: Word) -> bool {
    for i in 0..BLOCK_WORDS {
        if a.word(ab, i) != b.word(bb, i) {
            return false;
        }
    }
    true
}

// `image` with block `src` copied over block `to`: a sound node in the
// wrong place, as a lost or misplaced write leaves one.
fn copied(image: MemStore, src: Word, to: Word) -> MemStore {
    let mut out = image.image();
    let s = out.load(src).unwrap();
    out.copy_to(s, to).unwrap();
    out.flush().unwrap();
    out
}

// Whether `zzz` is a name in the root directory.
fn has_zzz(inout fs: Fs[MemStore]) -> bool {
    let mut out: [Tryte; LISTED] = [0; LISTED];
    let n = names(inout fs, ROOT_INO, inout out);
    // Each name is followed by a comma, and none but zzz ends in "zzz".
    contains(out[0..n], "zzz,")
}

#[test]
fn a_new_filesystem_has_one_live_root() {
    let fs = new(10);
    assert(fs.live.kind == RT_LIVE && fs.live.root == fs.root);
    assert(fs.live.origin == 0 && fs.live.base == 0 && fs.live.attach == ROOT_INO && fs.live.owner == 0);
    assert(fs.live.made == Time { secs: 1800000000, nanos: 5 });
    for k in 0..NAME_WORDS {
        assert_eq(fs.live.name[k], 0);
    }
    assert(remount(fs).live == fs.live);
}

#[test]
fn a_root_of_a_kind_this_version_does_not_know_refuses_the_mount() {
    let kinds = [RT_LIVE, 2]; // a second live root, and an unknown kind
    for i in 0..2 {
        let mut image = new(10).store.image();
        set_super_word(inout image, 0, SB_TABLE + RT_WORDS + RT_KIND, kinds[i]);
        let mut fs = Fs::new(image);
        assert(fs.mount() == Err(E_NOFS));
    }
}

#[test]
fn a_superblock_without_a_live_root_is_damaged() {
    // Both, or the mount falls back to the other one.
    let mut image = new(10).store.image();
    for b in 0..SUPERS {
        set_super_word(inout image, b, SB_TABLE + RT_KIND, RT_NONE);
    }
    let mut fs = Fs::new(image);
    assert(fs.mount() == Err(E_IO));
    assert(supers_are(fs, Super::Damaged, Super::Damaged));
}

#[test]
fn the_whole_root_table_is_summed() {
    // The last word of the last entry: a sum that stopped short of the
    // table's end would let a damaged entry pass for a sound one. Block
    // 1 is sound, so the mount falls back to it.
    let mut image = new(10).store.image();
    image.flip(0, SB_WORDS - 1);
    let mut fs = Fs::new(image);
    assert(fs.mount().is_ok());
    assert(supers_are(fs, Super::Damaged, Super::Good(1)));
}

#[test]
fn a_commit_the_disk_refuses_leaves_the_live_root_as_it_was() {
    let mut fs = new(10);
    let before = fs.live;
    fs.store.cut_after(0, 0);
    fs.create(ROOT_INO, "d", T_DIR, MODE_DIR).unwrap();
    assert(fs.root != before.root); // the change moves the root
    assert_eq(err_of(fs.commit()), E_IO);
    assert(fs.live == before);
}

#[test]
fn every_entry_past_the_live_one_is_checked_for_its_kind() {
    let entries = [1, ROOT_MAX - 1];
    for i in 0..2 {
        let mut image = new(10).store.image();
        set_super_word(inout image, 0, SB_TABLE + entries[i] * RT_WORDS + RT_KIND, 2);
        let mut fs = Fs::new(image);
        assert(fs.mount() == Err(E_NOFS));
    }
}

#[test]
fn the_live_entry_sits_where_the_layout_says() {
    let mut fs = Fs::new(MemStore::new(10));
    fs.now = Time { secs: 1800000000, nanos: 5 };
    fs.owner = (7, 8);
    fs.format(10).unwrap();
    let mut st = fs.store.image();
    let s = st.load(0).unwrap();
    assert_eq(st.word(s, SB_TABLE + RT_KIND), RT_LIVE);
    assert_eq(st.word(s, SB_TABLE + RT_ROOT), fs.root);
    // RT_SUM is the root node's sum, read raw from the node's block, and
    // not 0, so that the comparison says something.
    let rs = st.load(fs.root).unwrap();
    let root_sum = st.word(rs, N_SUM);
    assert(root_sum != 0);
    assert_eq(st.word(s, SB_TABLE + RT_SUM), root_sum);
    assert_eq(st.word(s, SB_TABLE + RT_ORIGIN), 0);
    assert_eq(st.word(s, SB_TABLE + RT_BASE), 0);
    assert_eq(st.word(s, SB_TABLE + RT_ATTACH), ROOT_INO);
    assert_eq(st.word(s, SB_TABLE + RT_TIME), 1800000000);
    assert_eq(st.word(s, SB_TABLE + RT_TIME + 1), 5);
    assert_eq(st.word(s, SB_TABLE + RT_OWNER), 7);
    for k in 0..NAME_WORDS {
        assert_eq(st.word(s, SB_TABLE + RT_NAME + k), 0);
    }
}

#[test]
fn a_root_entry_reads_and_writes_each_field_at_its_offset() {
    let mut r = Root::empty();
    r.kind = 101;
    r.root = 102;
    r.sum = 103;
    r.origin = 104;
    r.base = 105;
    r.attach = 106;
    r.made = Time { secs: 107, nanos: 108 };
    r.owner = 109;
    for i in 0..NAME_WORDS {
        r.name[i] = 200 + i;
    }
    let at = SB_TABLE + 3 * RT_WORDS;
    let mut st = MemStore::new(2);
    let s = st.load(0).unwrap();
    write_root(inout st, s, at, r);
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
    for i in 0..9 {
        let (k, v) = expect[i];
        assert_eq(st.word(s, at + k), v);
    }
    for k in 0..NAME_WORDS {
        assert_eq(st.word(s, at + RT_NAME + k), 200 + k);
    }
    // And the other way: words placed by offset read back as the fields.
    let mut other = MemStore::new(2);
    let slot2 = other.load(0).unwrap();
    for i in 0..9 {
        let (k, v) = expect[i];
        other.set_word(slot2, at + k, v);
    }
    for k in 0..NAME_WORDS {
        other.set_word(slot2, at + RT_NAME + k, 200 + k);
    }
    assert(read_root(other, slot2, at) == r);
}

// Not in the Rust. RT_WORDS is include/layout.s's `RT_NAME + NAME_WORDS`,
// which tools/layout-tst and the Rust's build.rs each work out from that
// one line, and neither language checks it against `Root`. Tryst cannot
// assert at compile time, so a test stands in for the check. The first
// assert holds the generator to the layout's own sum; the rest hold
// `Root` to it: a table entry is its fields, then its name, and the next
// entry begins where the name ends, so write_root must fill every word of
// one and no word of a neighbour. That fill check is the guard.
#[test]
fn a_root_entry_is_its_fields_and_its_name_and_no_more() {
    assert_eq(RT_NAME + NAME_WORDS, RT_WORDS);
    assert_eq(RT_TIME + 2, RT_OWNER);
    assert_eq(RT_OWNER + 1, RT_NAME);
    let mut r = Root::empty();
    r.kind = 1;
    r.root = 1;
    r.sum = 1;
    r.origin = 1;
    r.base = 1;
    r.attach = 1;
    r.made = Time { secs: 1, nanos: 1 };
    r.owner = 1;
    for i in 0..NAME_WORDS {
        r.name[i] = 1;
    }
    let at = SB_TABLE + RT_WORDS;
    let mut st = MemStore::new(2);
    let s = st.load(0).unwrap();
    // The precondition: a fresh store is all zeros around the entry.
    assert_eq(st.word(s, at - 1), 0);
    assert_eq(st.word(s, at + RT_WORDS), 0);
    write_root(inout st, s, at, r);
    for k in 0..RT_WORDS {
        assert_eq(st.word(s, at + k), 1);
    }
    assert_eq(st.word(s, at - 1), 0);
    assert_eq(st.word(s, at + RT_WORDS), 0);
}

#[test]
fn the_boot_record_is_kept_through_commits() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: 5, count: 2, page: 1, entry: FW_BOOT });
    assert(fs.alloc_at(5) && fs.alloc_at(6));
    fs.commit().unwrap();
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let again = remount(fs);
    assert(again.boot == Some(Boot { first: 5, count: 2, page: 1, entry: FW_BOOT }));
    assert(again.in_use(5) && again.in_use(6) && !again.in_use(7));
}

#[test]
fn a_boot_record_cannot_name_a_superblock() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: FS_SUPERS - 1, count: 1, page: 1, entry: FW_BOOT });
    // Into both superblocks: a commit writes one, and the mount would fall
    // back to the other, which has no record.
    fs.commit_both().unwrap();
    let mut fs = Fs::new(fs.store.image());
    assert(fs.mount() == Err(E_IO));
}

#[test]
fn the_boot_record_is_written_to_words_3_to_8() {
    // Raw words, not a read back through the code: a read and a write
    // that agreed on the wrong words would pass a round trip, and the
    // boot ROM reads these words, not this code. Both superblocks, each
    // as its own commit wrote it.
    let mut image = new(20).store.image();
    let eight = word_of(BOOT_ENTRY) + 1;
    for b in 0..SUPERS {
        set_super_word(inout image, b, eight, 9); // a word 8 that is not 0
    }
    let mut fs = Fs::new(image);
    fs.mount().unwrap();
    fs.boot = Some(Boot { first: 5, count: 2, page: 111, entry: 222 });
    assert(fs.alloc_at(5) && fs.alloc_at(6));
    fs.commit_both().unwrap();
    let st = fs.store.image();
    for b in 0..FS_SUPERS {
        assert_eq(st.word(b, word_of(FS_HEAD_BOOT)), BOOT_MAGIC);
        assert_eq(st.word(b, word_of(BOOT_FIRST)), 5);
        assert_eq(st.word(b, word_of(BOOT_COUNT)), 2);
        assert_eq(st.word(b, word_of(BOOT_PAGE)), 111);
        assert_eq(st.word(b, word_of(BOOT_ENTRY)), 222);
        assert_eq(st.word(b, eight), 0); // block b's word 8
    }
}

#[test]
fn the_boot_record_is_read_from_words_3_to_7() {
    let mut image = new(20).store.image();
    let words = [
        (FS_HEAD_BOOT, BOOT_MAGIC),
        (BOOT_FIRST, 5),
        (BOOT_COUNT, 2),
        (BOOT_PAGE, 111),
        (BOOT_ENTRY, 222),
    ];
    for i in 0..5 {
        let (at, v) = words[i];
        set_super_word(inout image, 0, word_of(at), v);
    }
    let mut fs = Fs::new(image.image());
    fs.mount().unwrap();
    assert(fs.boot == Some(Boot { first: 5, count: 2, page: 111, entry: 222 }));
    assert(fs.in_use(5) && fs.in_use(6) && !fs.in_use(7));
    // Without the magic there is no record, whatever the other words say.
    set_super_word(inout image, 0, word_of(FS_HEAD_BOOT), 0);
    let mut fs = Fs::new(image);
    fs.mount().unwrap();
    assert(fs.boot == None);
    assert(!fs.in_use(5));
}

#[test]
fn a_changed_boot_record_is_a_change_an_abort_undoes() {
    let mut fs = new(20);
    let record = Some(Boot { first: 5, count: 1, page: 1, entry: FW_BOOT });
    fs.boot = record;
    assert(fs.changed());
    fs.abort();
    assert(fs.boot == None);
    assert(!fs.changed());
    fs.boot = record;
    fs.commit().unwrap();
    fs.boot = None;
    fs.abort();
    assert(fs.boot == record);
    // And a record taken away goes from the disk: from both superblocks
    // once both are written (commit 3, in block 1, had it).
    fs.boot = None;
    fs.commit_both().unwrap();
    let again = remount(fs);
    assert(again.boot == None);
    let st = fs.store.image();
    for b in 0..SUPERS {
        assert_eq(st.word(b, word_of(FS_HEAD_BOOT)), 0);
    }
}

#[test]
fn a_boot_record_must_lie_within_the_disk() {
    let cases = [(FS_SUPERS, 0), (19, 2)];
    for i in 0..2 {
        let (first, count) = cases[i];
        let mut fs = new(20);
        fs.boot = Some(Boot { first: first, count: count, page: 1, entry: FW_BOOT });
        fs.commit_both().unwrap(); // both, or the mount falls back
        let mut fs = Fs::new(fs.store.image());
        assert(fs.mount() == Err(E_IO));
    }
}

#[test]
fn format_writes_both_superblocks() {
    let fs = new(10);
    assert_eq(fs.seq, 2);
    assert_eq(fs.free_blocks(), 10 - 3); // two superblocks and the leaf
    let again = remount(fs);
    assert(supers_are(again, Super::Good(2), Super::Good(1)));
    assert_eq(again.super_used, 0);
}

#[test]
fn each_commit_writes_the_other_superblock() {
    let mut fs = new(10);
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let again = remount(fs);
    assert(supers_are(again, Super::Good(2), Super::Good(3)));
    assert(again.super_used == 1 && again.seq == 3);
    fs.create(ROOT_INO, "g", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert(supers_are(remount(fs), Super::Good(4), Super::Good(3)));
}

#[test]
fn a_damaged_superblock_mounts_from_the_other() {
    let mut fs = new(10);
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3, in block 1
    let mut image = fs.store.image();
    image.flip(1, SB_INODES);
    let mut back = Fs::new(image);
    back.mount().unwrap();
    assert(supers_are(back, Super::Good(2), Super::Damaged));
    assert_eq(back.super_used, 0);
    assert_eq(count_names(inout back, ROOT_INO), 0); // commit 2's state
    assert(finds(inout back, "superblock 1: damaged (its sum or its fields are wrong)"));
}

#[test]
fn both_superblocks_damaged_is_e_io() {
    let mut image = new(10).store.image();
    image.flip(0, SB_INODES);
    image.flip(1, SB_INODES);
    let before = image.image();
    let mut fs = Fs::new(image);
    assert(fs.mount() == Err(E_IO));
    assert(supers_are(fs, Super::Damaged, Super::Damaged));
    assert(fs.store.same(before)); // mount wrote nothing
}

#[test]
fn a_superblock_in_the_wrong_block_is_damaged() {
    let fs = new(10);
    let image = copied(fs.store, 1, 0); // commit 1, odd, in block 0
    let mut back = Fs::new(image);
    back.mount().unwrap();
    assert(supers_are(back, Super::Damaged, Super::Good(1)));
}

#[test]
fn a_disk_of_version_3_is_no_filesystem() {
    let mut image = new(10).store.image();
    for b in 0..SUPERS {
        set_super_word(inout image, b, 1, 3); // FS_HEAD_VERSION, word 1
    }
    let before = image.image();
    let mut fs = Fs::new(image);
    assert(fs.mount() == Err(E_NOFS));
    assert(supers_are(fs, Super::Missing, Super::Missing));
    assert(fs.store.same(before));
}

#[test]
fn the_newest_tree_damaged_mounts_the_one_before() {
    let mut fs = new(10);
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3: its root is fs.root
    let mut image = fs.store.image();
    image.flip(fs.root, N_ITEMS + 2);
    let mut back = Fs::new(image);
    back.mount().unwrap();
    assert(supers_are(back, Super::Good(2), Super::TreeDamaged(3)));
    assert_eq(back.super_used, 0);
    assert_eq(count_names(inout back, ROOT_INO), 0);
    assert(finds(inout back, "superblock 1: commit 3's tree is damaged"));
}

#[test]
fn a_damaged_block_0_keeps_the_kernels_blocks_and_heals() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: 5, count: 2, page: 1, entry: FW_BOOT });
    assert(fs.alloc_at(5) && fs.alloc_at(6));
    fs.commit_both().unwrap(); // commits 3 and 4: block 0 is the newer
    let mut image = fs.store.image();
    image.flip(0, SB_INODES);
    let mut back = Fs::new(image);
    back.mount().unwrap();
    assert_eq(back.super_used, 1);
    let first = match back.boot {
        Some(b) => b.first,
        None => -1,
    };
    assert_eq(first, 5);
    assert(back.in_use(5) && back.in_use(6));
    let bad = check::check(inout back);
    assert_eq(bad.n, 2);
    let t = bad.text(0);
    assert(same(t.text(), "superblock 0: damaged (its sum or its fields are wrong)"));
    let t = bad.text(1);
    assert(same(t.text(), "the disk may not boot until the next commit rewrites block 0"));
    back.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    back.commit().unwrap(); // commit 4 again, into block 0
    let healed = remount(back);
    assert(supers_are(healed, Super::Good(4), Super::Good(3)));
    // Block 0's record, read raw, as the firmware does.
    let st = back.store.image();
    assert_eq(st.word(0, word_of(FS_HEAD_BOOT)), BOOT_MAGIC);
}

#[test]
fn fewer_than_three_blocks_is_no_filesystem() {
    let mut fs = Fs::new(MemStore::new(4));
    assert_eq(err_of(fs.format(FS_SUPERS)), E_INVAL);
}

#[test]
fn newest_seq_reads_both_superblocks() {
    let mut fs = new(10);
    assert(fs.newest_seq() == Ok(2));
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert(fs.newest_seq() == Ok(3));
}

#[test]
fn a_failed_mount_says_which_of_two_things_went_wrong() {
    let mut fs = new(10);
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let mut bad = fs.store.image();
    for b in 0..SUPERS {
        bad.flip(b, SB_SEQ);
    }
    let mut back = Fs::new(bad);
    assert(back.mount() == Err(E_IO));
    assert(supers_are(back, Super::Damaged, Super::Damaged));
    assert(check::why_not_mounted(inout back) == CheckError::SupersUnusable);
    let mut bad = fs.store.image();
    for b in SUPERS..10 {
        bad.flip(b, N_ITEMS + 2);
    }
    let mut back = Fs::new(bad);
    assert(back.mount() == Err(E_IO));
    assert(tree_damaged(back.supers[0]) && tree_damaged(back.supers[1]));
    assert(check::why_not_mounted(inout back) != CheckError::SupersUnusable);
}

#[test]
fn reset_forgets_what_mount_learned() {
    let mut fs = new(10);
    let first = fs.root;
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let mut fs = remount(fs);
    assert(fs.is_held(first));
    fs.reset();
    assert(supers_are(fs, Super::Missing, Super::Missing));
    assert(fs.super_used == 0 && fs.boot == None && fs.live == Root::empty());
    assert(!fs.is_held(first) && !fs.in_use(first));
}

// A format over a mounted filesystem forgets what was held: the commit
// would otherwise free those blocks again, the new tree's among them.
#[test]
fn format_forgets_what_was_held() {
    let mut fs = new(20);
    let first = fs.root;
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert(fs.is_held(first));
    fs.format(20).unwrap();
    assert_eq(fs.root, first); // the new leaf goes where the first one was
    assert(fs.in_use(fs.root) && !fs.is_held(fs.root));
    assert(fs.free_blocks() == 17 && fs.held_count() == 0);
    let mut again = remount(fs);
    assert(check::check(inout again).is_empty());
}

#[test]
fn format_keeps_the_boot_record_block_0_had() {
    let record = Boot { first: 5, count: 2, page: 1, entry: FW_BOOT };
    let mut fs = new(20);
    fs.boot = Some(record);
    assert(fs.alloc_at(5) && fs.alloc_at(6));
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit_both().unwrap();
    let mut again = Fs::new(fs.store.image());
    again.format(20).unwrap();
    assert_eq(count_names(inout again, ROOT_INO), 0); // a new, empty filesystem
    assert(again.boot == Some(record));
    // Raw, in both superblocks: the boot ROM reads block 0's words.
    let st = again.store.image();
    for b in 0..FS_SUPERS {
        assert_eq(st.word(b, word_of(FS_HEAD_BOOT)), BOOT_MAGIC);
        assert_eq(st.word(b, word_of(BOOT_FIRST)), 5);
        assert_eq(st.word(b, word_of(BOOT_COUNT)), 2);
        assert_eq(st.word(b, word_of(BOOT_PAGE)), 1);
        assert_eq(st.word(b, word_of(BOOT_ENTRY)), FW_BOOT);
    }
    let back = remount(again);
    assert(back.in_use(5) && back.in_use(6) && !back.in_use(7));
}

#[test]
fn a_fallback_walks_its_tree_afresh() {
    // Copy-on-write copies only the path to a change, so the newer tree
    // shares leaves with the older, and a walk of the newer that stops at
    // the damage has marked some of them already. Walked again on top of
    // those marks, the older tree would look like blocks used twice.
    let mut fs = new(60);
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    let mut last = 0;
    for i in 0..300 {
        let n = numbered(inout name, "m", i, 3, "");
        last = fs.create(ROOT_INO, name[0..n], T_FILE, MODE_FILE).unwrap().ino;
    }
    fs.commit().unwrap(); // commit 3, in block 1
    let three = remount(fs);
    // The newest inode's record: the last key, so the last leaf alone
    // changes, and the walk reaches it after every shared one.
    let mut node = fs.iget(last).unwrap();
    node.mode = 384; // 0o600
    fs.iput(node).unwrap();
    fs.commit().unwrap(); // commit 4, in block 0
    let four = remount(fs);
    let mut new_leaves = 0;
    let mut new_leaf = 0;
    let mut shared = 0;
    for b in FS_SUPERS..60 {
        if four.in_use(b) && !three.in_use(b) && b != four.root {
            new_leaves += 1;
            new_leaf = b;
        }
        if four.in_use(b) && three.in_use(b) {
            shared += 1;
        }
    }
    // One new leaf, and leaves shared before it.
    assert(new_leaves == 1 && shared > 0);
    let mut image = fs.store.image();
    image.flip(new_leaf, N_ITEMS + 2);
    let mut back = Fs::new(image);
    back.mount().unwrap();
    assert(supers_are(back, Super::TreeDamaged(4), Super::Good(3)));
    assert_eq(back.super_used, 1);
    assert_eq(count_names(inout back, ROOT_INO), 300);
}

#[test]
fn a_failed_mount_leaves_the_newest_sound_root_to_report_on() {
    // sbin/fsck walks `root` after a failed mount to say where the damage
    // is: the newest sound superblock's tree, not the last one tried.
    let mut fs = new(10);
    let two = fs.root;
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3, in block 1
    let three = fs.root;
    assert(two != three);
    let mut image = fs.store.image();
    image.flip(two, N_ITEMS + 2);
    image.flip(three, N_ITEMS + 2);
    let mut back = Fs::new(image);
    assert(back.mount() == Err(E_IO));
    assert(supers_are(back, Super::TreeDamaged(2), Super::TreeDamaged(3)));
    assert_eq(back.root, three);
    // With no sound superblock there is no tree to name.
    let mut image = fs.store.image();
    for b in 0..SUPERS {
        image.flip(b, SB_INODES);
    }
    let mut back = Fs::new(image);
    back.root = 7;
    assert(back.mount() == Err(E_IO));
    assert_eq(back.root, 0);
}

#[test]
fn a_block_0_whose_tree_is_damaged_still_boots() {
    // Its boot record and the kernel's blocks are whole, so check names
    // the tree and says nothing about booting.
    let mut fs = new(20);
    fs.boot = Some(Boot { first: 5, count: 2, page: 1, entry: FW_BOOT });
    assert(fs.alloc_at(5) && fs.alloc_at(6));
    fs.commit().unwrap(); // commit 3, in block 1, with the record
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 4, in block 0, a new root
    let mut image = fs.store.image();
    image.flip(fs.root, N_ITEMS + 2);
    let mut back = Fs::new(image);
    back.mount().unwrap();
    assert(supers_are(back, Super::TreeDamaged(4), Super::Good(3)));
    let first = match back.boot {
        Some(b) => b.first,
        None => -1,
    };
    assert_eq(first, 5);
    assert(finds(inout back, "superblock 0: commit 4's tree is damaged"));
}

#[test]
fn a_root_of_an_unknown_kind_in_the_older_superblock_refuses_the_mount() {
    // Block 1 holds commit 1, the older: a newer version's entry there
    // refuses the mount as much as one in the newer superblock does.
    let mut image = new(10).store.image();
    set_super_word(inout image, 1, SB_TABLE + RT_WORDS + RT_KIND, RT_LIVE);
    let before = image.image();
    let mut fs = Fs::new(image);
    assert(fs.mount() == Err(E_NOFS));
    assert(supers_are(fs, Super::Good(2), Super::Newer));
    assert(fs.store.same(before));
}

#[test]
fn a_superblock_naming_a_root_or_size_it_cannot_have_is_damaged() {
    let cases = [
        (SB_ROOT, FS_SUPERS - 1),
        (SB_ROOT, 10), // the disk's end: new(10) has blocks 0 to 9
        (word_of(FS_HEAD_BLOCKS), FS_SUPERS),
        (word_of(FS_HEAD_BLOCKS), FS_MAX_BLOCKS + 1),
    ];
    for i in 0..4 {
        let (word, value) = cases[i];
        let mut image = new(10).store.image();
        set_super_word(inout image, 0, word, value);
        let mut fs = Fs::new(image);
        assert(fs.mount().is_ok());
        assert(supers_are(fs, Super::Damaged, Super::Good(1)));
    }
}

// A filesystem whose root is an inner node over several leaves.
fn tall() -> Fs[MemStore] {
    let mut fs = new(200);
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for i in 0..400 {
        let n = numbered(inout name, "file-", i, 3, "");
        fs.create(ROOT_INO, name[0..n], T_FILE, MODE_FILE).unwrap();
    }
    fs.commit().unwrap();
    fs
}

#[test]
fn inner_nodes_record_each_childs_sum() {
    let mut fs = tall();
    let root = fs.root;
    let s = fs.node(root).unwrap();
    assert(node::level(fs.store, s) > 0);
    let n = node::count(fs.store, s);
    let mut pos = node::ITEMS;
    for _ in 0..n {
        let s = fs.node(root).unwrap();
        let vlen = node::vlen(fs.store, s, pos);
        let c = node::value(fs.store, s, pos, CH_BLOCK);
        let sum = node::value(fs.store, s, pos, CH_SUM);
        let next = pos + node::size(fs.store, s, pos);
        assert_eq(vlen, CHILD_WORDS);
        let cs = fs.node(c).unwrap();
        assert_eq(fs.store.word(cs, N_SUM), sum);
        pos = next;
    }
    let rs = fs.node(root).unwrap();
    assert_eq(fs.live.sum, fs.store.word(rs, N_SUM));
    // Raw in the superblock too, and every node's own sum sound when read
    // afresh: a parent sealed before its child's sum went in would not be.
    let st = fs.store.image();
    assert_eq(st.word(super_block(fs.seq), SB_TABLE + RT_SUM), fs.live.sum);
    let mut again = remount(fs);
    assert(check::check(inout again).is_empty());
}

// Node `b`'s last item's child.
fn last_child(inout fs: Fs[MemStore], b: Word) -> Word {
    let s = fs.node(b).unwrap();
    assert(node::level(fs.store, s) > 0); // node b is not a leaf
    let mut pos = node::ITEMS;
    for _ in 1..node::count(fs.store, s) {
        pos += node::size(fs.store, s, pos);
    }
    node::value(fs.store, s, pos, CH_BLOCK)
}

// tall(), then a file "zzz", committed: the image after, the old tree's
// root and last leaf, the new tree's, and zzz's inode number. zzz's
// inode is the highest key, so the new last leaf is fresh in that commit,
// and the old one, a sound node it replaced, is still on the disk.
fn zzz() -> (MemStore, [Word; 2], [Word; 2], Word) {
    let mut fs = tall();
    let before = fs.store.image();
    let r = fs.root;
    let old = [r, last_child(inout fs, r)];
    let zzz = fs.create(ROOT_INO, "zzz", T_FILE, MODE_FILE).unwrap().ino;
    fs.commit().unwrap();
    let r = fs.root;
    let new = [r, last_child(inout fs, r)];
    let image = fs.store.image();
    for i in 0..2 {
        assert(old[i] != new[i]); // a new block for each
        assert(fs.is_held(old[i])); // the old one is held, free after the next commit
        assert(same_block(image, old[i], before, old[i])); // and still on the disk
        assert(!same_block(image, new[i], image, old[i])); // and not the new one
    }
    let s = fs.node(new[1]).unwrap();
    let mut pos = node::ITEMS;
    for _ in 1..node::count(fs.store, s) {
        pos += node::size(fs.store, s, pos);
    }
    let k = node::key(fs.store, s, pos);
    // The new last leaf ends with zzz's inode.
    assert(k.ino() == zzz && k.kind() == K_INODE);
    (image, old, new, zzz)
}

#[test]
fn a_stale_child_is_caught_by_its_parent() {
    let (image, old, new, _) = zzz();
    let image = copied(image, old[1], new[1]); // a sound node, the wrong one
    let mut fs = Fs::new(image);
    fs.mount().unwrap();
    assert(tree_damaged(fs.supers[1 - fs.super_used]));
    assert(!has_zzz(inout fs));
}

#[test]
fn a_stale_root_is_caught_by_the_superblock() {
    let (image, old, new, _) = zzz();
    let image = copied(image, old[0], new[0]);
    let mut fs = Fs::new(image);
    fs.mount().unwrap();
    assert(tree_damaged(fs.supers[1 - fs.super_used]));
    assert(!has_zzz(inout fs));
}

#[test]
fn a_read_through_a_stale_child_fails() {
    let (image, old, new, zzz) = zzz();
    let lost = copied(image, old[1], new[1]);
    let mut fs = Fs::new(image);
    fs.mount().unwrap();
    let node = fs.iget(zzz).unwrap(); // read from the sound disk
    fs.forget_cached();
    fs.store = lost; // the disk lost a write after the mount
    // iget says E_IO for a record that is not there too: get tells a
    // stale leaf (E_IO) from one without the record (Ok(false)).
    let mut it = Item::new();
    assert(fs.get(Key::inode(zzz), inout it) == Err(E_IO));
    assert_eq(err_of(fs.iget(zzz)), E_IO);
    // A write goes down the same way, and must not copy the stale leaf
    // into the next commit's tree.
    assert_eq(err_of(fs.iput(node)), E_IO);
    fs.abort();
    let bad = check::check(inout fs);
    assert(bad.n <= check::FOUND_MAX);
    let mut any = false;
    for i in 0..bad.n {
        let t = bad.text(i);
        let m = t.text();
        let end = "'s sum is not the one it records";
        if m.len() >= end.len() && same(m[m.len() - end.len()..m.len()], end) {
            any = true;
        }
    }
    assert(any);
}

// Room for the keys of one node.
const KEYS_OF: Word = 600;

// Node `b`'s items' keys, into `out`: how many.
fn keys_of(inout fs: Fs[MemStore], b: Word, inout out: [Key; KEYS_OF]) -> Word {
    let s = fs.node(b).unwrap();
    let mut pos = node::ITEMS;
    let n = node::count(fs.store, s);
    for i in 0..n {
        out[i] = node::key(fs.store, s, pos);
        pos += node::size(fs.store, s, pos);
    }
    n
}

// A filesystem with inode keys 1,000 to 1,499 put, all words 7,
// committed: a root over two leaves.
fn two_leaves() -> Fs[MemStore] {
    let mut fs = new(50);
    let v = [7; INODE_WORDS];
    for i in 1000..1500 {
        fs.put(Key::inode(i), v[..]).unwrap();
    }
    fs.commit().unwrap();
    fs
}

#[test]
fn a_root_that_gives_way_to_a_stale_child_fails() {
    // A root left with one child gives way to it, and the next commit
    // records that child's sum as the root's: it must be the node its
    // parent recorded, or the commit would make a lost write the tree.
    let mut fs = two_leaves();
    let three = fs.root;
    let mut keys: [Key; KEYS_OF] = [Key::empty(); KEYS_OF];
    assert_eq(keys_of(inout fs, three, inout keys), 2); // a root over two leaves
    let s = fs.node(three).unwrap();
    let left = node::value(fs.store, s, node::ITEMS, CH_BLOCK);
    let old_right = last_child(inout fs, three);
    let before = fs.store.image();
    // The last record: a new right leaf, the old one left on the disk.
    let eight = [8; INODE_WORDS];
    fs.put(Key::inode(1499), eight[..]).unwrap();
    fs.commit().unwrap();
    let four = fs.root;
    let new_right = last_child(inout fs, four);
    let s = fs.node(four).unwrap();
    assert_eq(node::value(fs.store, s, node::ITEMS, CH_BLOCK), left); // the same left leaf
    assert(new_right != old_right);
    let image = fs.store.image();
    assert(same_block(image, old_right, before, old_right)); // the old right leaf is on the disk
    let lost = copied(image, old_right, new_right);
    let mut fs = Fs::new(image);
    fs.mount().unwrap();
    let n = keys_of(inout fs, left, inout keys);
    fs.store = lost;
    // Every record of the left leaf: the last delete leaves the root one
    // child, the right leaf, which the disk has lost the write of.
    for i in 0..n - 1 {
        assert(fs.delete(keys[i]) == Ok(true));
    }
    assert(fs.delete(keys[n - 1]) == Err(E_IO));
}

// The root's lost write after the mount, as a_read_through_a_stale_child_fails
// is a child's: a read through the old tree's root, sound and still on the
// disk, must fail.
#[test]
fn a_read_through_a_stale_root_fails() {
    let (image, old, new, zzz) = zzz();
    let lost = copied(image, old[0], new[0]); // the root's write lost
    let mut fs = Fs::new(image);
    fs.mount().unwrap();
    assert(fs.iget(zzz).is_ok()); // zzz is there on the sound disk
    fs.forget_cached();
    fs.store = lost;
    let mut it = Item::new();
    assert(fs.get(Key::inode(zzz), inout it) == Err(E_IO)); // a read through a stale root
}

// A commit that leaves the root as it is must not take a stale root's sum
// into the root table: a lost change that moves no count would then mount
// and check clean.
#[test]
fn a_commit_that_keeps_the_root_keeps_its_recorded_sum() {
    let mut fs = tall();
    let before = fs.store.image();
    let old_root = fs.root;
    let ino = fs.next_ino - 1;
    let mut n = fs.iget(ino).unwrap();
    n.mtime = Time { secs: 1900000000, nanos: 7 };
    fs.iput(n).unwrap();
    fs.commit().unwrap();
    let new_root = fs.root;
    let image = fs.store.image();
    assert(old_root != new_root);
    assert(same_block(image, old_root, before, old_root)); // the old root is still on the disk
    let lost = copied(image, old_root, new_root); // the root's write lost
    let mut fs = Fs::new(image);
    fs.mount().unwrap();
    fs.forget_cached();
    fs.store = lost;
    let _ = fs.commit_both();
    let mut m = Fs::new(fs.store.image());
    let mounted = m.mount().is_ok();
    let silent = mounted
        && check::check(inout m).is_empty()
        && match m.iget(ino) {
            Ok(n) => n.mtime.secs != 1900000000,
            Err(_) => true,
        };
    // The stale root mounted and checked clean with the mtime change gone.
    assert(!silent);
}

// The child a root gave way to is the root until the commit, with a sum
// the root table does not hold yet: a read through it, in the same call,
// still works.
#[test]
fn a_root_given_way_to_reads_before_the_commit() {
    let first = two_leaves();
    let mut fs = remount(first);
    let root = fs.root;
    let mut keys: [Key; KEYS_OF] = [Key::empty(); KEYS_OF];
    assert_eq(keys_of(inout fs, root, inout keys), 2); // a root over two leaves
    let s = fs.node(root).unwrap();
    let left = node::value(fs.store, s, node::ITEMS, CH_BLOCK);
    let right = last_child(inout fs, root);
    let gone = keys_of(inout fs, left, inout keys);
    for i in 0..gone {
        assert(fs.delete(keys[i]) == Ok(true));
    }
    assert_eq(fs.root, right); // the root gave way to the right leaf
    assert(!fs.is_fresh(right) && fs.root != fs.live.root);
    let mut it = Item::new();
    assert(fs.get(Key::inode(1499), inout it) == Ok(true));
    fs.commit().unwrap();
    // The records are not a filesystem's, so not check: the tree's shape
    // and sums, and the record read again.
    let mut again = remount(fs);
    let left_over = 1 + 500 - gone; // the root directory's inode too
    let mut found = check::Found::new();
    assert(check::records(inout again, inout found) == Ok(left_over));
    assert(again.get(Key::inode(1499), inout it) == Ok(true));
}

#[test]
fn blocks_a_commit_frees_wait_one_more_commit() {
    let mut fs = new(20);
    assert(fs.free_blocks() == 17 && fs.held_count() == 0);
    let first = fs.root;
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert(fs.is_held(first) && fs.in_use(first));
    assert(fs.free_blocks() == 16 && fs.held_count() == 1);
    fs.create(ROOT_INO, "g", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert(!fs.in_use(first));
    assert(fs.free_blocks() == 16 && fs.held_count() == 1);
}

#[test]
fn a_remount_holds_what_the_older_tree_alone_uses() {
    let mut fs = new(20);
    let first = fs.root;
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let again = remount(fs);
    assert(again.is_held(first));
    assert_eq(again.held_count(), 1);
    assert(supers_are(again, Super::Good(2), Super::Good(3)));
}

// Whether `fs` holds `data` and `leaf`, and those alone.
fn holds_two(fs: Fs[MemStore], data: Word, leaf: Word) -> bool {
    fs.is_held(data) && fs.in_use(data) && fs.is_held(leaf) && fs.in_use(leaf) && fs.held_count() == 2
}

// The older tree's data blocks are held too, in the mount that freed
// them and in a mount afresh, which finds them through its extents.
#[test]
fn a_remount_holds_the_data_blocks_the_older_tree_alone_uses() {
    let mut fs = new(20);
    let f = fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    let data = put(inout fs, f.ino, 0, 0, 0).unwrap();
    let mut node = fs.iget(f.ino).unwrap();
    node.size = PAGE;
    fs.iput(node).unwrap();
    fs.commit_both().unwrap(); // commits 3 and 4 name the file, nothing held
    let leaf = fs.root;
    fs.unlink(ROOT_INO, "f").unwrap();
    fs.commit().unwrap(); // commit 5: the leaf and the data block freed
    let again = remount(fs);
    assert(holds_two(fs, data, leaf)); // one mount
    assert(holds_two(again, data, leaf)); // a mount afresh
    assert(supers_are(again, Super::Good(4), Super::Good(5)));
}

// Damage the older tree alone: the newer mounts, the older is reported
// and what its walk held stays held, and the next commit, which writes
// over the older superblock, heals it.
#[test]
fn a_damaged_older_tree_is_reported_and_heals() {
    let mut fs = new(20);
    let first = fs.root; // commit 2's root, in commit 3's hold alone
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3, in block 1
    let mut image = fs.store.image();
    image.flip(first, N_ITEMS + 2);
    let mut back = Fs::new(image);
    back.mount().unwrap();
    assert(supers_are(back, Super::TreeDamaged(2), Super::Good(3)));
    assert_eq(back.super_used, 1);
    assert(back.is_held(first));
    assert(finds(inout back, "superblock 0: commit 2's tree is damaged"));
    back.create(ROOT_INO, "g", T_FILE, MODE_FILE).unwrap();
    back.commit().unwrap(); // commit 4, into block 0
    let mut healed = remount(back);
    assert(supers_are(healed, Super::Good(4), Super::Good(3)));
    assert(check::check(inout healed).is_empty());
}

// The older tree's walk compares each node with the sum its parent
// records, as the mount's does: a sound node in the wrong place there,
// a lost write of it, damages the older tree.
#[test]
fn a_stale_node_in_the_older_tree_is_caught() {
    let (image, old, new, _) = zzz();
    let mut whole = Fs::new(image.image());
    whole.mount().unwrap();
    assert(supers_are(whole, Super::Good(4), Super::Good(3))); // sound before the copy
    let image = copied(image, new[1], old[1]); // the old last leaf, now the new one's words
    let mut fs = Fs::new(image);
    fs.mount().unwrap();
    assert(supers_are(fs, Super::Good(4), Super::TreeDamaged(3)));
    assert_eq(fs.super_used, 0);
}

// An older tree whose root names its old last leaf twice, its sums all
// sound: the leaf is held at the first and used twice at the second.
#[test]
fn a_node_the_older_tree_uses_twice_damages_it() {
    let (image, old, _, _) = zzz();
    let mut st = image;
    let s = st.load(old[1]).unwrap();
    let leaf_sum = st.word(s, N_SUM);
    let s = st.load(old[0]).unwrap();
    let at = node::value_at(st, s, node::ITEMS);
    assert(st.word(s, at + CH_BLOCK) != old[1]); // the first child is another leaf
    st.set_word(s, at + CH_BLOCK, old[1]);
    st.set_word(s, at + CH_SUM, leaf_sum);
    node::seal(inout st, s, 3);
    let root_sum = st.word(s, N_SUM);
    st.flush().unwrap();
    set_super_word(inout st, 1, SB_TABLE + RT_SUM, root_sum); // commit 3's
    let mut fs = Fs::new(st);
    fs.mount().unwrap();
    assert(supers_are(fs, Super::Good(4), Super::TreeDamaged(3)));
    assert_eq(fs.super_used, 0);
}

// An older tree with two extents naming one block no tree else uses.
#[test]
fn a_data_block_the_older_tree_uses_twice_damages_it() {
    let mut fs = new(30);
    let d = 10;
    assert(!fs.in_use(d));
    let extent = Extent { start: d, len: 1, birth: 1, sums: [0; EXT_MAX] };
    let mut e = [0; VALUE_MAX];
    let n = extent.value(inout e);
    let keys = [Key::extent(ROOT_INO + 1, 1), Key::extent(ROOT_INO + 2, 1)];
    for i in 0..2 {
        fs.put(keys[i], e[0..n]).unwrap();
    }
    fs.commit().unwrap(); // commit 3, its leaf in the older tree alone after the next
    for i in 0..2 {
        assert(fs.delete(keys[i]) == Ok(true));
    }
    fs.commit().unwrap(); // commit 4
    let again = remount(fs);
    assert(supers_are(again, Super::Good(4), Super::TreeDamaged(3)));
    assert_eq(again.super_used, 0);
}

// A mount learns what is held afresh, whatever the Fs held before: the
// file server mounts its Fs again after a commit the disk refused.
#[test]
fn a_mount_forgets_what_was_held_before() {
    let mut fs = new(20);
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert_eq(fs.held_count(), 1);
    fs.store = new(20).store.image(); // a disk nothing is held on
    fs.mount().unwrap();
    assert(supers_are(fs, Super::Good(2), Super::Good(1)));
    assert_eq(fs.held_count(), 0);
}

// A commit that moves the boot record leaves the older superblock naming
// the old kernel's blocks, and when that is block 0 the boot ROM still
// reads them. The commit holds them in memory; a mount afresh must hold
// them too, or the first transaction after a reboot may write over the
// kernel block 0 boots.
#[test]
fn a_remount_holds_the_blocks_the_older_boot_record_alone_names() {
    let mut fs = new(20);
    fs.boot = Some(Boot { first: 5, count: 2, page: 1, entry: FW_BOOT });
    assert(fs.alloc_at(5) && fs.alloc_at(6));
    fs.commit_both().unwrap(); // commits 3 and 4: block 0 is the newer
    fs.release(5);
    fs.release(6);
    assert(fs.alloc_at(8) && fs.alloc_at(9));
    fs.boot = Some(Boot { first: 8, count: 2, page: 1, entry: FW_BOOT });
    fs.commit().unwrap(); // commit 5, into block 1: block 0 still names 5 and 6
    // The precondition: the commit holds the old kernel's blocks.
    assert(fs.is_held(5) && fs.is_held(6));
    let again = remount(fs);
    assert(supers_are(again, Super::Good(4), Super::Good(5)));
    assert_eq(again.super_used, 1);
    // A mount afresh holds what the commit held.
    assert(again.in_use(5) && again.in_use(6));
    assert_eq(again.held_count(), fs.held_count());
}

// super_used names the superblock holding the state the Fs has: the one
// the mount took, then the one each commit writes, which a mount afresh
// would take. The host tool reports it after changes in one batch.
#[test]
fn super_used_follows_each_commit() {
    let mut fs = new(10);
    assert(fs.seq == 2 && fs.super_used == 0); // format's second commit is block 0's
    fs.create(ROOT_INO, "a", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    assert(fs.seq == 3 && fs.super_used == 1);
    assert_eq(remount(fs).super_used, fs.super_used);
    fs.commit_both().unwrap(); // nothing changed: the second commit alone
    assert(fs.seq == 4 && fs.super_used == 0);
    assert_eq(remount(fs).super_used, fs.super_used);
}

#[test]
fn a_mount_that_fails_on_the_roots_sum_says_so() {
    let mut fs = new(10);
    fs.create(ROOT_INO, "f", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap(); // commit 3, in block 1
    let root = fs.root;
    let mut st = fs.store.image();
    let s = st.load(root).unwrap();
    node::seal(inout st, s, 99);
    st.flush().unwrap();
    st.flip(0, SB_INODES);
    let mut back = Fs::new(st);
    assert(back.mount() == Err(E_IO));
    assert(supers_are(back, Super::Damaged, Super::TreeDamaged(3)));
    let why = check::why_not_mounted(inout back).text();
    // The message names the root, or its sum.
    assert(contains(why.text(), "root"));
}

// Two committed trees whose roots are inner nodes and share a leaf: the
// image, the older root, the newest, and the shared leaf. A file made
// last changes only the first leaf (the root directory's inode) and the
// last, so with enough leaves some between are both trees'.
fn two_trees() -> (MemStore, Word, Word, Word) {
    let mut fs = new(200);
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for i in 0..1200 {
        let n = numbered(inout name, "file-", i, 4, "");
        fs.create(ROOT_INO, name[0..n], T_FILE, MODE_FILE).unwrap();
    }
    fs.commit().unwrap();
    let old = fs.root;
    fs.create(ROOT_INO, "zzz", T_FILE, MODE_FILE).unwrap();
    fs.commit().unwrap();
    let newest = fs.root;
    assert(old != newest);
    let mut st = fs.store.image();
    let mut older: [Word; KEYS_OF] = [0; KEYS_OF];
    let n_older = children(inout st, old, inout older);
    let mut newer: [Word; KEYS_OF] = [0; KEYS_OF];
    let n_newer = children(inout st, newest, inout newer);
    let mut leaf = -1;
    for i in 0..n_newer {
        for j in 0..n_older {
            if leaf < 0 && newer[i] == older[j] {
                leaf = newer[i];
            }
        }
    }
    assert(leaf >= 0); // a leaf both trees share
    (st, old, newest, leaf)
}

// Inner node `root`'s children, into `out`: how many.
fn children(inout st: MemStore, root: Word, inout out: [Word; KEYS_OF]) -> Word {
    let s = st.load(root).unwrap();
    assert(node::level(st, s) > 0);
    let mut pos = node::ITEMS;
    let n = node::count(st, s);
    for i in 0..n {
        out[i] = node::value(st, s, pos, CH_BLOCK);
        pos += node::size(st, s, pos);
    }
    n
}

// `st` with node `b` sealed again for another commit: a sound node, but
// not the one its parent or the root table records.
fn resealed(sink mut st: MemStore, b: Word) -> MemStore {
    let s = st.load(b).unwrap();
    node::seal(inout st, s, 99);
    st.flush().unwrap();
    st
}

// Mount `st`, which must fail with both trees tried and found damaged,
// and say why as the checker does.
fn both_trees_fail(sink st: MemStore, newest: Word) -> check::Text {
    let mut back = Fs::new(st);
    assert(back.mount() == Err(E_IO));
    // Both trees tried and damaged.
    assert(tree_damaged(back.supers[0]) && tree_damaged(back.supers[1]));
    assert_eq(back.root, newest); // the newest superblock's root, for the checker
    check::why_not_mounted(inout back).text()
}

// Both trees damaged at a leaf they share: the mount tries the newest,
// then the older, and fails. The checker compares the newest root with
// the newest superblock's RT_SUM, which it matches, and finds the leaf;
// compared with the older superblock's, the last one the mount took, it
// would blame the root.
#[test]
fn a_mount_that_fails_on_both_trees_blames_the_shared_leaf_not_the_root() {
    let (st, _, newest, leaf) = two_trees();
    let why = both_trees_fail(resealed(st, leaf), newest);
    let mut want = check::Text::new();
    want.s("child ");
    want.num(leaf);
    want.s("'s sum");
    assert(contains(why.text(), want.text()));
}

// The newest root a lost write and the older tree damaged too: the
// checker names the root, after a mount that took both superblocks.
#[test]
fn a_mount_that_fails_on_both_trees_and_the_roots_sum_says_so() {
    let (st, _, newest, leaf) = two_trees();
    let why = both_trees_fail(resealed(resealed(st, leaf), newest), newest);
    let mut want = check::Text::new();
    want.s("the root, node ");
    want.num(newest);
    let w = want.text();
    let m = why.text();
    assert(m.len() >= w.len() && same(m[0..w.len()], w));
}

// A sound older superblock's boot record is checked against that
// superblock's own size, not the mounted one's, so it can name blocks
// past this disk. They are no blocks of this disk: the free count, and
// the kept counts behind it, must not take them.
#[test]
fn a_block_the_older_superblock_names_past_this_disk_is_not_counted() {
    let mut fs = new(40);
    fs.boot = Some(Boot { first: 30, count: 2, page: 1, entry: FW_BOOT });
    assert(fs.alloc_at(30) && fs.alloc_at(31));
    fs.commit_both().unwrap();
    let mut image = fs.store.image();
    let older = 1 - fs.super_used;
    set_super_word(inout image, older, word_of(FS_HEAD_BLOCKS), 60);
    set_super_word(inout image, older, word_of(BOOT_FIRST), 45);
    let mut again = Fs::new(image.image());
    again.mount().unwrap();
    match again.supers[older] {
        Super::Good(_) => {}
        _ => panic("the precondition: the older superblock is sound"),
    }
    assert_eq(again.blocks, 40); // the precondition: the newer superblock is mounted
    let s = image.load(older).unwrap();
    // The precondition: its boot record names blocks past the disk.
    assert_eq(image.word(s, word_of(BOOT_FIRST)), 45);
    let mut free = 0;
    for b in 0..again.blocks {
        if !again.in_use(b) {
            free += 1;
        }
    }
    assert_eq(again.free_blocks(), free); // free blocks are this disk's
    counts_ok(again);
}
