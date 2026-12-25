// Disks whose sums are right and whose records no filesystem writes: made
// on purpose, or by a bug; and two that look so and are sound. Not carried: the Rust crate does not refuse
// these (docs/decisions/2026-12-25-damaged-disks-in-tryst-only.md).

use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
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
use check::CheckError;
use fs::Fs;
use fs::SUPERS;
use fs::word_of;
use key::Key;
use key::KEY_WORDS;
use mem::MemStore;
use node;
use store::Store;
use tree::SIZED_MAX;
use tree::Item;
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

// An inner item's value is a block and a sum, no less and no more: the
// walk read both without a look at its length, past the block's end when
// a shorter one was the last of a full block. Here a word too many, so
// that the child is sound and only the length is wrong.
#[test]
fn a_mount_refuses_an_inner_item_that_is_not_a_block_and_a_sum() {
    let mut fs = new(40);
    fs.commit_both().unwrap();
    let leaf = fs.root;
    for len in 2..4 {
        let mut st = fs.store.image();
        let s = st.load(leaf).unwrap();
        let sum = st.word(s, N_SUM);
        let s = st.zeros(20).unwrap();
        node::init(inout st, s, 1);
        let v = [leaf, sum, 0];
        node::insert(inout st, s, node::ITEMS, key_of([0, 0][..]), v[0..len]);
        st.flush().unwrap();
        let mut fs = rooted(st, 20);
        if len == 2 {
            fs.mount().unwrap();
        } else {
            refused(inout fs, "a child that is not a block and a sum");
        }
    }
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

// A leaf in block `b` with an item, its value empty, for each word of
// `keys`: its sum.
fn leaf_of(inout st: MemStore, b: Word, keys: [Word]) -> Word {
    let s = st.zeros(b).unwrap();
    node::init(inout st, s, 0);
    for i in 0..keys.len() {
        let end = node::end(st, s);
        node::insert_zeroed(inout st, s, end, key_of([keys[i], 7][..]), 0);
    }
    node::seal(inout st, s, 1);
    st.word(s, N_SUM)
}

// An inner node of `level` in block `b`, its keys `first` and `second`,
// over the nodes `left` and `right`, each a block and its sum: its sum.
fn inner_of(inout st: MemStore, b: Word, level: Word, first: Word, left: [Word; 2], second: Word, right: [Word; 2]) -> Word {
    let s = st.zeros(b).unwrap();
    node::init(inout st, s, level);
    node::insert(inout st, s, node::ITEMS, key_of([first, 7][..]), left[..]);
    let end = node::end(st, s);
    node::insert(inout st, s, end, key_of([second, 7][..]), right[..]);
    node::seal(inout st, s, 1);
    st.word(s, N_SUM)
}

// A disk whose tree is an inner node, its keys `first` and `second`, over
// a leaf of `left` and one of `right`.
fn two_leaves(left: [Word], right: [Word], first: Word, second: Word) -> Fs[MemStore] {
    let mut fs = new(40);
    fs.commit_both().unwrap();
    let mut st = fs.store.image();
    let a = [21, leaf_of(inout st, 21, left)];
    let b = [22, leaf_of(inout st, 22, right)];
    inner_of(inout st, 20, 1, first, a, second, b);
    st.flush().unwrap();
    rooted(st, 20)
}

// A key where a search does not look for it is found by a walk and not
// by its own key: rm looked for such an extent, did not delete it, and
// looked again, for ever.
#[test]
fn a_mount_refuses_a_key_out_of_its_place() {
    // In place: a leaf's first key its parent's or past it, a leaf with
    // none, and an inner node's first key any, since no search reads it.
    let mut fs = two_leaves([1, 2][..], [5, 6][..], 0, 5);
    fs.mount().unwrap();
    let mut fs = two_leaves([1, 2][..], [6, 7][..], 9, 5);
    fs.mount().unwrap();
    let none: [Word; 1] = [0];
    let mut fs = two_leaves(none[0..0], [5, 6][..], 0, 5);
    fs.mount().unwrap();

    misplaced([1, 5][..], [6, 7][..], "a key past its parent's next");
    misplaced([1, 6][..], [7, 8][..], "a key past its parent's next");
    misplaced([1, 2][..], [4, 6][..], "a key below its parent's");
    misplaced([2, 1][..], [5, 6][..], "keys out of order");
    misplaced([2, 2][..], [5, 6][..], "keys out of order");
    misplaced([1, 2][..], [5, 5][..], "keys out of order");
    misplaced([1, 2][..], [6, 5][..], "keys out of order");
}

fn misplaced(left: [Word], right: [Word], part: [Tryte]) {
    let mut fs = two_leaves(left, right, 0, 5);
    refused(inout fs, part);
}

// A tree a mount takes and the checker finds nothing wrong with.
fn sound(sink mut fs: Fs[MemStore]) {
    fs.mount().unwrap();
    let mut found: Vec[CheckError] = Vec::new();
    if let Err(e) = check::records(inout fs, inout found) {
        let why = e.text();
        panic(why.text());
    }
}

// A long key: few fill an inner node, so few leaves make it split.
fn wide(a: Word) -> Key {
    let mut k = Key::empty();
    k.w[0] = a;
    k.w[1] = 7;
    k.len = KEY_WORDS;
    k
}

// A delete that empties an inner node's first leaf leaves the second's
// key first, and a leaf split under it puts a lesser key after that one.
#[test]
fn the_checker_takes_a_first_key_past_the_second() {
    let mut fs = new(200);
    let v: [Word; 700] = [0; 700];
    for a in 100..130 {
        fs.put(wide(a), v[..]).unwrap();
    }
    let mut it = Item::new();
    let mut k = Key::empty();
    while fs.seek(k, true, inout it).unwrap() && it.key.ino() < 120 {
        k = it.key;
        assert(fs.delete(k).unwrap());
    }
    for a in 50..70 {
        fs.put(wide(a), v[..]).unwrap();
    }
    fs.commit_both().unwrap();
    let root = fs.root;
    let s = fs.node(root).unwrap();
    let second = node::ITEMS + node::size(fs.store, s, node::ITEMS);
    let first = node::key(fs.store, s, node::ITEMS);
    assert(node::cmp_key(fs.store, s, second, first.words()) == Trit::Neg); // the precondition
    sound(Fs::new(fs.store.image()));
}

// The same key past the parent's next, when that inner node splits.
#[test]
fn the_checker_takes_a_first_key_past_its_parents_next() {
    let mut fs = new(40);
    fs.commit_both().unwrap();
    let mut st = fs.store.image();
    let a = [21, leaf_of(inout st, 21, [1, 2][..])];
    let b = [22, leaf_of(inout st, 22, [3, 4][..])];
    let c = [23, leaf_of(inout st, 23, [5, 6][..])];
    let d = [24, leaf_of(inout st, 24, [7, 8][..])];
    let left = [25, inner_of(inout st, 25, 1, 9, a, 3, b)];
    let right = [26, inner_of(inout st, 26, 1, 5, c, 7, d)];
    inner_of(inout st, 20, 2, 0, left, 5, right);
    st.flush().unwrap();
    sound(rooted(st, 20));
}
