// Disks whose sums are right and whose records no filesystem writes: made
// on purpose, or by a bug. Not carried: the Rust crate does not refuse
// these (docs/decisions/2026-12-25-damaged-disks-in-tryst-only.md).

use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
use layout::BLOCK_WORDS;
use layout::FS_SUPERS;
use layout::FS_HEAD_BOOT;
use layout::BOOT_MAGIC;
use layout::BOOT_FIRST;
use layout::BOOT_COUNT;
use layout::SB_TABLE;
use layout::RT_ROOT;
use layout::RT_SUM;
use layout::N_SEQ;
use layout::N_SUM;
use layout::IT_KEY;
use layout::E_IO;
use check;
use fs::Fs;
use fs::SUPERS;
use fs::word_of;
use key::Key;
use mem::MemStore;
use node;
use node::ROOM;
use store::Store;
use tree::SIZED_MAX;
use common::new;
use common::contains;
use common::key_of;
use supers_tests::set_super_word;

const WORD_MAX: Word = 3812798742493;

// The disk `st` with node `b` summed again and the root of both
// superblocks, so that what is wrong in it is all that is wrong.
fn rooted(sink mut st: MemStore, b: Word) -> Fs[MemStore] {
    let s = st.load(b).unwrap();
    let seq = st.word(s, N_SEQ);
    node::seal(inout st, s, seq);
    let sum = st.word(s, N_SUM);
    st.flush().unwrap();
    for sb in 0..SUPERS {
        set_super_word(inout st, sb, SB_TABLE + RT_ROOT, b);
        set_super_word(inout st, sb, SB_TABLE + RT_SUM, sum);
    }
    Fs::new(st)
}

// The checker's words for why `fs` does not mount.
fn refused(inout fs: Fs[MemStore], part: [Tryte]) {
    assert(fs.mount() == Err(E_IO));
    let why = check::why_not_mounted(inout fs).text();
    assert(contains(why.text(), part));
}

// An inner item without a block and a sum, as the last of a full block:
// the walk read them past the block's end.
#[test]
fn a_mount_refuses_an_inner_item_without_a_child() {
    let mut fs = new(40);
    fs.commit_both().unwrap();
    let leaf = fs.root;
    let mut st = fs.store.image();
    let s = st.load(leaf).unwrap();
    let sum = st.word(s, N_SUM);
    let s = st.zeros(20).unwrap();
    node::init(inout st, s, 1);
    let first = key_of([0, 0][..]);
    node::insert_zeroed(inout st, s, node::ITEMS, first, ROOM - 2 * (IT_KEY + 2));
    let at = node::value_at(st, s, node::ITEMS);
    st.set_word(s, at, leaf);
    st.set_word(s, at + 1, sum);
    let end = node::end(st, s);
    node::insert_zeroed(inout st, s, end, key_of([50, 0][..]), 0);
    assert_eq(node::end(st, s), BLOCK_WORDS); // the precondition
    st.flush().unwrap();
    let mut fs = rooted(st, 20);
    refused(inout fs, "a child that is not a block and a sum");
}

// An extent is what its kind says, whatever its key's length: rm frees
// its blocks, so one of another length must not pass the walk unread.
#[test]
fn a_mount_refuses_an_extent_whose_key_is_not_three_words() {
    for len in 2..5 {
        let mut fs = new(40);
        let ino = fs.create(ROOT_INO, "a", T_FILE, MODE_FILE).unwrap().ino;
        let mut k = Key::extent(ino, 1);
        k.len = len;
        let v = [30, 1, 1, 0]; // a sound extent: only the key is wrong
        fs.put(k, v[..]).unwrap();
        fs.commit_both().unwrap();
        let mut fs = Fs::new(fs.store.image());
        if len == 3 {
            fs.mount().unwrap();
        } else {
            refused(inout fs, "an extent makes no sense");
        }
    }
}

// A node that has no room is split in two and takes the new item in one
// half: sure to fit only while no item is past an eighth of a node.
#[test]
fn a_mount_refuses_an_item_too_long_to_split_around() {
    for past in 0..2 {
        let mut fs = new(40);
        fs.commit_both().unwrap();
        let root = fs.root;
        let mut st = fs.store.image();
        let s = st.load(root).unwrap();
        let end = node::end(st, s);
        node::insert_zeroed(inout st, s, end, key_of([99, 7][..]), SIZED_MAX - IT_KEY - 2 + past);
        assert_eq(node::size(st, s, end), SIZED_MAX + past); // the precondition
        st.flush().unwrap();
        let mut fs = rooted(st, root);
        if past == 0 {
            fs.mount().unwrap();
        } else {
            refused(inout fs, "an item is too long");
        }
    }
}

// A node that names itself, with the sum it has: every sum is right, and
// only its level says the checker's walk must stop.
#[test]
fn the_checker_stops_at_a_node_that_is_its_own_child() {
    let mut fs = new(40);
    fs.commit_both().unwrap();
    let want = 12345;
    let mut st = fs.store.image();
    let s = st.zeros(20).unwrap();
    node::init(inout st, s, 1);
    let child = [20, want];
    node::insert(inout st, s, node::ITEMS, key_of([0, 0][..]), child[..]);
    // The sum is linear in N_SEQ, so one N_SEQ gives the sum wanted: by
    // the inverse of its factor, which Newton's step finds from the
    // factor itself, right in one trit, and twice as many each time.
    st.set_word(s, N_SEQ, 0);
    let base = node::sum_of(st, s);
    st.set_word(s, N_SEQ, 1);
    let factor = node::sum_of(st, s).wrapping_sub(base);
    let mut inverse = factor;
    for _ in 0..5 {
        let two: Word = 2;
        inverse = inverse.wrapping_mul(two.wrapping_sub(factor.wrapping_mul(inverse)));
    }
    st.set_word(s, N_SEQ, want.wrapping_sub(base).wrapping_mul(inverse));
    assert_eq(node::sum_of(st, s), want); // the precondition
    st.flush().unwrap();
    let mut fs = rooted(st, 20);
    refused(inout fs, "a node is at the wrong level");
}

// The record's end is past what a word holds, and wrapped round to a
// block before the disk's end.
#[test]
fn a_boot_record_past_a_word_is_refused() {
    let firsts = [FS_SUPERS, WORD_MAX];
    for i in 0..2 {
        let mut fs = new(40);
        fs.commit_both().unwrap();
        let mut st = fs.store.image();
        for b in 0..SUPERS {
            set_super_word(inout st, b, word_of(FS_HEAD_BOOT), BOOT_MAGIC);
            set_super_word(inout st, b, word_of(BOOT_FIRST), firsts[i]);
            set_super_word(inout st, b, word_of(BOOT_COUNT), WORD_MAX);
        }
        let mut fs = Fs::new(st);
        refused(inout fs, "both superblocks are unusable");
    }
}
