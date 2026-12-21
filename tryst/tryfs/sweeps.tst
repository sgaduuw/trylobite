// tests.rs's two sweeps, each over hundreds of filesystems: the leaf
// cursor's seeks against a sorted list, and size_value's split with the
// value at every place in the leaf. Most of the Rust tests' steps are
// theirs, so they are a test image of their own (sweeps_image.tst),
// which `make -j tryst-test` runs beside lib.tst's.

use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
use layout::INLINE_MAX;
use layout::IT_KEY;
use layout::CH_BLOCK;
use fs::Fs;
use key::Key;
use key::NAME_LEN;
use key::cmp;
use mem::MemStore;
use node;
use tree::Item;
use common::when;
use common::new;
use common::ok;
use common::same_key;
use common::numbered;
use common::set_size;
use common::VALUE_WORDS;
use common::inline_of;
use common::set_inline;
use common::Rand;
use common::INLINE_WORDS;
use common::KEYS;
use common::PROBES;
use common::all_keys;
use common::around;
use common::files_with_extents;

// Fill a leaf around file f, `before` files ahead of it, until it has
// less room than f's inline value needs (grown from 10 words, or new),
// then size it to INLINE_MAX's words: whether the leaf split with the
// value first in the right half, and whether last in the left. None if
// the fill itself split the leaf.
fn split_around(inout fs: Fs[MemStore], inout again: Fs[MemStore], before: Word, grow: bool) -> Option[(bool, bool)] {
    let words = INLINE_WORDS;
    // new(40), on the disk the test holds.
    fs.store.renew(40);
    fs.reset();
    fs.now = when();
    fs.format(40).unwrap();
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for n in 0..before {
        let m = numbered(inout name, "a-", n, 4, "");
        fs.create(ROOT_INO, name[0..m], T_FILE, MODE_FILE).unwrap();
    }
    let f = fs.create(ROOT_INO, "inline", T_FILE, MODE_FILE).unwrap().ino;
    let ten = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10];
    let need = if grow {
        set_inline(inout fs, f, ten[..]);
        set_size(inout fs, f, 30);
        words - 10
    } else {
        IT_KEY + 2 + words
    };
    let mut n = 0;
    loop {
        let s = fs.node(fs.root).unwrap();
        if node::level(fs.store, s) != 0 {
            return None;
        }
        if node::ROOM - node::used(fs.store, s) < need {
            break;
        }
        let m = numbered(inout name, "z-", n, 4, "");
        fs.create(ROOT_INO, name[0..m], T_FILE, MODE_FILE).unwrap();
        n += 1;
    }
    let k = Key::inline(f);
    let (b, at) = fs.size_value(k, words).unwrap();
    let s = fs.node(fs.root).unwrap();
    // The leaf split.
    assert_eq(node::level(fs.store, s), 1);
    assert_eq(node::count(fs.store, s), 2);
    let second = node::ITEMS + node::size(fs.store, s, node::ITEMS);
    let lb = node::value(fs.store, s, node::ITEMS, CH_BLOCK);
    let rb = node::value(fs.store, s, second, CH_BLOCK);
    let r = fs.node(rb).unwrap();
    let first_right = same_key(node::key(fs.store, r, node::ITEMS), k);
    let l = fs.node(lb).unwrap();
    let mut p = node::ITEMS;
    let mut last = node::ITEMS;
    while p < node::end(fs.store, l) {
        last = p;
        p += node::size(fs.store, l, p);
    }
    let last_left = same_key(node::key(fs.store, l, last), k);
    // The caller's write through the words named, at the value's end.
    let s = fs.node(b).unwrap();
    fs.store.set_word(s, at + words - 1, 7);
    set_size(inout fs, f, INLINE_MAX);
    fs.commit().unwrap();
    let mut want = [0; VALUE_WORDS];
    if grow {
        for i in 0..10 {
            want[i] = i + 1;
        }
    }
    want[words - 1] = 7;
    let mut v = [0; VALUE_WORDS];
    assert_eq(inline_of(inout fs, f, inout v), words);
    for i in 0..words {
        assert_eq(v[i], want[i]);
    }
    ok(inout fs);
    // remount, onto a disk the test holds already.
    again.store.assign(fs.store);
    again.reset();
    again.mount().unwrap();
    ok(inout again);
    assert_eq(inline_of(inout again, f, inout v), words);
    for i in 0..words {
        assert_eq(v[i], want[i]);
    }
    Some((first_right, last_left))
}

#[test]
fn size_value_at_the_cut_puts_a_growing_item_right_and_a_new_one_left() {
    // A growing item at the cut is the right half's first; a new one
    // there goes at the left half's end, before the right half's first
    // key. Sweep f's place until each case comes up. Each turn makes its
    // filesystem afresh on the two disks the test holds, which the Rust
    // makes anew each time (`new(40)` and `remount`).
    let mut fs = new(40);
    let mut again = Fs::new(MemStore::new(40));
    for g in 0..2 {
        let grow = g == 0;
        let mut runs = 0;
        let mut at_cut = 0;
        for before in 0..330 {
            match split_around(inout fs, inout again, before, grow) {
                None => {}
                Some((first_right, last_left)) => {
                    runs += 1;
                    if (grow && first_right) || (!grow && last_left) {
                        at_cut += 1;
                    }
                }
            }
        }
        assert(runs > 100); // precondition: splits
        assert(at_cut > 0); // precondition: the item at the cut
    }
}

// Room for the orders the probes are searched in (`orders`).
const ORDER: Word = 6 * PROBES;

// What a search for `k` must find among `keys` (every key, in order):
// the first that is `k` or more, more than `k` when `strict`; its index,
// or `keys.len()` for none. A binary search, where the Rust's walks the
// list: the same answer.
fn first_from(keys: [Key], k: [Word], strict: bool) -> Word {
    let mut lo = 0;
    let mut hi = keys.len();
    while lo < hi {
        let mid = (lo + hi) / 2;
        let o = cmp(keys[mid].words(), k);
        let found = o == Trit::Pos || (o == Trit::Zero && !strict);
        if found {
            hi = mid;
        } else {
            lo = mid + 1;
        }
    }
    lo
}

// Probe orders that start searches before, at and after where the last
// one ended: rising, falling, each key then the one before it, it again
// and the one after, and a shuffle. As indices into the probes, into
// `out`: how many. The Rust's shuffle draws from a binary xorshift; this
// one from Rand.
fn orders(n: Word, inout out: [Word; ORDER]) -> Word {
    let mut m = 0;
    for i in 0..n {
        out[m] = i;
        m += 1;
    }
    let mut i = n - 1;
    while i >= 0 {
        out[m] = i;
        m += 1;
        i -= 1;
    }
    for i in 1..n - 1 {
        out[m] = i;
        out[m + 1] = i - 1;
        out[m + 2] = i;
        out[m + 3] = i + 1;
        m += 4;
    }
    let start = m;
    for i in 0..n {
        out[m] = i;
        m += 1;
    }
    let mut r = Rand { seed: 2654435769 };
    let mut i = n - 1;
    while i >= 1 {
        let j = r.below(i + 1);
        let t = out[start + i];
        out[start + i] = out[start + j];
        out[start + j] = t;
        i -= 1;
    }
    m
}

// Seek each of the probes `order` names, in that order, at both
// strictnesses, and compare with what `keys` says.
fn seeks_agree(inout fs: Fs[MemStore], keys: [Key], probes: [Key], order: [Word]) {
    let mut it = Item::new();
    for i in 0..order.len() {
        let p = probes[order[i]];
        for st in 0..2 {
            let strict = st == 1;
            let got = fs.seek(p, strict, inout it).unwrap();
            let want = first_from(keys, p.words(), strict);
            if want == keys.len() {
                assert(!got);
            } else {
                assert(got);
                assert(same_key(it.key, keys[want]));
            }
        }
    }
}

#[test]
fn a_seek_from_the_leaf_cursor_finds_what_a_walk_from_the_start_does() {
    let mut fs = new(600);
    files_with_extents(inout fs, 0, 450);
    fs.commit().unwrap();
    let root = fs.node(fs.root).unwrap();
    assert(node::level(fs.store, root) > 0); // precondition: more than one leaf
    let mut keys = [Key::empty(); KEYS];
    let nk = all_keys(inout fs, inout keys);
    let mut probes = [Key::empty(); PROBES];
    let np = around(keys[0..nk], inout probes);
    let mut order = [0; ORDER];
    let no = orders(np, inout order);
    seeks_agree(inout fs, keys[0..nk], probes[0..np], order[0..no]); // committed

    // A change in between: fresh leaves, then committed ones.
    files_with_extents(inout fs, 450, 20);
    let mut changed = [Key::empty(); KEYS];
    let nc = all_keys(inout fs, inout changed);
    seeks_agree(inout fs, changed[0..nc], probes[0..np], order[0..no]); // changed
    fs.commit().unwrap();
    seeks_agree(inout fs, changed[0..nc], probes[0..np], order[0..no]); // changed and committed

    // And one aborted, its searches between.
    files_with_extents(inout fs, 470, 10);
    let mut aborted = [Key::empty(); KEYS];
    let na = all_keys(inout fs, inout aborted);
    seeks_agree(inout fs, aborted[0..na], probes[0..np], order[0..no / 4]); // to be aborted
    fs.abort();
    seeks_agree(inout fs, changed[0..nc], probes[0..np], order[0..no]); // aborted
    ok(inout fs);
}
