// Helpers the test modules share, across the test images. A module of
// its own with no tests in it, since an image runs every test of every
// module it holds: sweeps.tst's image takes these without tests.tst's
// tests.

use layout::PAGE;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::MODE_FILE;
use layout::EXT_MAX;
use layout::INLINE_MAX;
use layout::CH_BLOCK;
use layout::K_EXTENT;
use layout::N_ITEMS;
use check;
use extent::Extent;
use fs::Fs;
use fs::Time;
use fs::Super;
use inline::Span;
use store::Store;
use key::Key;
use key::NAME_LEN;
use key::cmp;
use mem::MemStore;
use node;
use tree::Item;

// Helpers.

// The time every test's calls happen at, unless one says otherwise.
pub fn when() -> Time {
    Time { secs: 1800000000, nanos: 5 }
}

pub fn new(blocks: Word) -> Fs[MemStore] {
    let mut fs = Fs::new(MemStore::new(blocks));
    fs.now = when();
    fs.format(blocks).unwrap();
    fs
}

// The counts, and the whole checker: on a finding, the test panics with
// its message, and says how many more there were.
pub fn ok(inout fs: Fs[MemStore]) {
    counts_ok(fs);
    let bad = check::check(inout fs);
    if !bad.is_empty() {
        let mut t = bad.text(0);
        if bad.n > 1 {
            t.s(", and ");
            t.num(bad.n - 1);
            t.s(" more");
        }
        panic(t.text());
    }
}

// The counts the free blocks and the release read, kept as blocks change
// (Bits::len), agree with a walk of the words.
pub fn counts_ok(fs: Fs[MemStore]) {
    assert_eq(fs.used.len(), fs.used.count(fs.blocks));
    assert_eq(fs.held.len(), fs.held.count(fs.blocks));
}

// Mount the disk afresh from its image, as another program would.
pub fn remount(fs: Fs[MemStore]) -> Fs[MemStore] {
    let mut again = Fs::new(fs.store.image());
    again.mount().unwrap();
    again
}

// remount, onto `again`'s disk rather than another: for a test that
// mounts afresh at every turn of a loop, which would otherwise take every
// disk in turn (mem.tst).
pub fn remount_onto(fs: Fs[MemStore], inout again: Fs[MemStore]) {
    again.store.assign(fs.store);
    again.reset();
    again.mount().unwrap();
}

// Mount afresh what `fs`'s disk holds, as another program would: the
// Rust's `mounted`, onto a disk the test has already.
pub fn mount_fresh(inout fs: Fs[MemStore]) {
    fs.reset();
    fs.now = when();
    fs.mount().unwrap();
    counts_ok(fs);
}

// Whether the files and directories under the roots of `a` and `b` are
// the same: every path, and every file's trytes. The Rust compares two
// `state`s, maps of every path to its contents, which want a heap; this
// walks the two trees side by side instead.
pub fn same_state(inout a: Fs[MemStore], inout b: Fs[MemStore]) -> bool {
    same_dir(inout a, inout b, ROOT_INO, ROOT_INO)
}

// Directory `da` of `a` and `db` of `b`: as many names, and each of
// `a`'s in `b`, of the same kind, and the same within.
fn same_dir(inout a: Fs[MemStore], inout b: Fs[MemStore], da: Word, db: Word) -> bool {
    if count_names(inout a, da) != count_names(inout b, db) {
        return false;
    }
    let mut it = Item::new();
    let mut after: Option[Key] = None;
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    while a.next_entry(da, after, inout it).unwrap() {
        after = Some(it.key);
        let m = it.key.name(inout name);
        let dir_a = a.iget(da).unwrap();
        let ia = a.lookup(dir_a, name[0..m]).unwrap().unwrap();
        let dir_b = b.iget(db).unwrap();
        let ib = match b.lookup(dir_b, name[0..m]).unwrap() {
            Some(ino) => ino,
            None => return false,
        };
        let is_dir = a.iget(ia).unwrap().is_dir();
        if is_dir != b.iget(ib).unwrap().is_dir() {
            return false;
        }
        let same = if is_dir { same_dir(inout a, inout b, ia, ib) } else { same_file(inout a, inout b, ia, ib) };
        if !same {
            return false;
        }
    }
    true
}

// Word `i` of what `span` reads, which starts at a word.
fn span_word(st: MemStore, span: Span, i: Word) -> Word {
    match span {
        Span::Zeros => 0,
        // A MemStore's slot is its block.
        Span::At(s, t) => st.word(s, t / 3 + i),
    }
}

// Tryte `k` of what `span` reads.
fn span_tryte(st: MemStore, span: Span, k: Word) -> Tryte {
    match span {
        Span::Zeros => 0,
        Span::At(s, t) => st.tryte(s, t + k),
    }
}

// File `ia` of `a` and `ib` of `b`: the same size and trytes, read
// through read_at a block at a time, a word at a time where they cover
// one.
fn same_file(inout a: Fs[MemStore], inout b: Fs[MemStore], ia: Word, ib: Word) -> bool {
    let size = a.iget(ia).unwrap().size;
    if b.iget(ib).unwrap().size != size {
        return false;
    }
    let mut pos = 0;
    while pos < size {
        let n = (PAGE - pos % PAGE).min(size - pos);
        let sa = a.read_at(ia, pos).unwrap();
        let sb = b.read_at(ib, pos).unwrap();
        // Each position read is a block's start, and a block or an
        // inline value starts at a word.
        if let Span::At(_, t) = sa {
            assert(t % 3 == 0);
        }
        if let Span::At(_, t) = sb {
            assert(t % 3 == 0);
        }
        for i in 0..n / 3 {
            if span_word(a.store, sa, i) != span_word(b.store, sb, i) {
                return false;
            }
        }
        for k in n - n % 3..n {
            if span_tryte(a.store, sa, k) != span_tryte(b.store, sb, k) {
                return false;
            }
        }
        pos += n;
    }
    true
}

// The newest tree's root, its commit and the superblock holding it: the
// Rust's power.rs `newest_of`.
pub struct Newest {
    pub root: Word,
    pub seq: Word,
    pub b: Word,
}

pub fn newest_of(fs: Fs[MemStore]) -> Newest {
    let b = if fs.supers[0] == Super::Good(fs.seq) { 0 } else { 1 };
    assert(fs.supers[b] == Super::Good(fs.seq));
    Newest { root: fs.live.root, seq: fs.seq, b: b }
}

// `disk`, left by a cut in the commit after `at`'s, with that newest
// tree's root damaged, mounted on `view`: it must mount from the older
// superblock, hold the state `want` has, and check must name only the
// damage. The Rust's power.rs `falls_back`.
pub fn falls_back(inout view: Fs[MemStore], disk: MemStore, at: Newest, inout want: Fs[MemStore]) {
    view.store.assign_disk_image(disk);
    view.store.flip(at.root, N_ITEMS + 2);
    mount_fresh(inout view);
    assert(view.super_used == 1 - at.b);
    assert(view.seq == at.seq - 1);
    assert(same_state(inout view, inout want));
    let bad = check::check(inout view);
    let mut t = check::Text::new();
    t.s("superblock ");
    t.num(at.b);
    t.s(": commit ");
    t.num(at.seq);
    t.s("'s tree is damaged");
    assert_eq(bad.n, 1);
    assert(same(bad.text(0).text(), t.text()));
}

// The error of a result, 0 for none: the Rust's `.err()` and
// `.unwrap_err()`, for a result whose value has no `==`.
pub fn err_of[T](sink r: Result[T, Word]) -> Word {
    match r {
        Ok(_) => 0,
        Err(e) => e,
    }
}

// Whether two keys are the same key: their words, as the Rust compares
// `words()`. Not `==`, which compares the words past the length too, and
// those of a key a seek fills in are whatever the last one left there.
pub fn same_key(a: Key, b: Key) -> bool {
    cmp(a.words(), b.words()) == Trit::Zero
}

// How many of the checker's findings say `part`: the Rust's
// `bad.iter().filter(|m| m.contains(part)).count()`. Only the findings
// `Found` keeps are read; a test that asks has fewer.
pub fn saying(bad: check::Found, part: [Tryte]) -> Word {
    assert(bad.n <= check::FOUND_MAX);
    let mut n = 0;
    for i in 0..bad.n {
        let t = bad.text(i);
        if contains(t.text(), part) {
            n += 1;
        }
    }
    n
}

// Whether string `s` has `part` in it.
pub fn contains(s: [Tryte], part: [Tryte]) -> bool {
    let mut i = 0;
    while i + part.len() <= s.len() {
        if same(s[i..i + part.len()], part) {
            return true;
        }
        i += 1;
    }
    false
}

// Whether two strings are the same.
pub fn same(a: [Tryte], b: [Tryte]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    for i in 0..a.len() {
        if a[i] != b[i] {
            return false;
        }
    }
    true
}

// Whether string `a` comes before `b`, code point by code point, as the
// Rust's Strings sort.
pub fn earlier(a: [Tryte], b: [Tryte]) -> bool {
    for i in 0..a.len().min(b.len()) {
        if a[i] != b[i] {
            return a[i] < b[i];
        }
    }
    a.len() < b.len()
}

// `pre`, then `i` in at least `digits` decimal digits, then `post`, into
// `out`: how many code points. The Rust's `format!("{pre}{i:0digits$}{post}")`.
pub fn numbered(inout out: [Tryte; NAME_LEN], pre: [Tryte], i: Word, digits: Word, post: [Tryte]) -> Word {
    let mut n = 0;
    for k in 0..pre.len() {
        out[n] = pre[k];
        n += 1;
    }
    let mut d = 1;
    let mut x = i / 10;
    while x > 0 {
        d += 1;
        x /= 10;
    }
    let d = d.max(digits);
    let mut x = i;
    let mut k = d - 1;
    while k >= 0 {
        out[n + k] = ('0' as Word + x % 10) as Tryte;
        x /= 10;
        k -= 1;
    }
    n += d;
    for k in 0..post.len() {
        out[n] = post[k];
        n += 1;
    }
    n
}

pub const LISTED: Word = 16000;

// The names in directory `dir`, each followed by a comma, into `out`:
// how many code points. The Rust's `names`, a Vec of Strings.
pub fn names(inout fs: Fs[MemStore], dir: Word, inout out: [Tryte; LISTED]) -> Word {
    let mut n = 0;
    let mut it = Item::new();
    let mut after: Option[Key] = None;
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    while fs.next_entry(dir, after, inout it).unwrap() {
        let m = it.key.name(inout name);
        for i in 0..m {
            out[n] = name[i];
            n += 1;
        }
        out[n] = ',';
        n += 1;
        after = Some(it.key);
    }
    n
}

// Whether directory `dir`'s names, listed, are `want`.
pub fn names_are(inout fs: Fs[MemStore], dir: Word, want: [Tryte]) -> bool {
    let mut out: [Tryte; LISTED] = [0; LISTED];
    let n = names(inout fs, dir, inout out);
    same(out[0..n], want)
}

// How many names directory `dir` lists.
pub fn count_names(inout fs: Fs[MemStore], dir: Word) -> Word {
    let mut it = Item::new();
    let mut after: Option[Key] = None;
    let mut n = 0;
    while fs.next_entry(dir, after, inout it).unwrap() {
        n += 1;
        after = Some(it.key);
    }
    n
}

// Write `n` trytes `t` into file block `fb` of inode `ino` from its first
// tryte, the rest of the block kept, as the host tool writes a file: a
// whole block when they fill it. The disk block it went to. The Rust's
// data_tests `put`, which takes the trytes as a slice (`&[]` is n = 0).
pub fn put(inout fs: Fs[MemStore], ino: Word, fb: Word, t: Tryte, n: Word) -> Result[Word, Word] {
    let w = fs.write_begin(ino, fb, n == PAGE)?;
    fs.store.fill_trytes(w.slot, 0, n, t);
    fs.write_end(w)
}

pub const EXTENTS: Word = 64;

pub fn no_extent() -> Extent {
    Extent { start: 0, len: 0, birth: 0, sums: [0; EXT_MAX] }
}

// Inode `ino`'s extents in file order: each one's first file block and
// the extent, into `firsts` and `es`: how many.
pub fn extents(inout fs: Fs[MemStore], ino: Word, inout firsts: [Word; EXTENTS], inout es: [Extent; EXTENTS]) -> Word {
    let mut n = 0;
    let mut it = Item::new();
    let mut k = Key::extent(ino, -1);
    while fs.seek(k, true, inout it).unwrap() && it.key.ino() == ino && it.key.kind() == K_EXTENT {
        let e = Extent::from_value(it.value()).expect("a sound extent");
        firsts[n] = e.first(it.key.w[2]);
        es[n] = e;
        n += 1;
        k = it.key;
    }
    n
}

// How many extents inode `ino` has.
pub fn count_extents(inout fs: Fs[MemStore], ino: Word) -> Word {
    let mut firsts = [0; EXTENTS];
    let mut es = [no_extent(); EXTENTS];
    extents(inout fs, ino, inout firsts, inout es)
}

pub fn set_size(inout fs: Fs[MemStore], ino: Word, size: Word) {
    let mut node = fs.iget(ino).unwrap();
    node.size = size;
    fs.iput(node).unwrap();
}

// The longest value size_value makes, in words.
pub const VALUE_WORDS: Word = 819;

// Inode `ino`'s inline value as its leaf holds it, every word (past an
// Item's VALUE_MAX), into `out`: how many words, or -1 if it has none.
// The Rust's reads it from check::records.
pub fn inline_of(inout fs: Fs[MemStore], ino: Word, inout out: [Word; VALUE_WORDS]) -> Word {
    match fs.find_value(Key::inline(ino)).unwrap() {
        None => -1,
        Some((b, at, n)) => {
            let s = fs.node(b).unwrap();
            for i in 0..n {
                out[i] = fs.store.word(s, at + i);
            }
            n
        }
    }
}

// Give inode `ino` the inline value `words`, written through the leaf
// size_value names, as its callers write.
pub fn set_inline(inout fs: Fs[MemStore], ino: Word, words: [Word]) {
    let (b, at) = fs.size_value(Key::inline(ino), words.len()).unwrap();
    let s = fs.node(b).unwrap();
    for i in 0..words.len() {
        fs.store.set_word(s, at + i, words[i]);
    }
}

// A ternary generator, as bits.tst's tests have it: an LCG modulo 3^27,
// the word's own wrap, its draws from its high trits.
pub struct Rand {
    pub seed: Word,
}

impl Rand {
    pub fn below(inout self, n: Word) -> Word {
        self.seed = self.seed.wrapping_mul(1779394342801).wrapping_add(1000000007);
        let r = (self.seed >> 9) % n;
        if r < 0 { r + n } else { r }
    }
}

// The words of an inline value of INLINE_MAX trytes.
pub const INLINE_WORDS: Word = (INLINE_MAX + 2) / 3;

// Keys and probes, as fixed arrays: the Rust's Vecs of Vecs.
pub const KEYS: Word = 1200;
pub const PROBES: Word = 6100;

// Every key in the tree, in order, from a walk that searches nothing,
// into `out`: how many. The Rust's reads them from check::records and
// sorts them; the walk gives them in the tree's order, which is checked
// here to rise, so no sort is needed.
pub fn all_keys(inout fs: Fs[MemStore], inout out: [Key; KEYS]) -> Word {
    let mut n = 0;
    let root = fs.root;
    walk_keys(inout fs, root, inout out, inout n);
    for i in 1..n {
        assert(cmp(out[i - 1].words(), out[i].words()) == Trit::Neg);
    }
    n
}

pub fn walk_keys(inout fs: Fs[MemStore], b: Word, inout out: [Key; KEYS], inout n: Word) {
    let s = fs.node(b).unwrap();
    let leaf = node::level(fs.store, s) == 0;
    let mut pos = node::ITEMS;
    loop {
        let s = fs.node(b).unwrap(); // the walk below may have moved it
        if pos >= node::end(fs.store, s) {
            return;
        }
        let next = pos + node::size(fs.store, s, pos);
        if leaf {
            out[n] = node::key(fs.store, s, pos);
            n += 1;
        } else {
            let c = node::value(fs.store, s, pos, CH_BLOCK);
            walk_keys(inout fs, c, inout out, inout n);
        }
        pos = next;
    }
}

// A key of the words `w`.
pub fn key_of(w: [Word]) -> Key {
    let mut k = Key::empty();
    for i in 0..w.len() {
        k.w[i] = w[i];
    }
    k.len = w.len();
    k
}

pub const WORD_MAX: Word = 3812798742493;

// Keys before, at and after each of `keys`: itself, its last word one
// less and one more, it with a word more, its first word alone, and keys
// before and after them all. Into `out`: how many.
pub fn around(keys: [Key], inout out: [Key; PROBES]) -> Word {
    let mut n = 0;
    out[n] = Key::empty();
    n += 1;
    let none = [-1];
    out[n] = key_of(none[..]);
    n += 1;
    let most = [WORD_MAX];
    out[n] = key_of(most[..]);
    n += 1;
    for i in 0..keys.len() {
        let k = keys[i];
        let last = k.len - 1;
        for d in -1..2 {
            let mut w = k;
            w.w[last] = w.w[last].wrapping_add(d);
            out[n] = w;
            n += 1;
        }
        let mut longer = k;
        longer.w[longer.len] = 0;
        longer.len += 1;
        out[n] = longer;
        n += 1;
        let first = [k.w[0]];
        out[n] = key_of(first[..]);
        n += 1;
    }
    n
}

// Files `file{from}` on in the root, every seventh with blocks 0 and 3
// and a hole between: inode, entry and extent keys side by side.
pub fn files_with_extents(inout fs: Fs[MemStore], start: Word, n: Word) {
    let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
    for i in start..start + n {
        let m = numbered(inout name, "file", i, 3, "");
        let ino = fs.create(ROOT_INO, name[0..m], T_FILE, MODE_FILE).unwrap().ino;
        if i % 7 == 0 {
            put(inout fs, ino, 0, 1, PAGE).unwrap();
            put(inout fs, ino, 3, 2, PAGE).unwrap();
            set_size(inout fs, ino, 4 * PAGE);
        }
    }
}
