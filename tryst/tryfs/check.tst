// crates/tryfs/src/check.rs: the checker (fsck), what a filesystem's
// tree and records must be, checked from a mounted one. Mounting has
// already checked each node's sum and level, that each is the node its
// parent records, and that no block is used twice; this checks the
// children's sums again, and the root's against the root table, since
// the disk may have lost a write since, and after a mount that failed it
// is the only walk that says which node is wrong. Then the keys' order
// and the records' meaning: entries name inodes that are there, links
// and sizes add up, extents stay within their files and the disk and do
// not overlap, inline data belongs to a file with no extents and is as
// long as its size says, every inode is reachable from the root, and the
// superblock's inode count and next inode number agree with the tree.
// It says first what mounting found wrong with either superblock. File
// data is not read.
//
// What differs from the Rust:
// - The Rust collects every leaf item into a Vec, and then its inodes,
//   entries, extents and inline values into sorted Vecs that the checks
//   after the walk search. The walk here sorts each item into its Vec as
//   it goes (`Tables`), so the findings of one item's own (a name packed
//   wrongly, an extent's birth or shape, a kind that makes no sense) are
//   its, not `check`'s; `check` puts them where the Rust does, after the
//   superblocks' and only if the walk ended.
// - The Rust counts entries by searching a sorted list of the inodes
//   they name; here each inode's row counts them as the entries are
//   checked. The counts are the same.
// - A finding's message is written as code points into a `Text`
//   (`describe`), where the Rust writes UTF-8 bytes through a closure:
//   the same characters. A name is written as the Rust's `{:?}` writes a
//   String; which characters it writes as `\u{...}` is Rust's Unicode
//   tables, in escape.tst (tools/escape-tst.rs).

use layout::N_SUM;
use layout::N_SEQ;
use layout::CH_BLOCK;
use layout::CH_SUM;
use layout::CHILD_WORDS;
use layout::FS_SUPERS;
use layout::K_INODE;
use layout::K_DIRENT;
use layout::K_EXTENT;
use layout::K_INLINE;
use layout::INODE_WORDS;
use layout::DIRENT_WORDS;
use layout::DE_INO;
use layout::DE_TYPE;
use layout::ROOT_INO;
use layout::T_FILE;
use layout::T_DIR;
use layout::MODE_MAX;
use layout::INLINE_MAX;
use layout::PAGE;
use escape::ESCAPED;
use escape::RUNS;
use extent::Extent;
use extent::extent_ok;
use fs::Fs;
use fs::Inode;
use fs::Super;
use fs::SUPERS;
use key::Key;
use key::NAME_LEN;
use key::cmp;
use node;
use ops::name_ok;
use store::Store;
use tree::VALUE_MAX;

// Code points of the longest message: a name of NAME_LEN code points,
// each written as `\u{....}`, and the words around it.
pub const TEXT_MAX: Word = 729;
// A carriage return, which Tryst writes with no escape of its own.
const CR: Tryte = 13;

// A name a finding carries: the Rust's Vec<Tryte>.
#[derive(Copy, Clone, Eq)]
pub struct Name {
    pub len: Word,
    pub t: [Tryte; NAME_LEN],
}

impl Name {
    pub fn of(s: [Tryte]) -> Name {
        let mut n = Name { len: s.len(), t: [0; NAME_LEN] };
        for i in 0..s.len() {
            n.t[i] = s[i];
        }
        n
    }

    pub fn text(self) -> [Tryte] from self {
        self.t[0..self.len]
    }
}

// What the checker found wrong, one variant a message. `describe` writes
// the message: numbers as decimals, names as Rust's `{:?}` writes a
// string, which is what the checker said before it was free of
// `format!`.
#[derive(Copy, Clone, Eq)]
pub enum CheckError {
    Unreadable { node: Word, error: Word },
    RootSum { node: Word },
    NoChildren { node: Word },
    KeysOutOfOrder { node: Word },
    KeyBelowParent { node: Word },
    KeyPastParent { node: Word },
    NotAChild { node: Word },
    ChildSum { node: Word, child: Word },
    SuperMissing { block: Word },
    SuperDamaged { block: Word },
    SuperTreeDamaged { block: Word, seq: Word },
    MayNotBoot,
    SupersUnusable,
    MountRefused,
    NamePacking { dir: Word },
    ExtentBirth { ino: Word, birth: Word, seq: Word },
    ExtentShape { ino: Word },
    BadKind { ino: Word, kind: Word },
    NeverHandedOut { ino: Word },
    BadType { ino: Word, typ: Word },
    BadMode { ino: Word, mode: Word },
    SizeLinks { ino: Word, size: Word, links: Word },
    BadNanos { ino: Word, nanos: Word },
    InodeCount { counted: Word, held: Word },
    BadRoot,
    EntryOutsideDir { dir: Word, name: Name },
    BadName { dir: Word, name: Name },
    NamesMissing { dir: Word, name: Name, ino: Word },
    WrongType { dir: Word, name: Name },
    WrongParent { ino: Word, parent: Word, dir: Word },
    DirNamed { ino: Word, named: Word },
    RootNamed,
    DirLinks { ino: Word, links: Word, want: Word },
    DirSize { ino: Word, size: Word, want: Word },
    DirBlocks { ino: Word },
    FileLinks { ino: Word, links: Word, named: Word },
    Unreachable { ino: Word },
    InlineOrphan { ino: Word },
    DirInline { ino: Word },
    InlinePast { ino: Word, size: Word },
    InlineWords { ino: Word, words: Word, size: Word, want: Word },
    InlineAndExtents { ino: Word },
    ExtentOrphan { ino: Word },
    ExtentsOverlap { ino: Word },
    PastSize { ino: Word },
}

// A message, as code points: what `describe` writes into.
pub struct Text {
    pub n: Word,
    pub t: [Tryte; TEXT_MAX],
}

impl Text {
    pub fn new() -> Text {
        Text { n: 0, t: [0; TEXT_MAX] }
    }

    pub fn text(self) -> [Tryte] from self {
        self.t[0..self.n]
    }

    // One code point.
    pub fn c(inout self, c: Tryte) {
        if self.n == TEXT_MAX {
            panic("tryfs: a message past TEXT_MAX code points");
        }
        self.t[self.n] = c;
        self.n += 1;
    }

    // Text.
    pub fn s(inout self, s: [Tryte]) {
        for i in 0..s.len() {
            self.c(s[i]);
        }
    }

    // A number in decimal, as Rust writes an integer.
    pub fn num(inout self, x: Word) {
        if x < 0 {
            self.c('-');
        }
        let mut digits: [Tryte; 15] = [0; 15];
        let mut n = 0;
        let mut v = x.abs();
        loop {
            digits[n] = ('0' as Word + v % 10) as Tryte;
            n += 1;
            v /= 10;
            if v == 0 {
                break;
            }
        }
        while n > 0 {
            n -= 1;
            self.c(digits[n]);
        }
    }

    // A code point as `\u{...}`: its hexadecimal digits, lower case, no
    // leading zeros.
    fn unicode(inout self, c: Word) {
        self.s("\\u{");
        let mut digits: [Tryte; 4] = [0; 4];
        let mut n = 0;
        let mut v = c;
        loop {
            let d = v % 16;
            digits[n] = if d < 10 { ('0' as Word + d) as Tryte } else { ('a' as Word + d - 10) as Tryte };
            n += 1;
            v /= 16;
            if v == 0 {
                break;
            }
        }
        while n > 0 {
            n -= 1;
            self.c(digits[n]);
        }
        self.c('}');
    }

    // A name as `{:?}` writes the String it was shown as: quoted, each
    // char escaped as char::escape_debug escapes it, but for the single
    // quote, which a string's Debug leaves alone. A tryte that is no char
    // (a negative one) is left out, as the String it was shown from was.
    pub fn name(inout self, name: [Tryte]) {
        self.c('"');
        for i in 0..name.len() {
            let c = name[i];
            if c < 0 {
                continue;
            }
            if c == '\'' {
                self.c('\'');
            } else if c == '\0' {
                self.s("\\0");
            } else if c == '\t' {
                self.s("\\t");
            } else if c == CR {
                self.s("\\r");
            } else if c == '\n' {
                self.s("\\n");
            } else if c == '\\' {
                self.s("\\\\");
            } else if c == '"' {
                self.s("\\\"");
            } else if escaped(c as Word) {
                self.unicode(c as Word);
            } else {
                self.c(c);
            }
        }
        self.c('"');
    }
}

// Whether `{:?}` writes code point `c` as `\u{...}`: a search of
// escape.tst's runs.
fn escaped(c: Word) -> bool {
    let mut lo = 0;
    let mut hi = RUNS;
    while lo < hi {
        let mid = (lo + hi) / 2;
        if ESCAPED[2 * mid + 1] < c {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    lo < RUNS && ESCAPED[2 * lo] <= c
}

impl CheckError {
    // The message, without a newline.
    pub fn describe(self, inout out: Text) {
        match self {
            CheckError::Unreadable { node: b, error: e } => {
                out.s("node ");
                out.num(b);
                out.s(": unreadable (");
                out.num(e);
                out.s(")");
            }
            CheckError::RootSum { node: b } => {
                out.s("the root, node ");
                out.num(b);
                out.s(": its sum is not the one the root table records");
            }
            CheckError::NoChildren { node: b } => {
                out.s("node ");
                out.num(b);
                out.s(": an inner node with no children");
            }
            CheckError::KeysOutOfOrder { node: b } => {
                out.s("node ");
                out.num(b);
                out.s(": keys out of order");
            }
            CheckError::KeyBelowParent { node: b } => {
                out.s("node ");
                out.num(b);
                out.s(": a key below its parent's");
            }
            CheckError::KeyPastParent { node: b } => {
                out.s("node ");
                out.num(b);
                out.s(": a key past its parent's next");
            }
            CheckError::NotAChild { node: b } => {
                out.s("node ");
                out.num(b);
                out.s(": a child that is not a block and a sum");
            }
            CheckError::ChildSum { node: b, child: c } => {
                out.s("node ");
                out.num(b);
                out.s(": child ");
                out.num(c);
                out.s("'s sum is not the one it records");
            }
            CheckError::SuperMissing { block: b } => {
                out.s("superblock ");
                out.num(b);
                out.s(": none of this version");
            }
            CheckError::SuperDamaged { block: b } => {
                out.s("superblock ");
                out.num(b);
                out.s(": damaged (its sum or its fields are wrong)");
            }
            CheckError::SuperTreeDamaged { block: b, seq: q } => {
                out.s("superblock ");
                out.num(b);
                out.s(": commit ");
                out.num(q);
                out.s("'s tree is damaged");
            }
            CheckError::MayNotBoot => out.s("the disk may not boot until the next commit rewrites block 0"),
            CheckError::SupersUnusable => out.s("both superblocks are unusable (their sums or their fields are wrong)"),
            CheckError::MountRefused => out.s(
                "a block is used twice, or a node is at the wrong level, or an item is too long, or an extent makes no sense, is born after its leaf or reaches outside the disk",
            ),
            CheckError::NamePacking { dir: d } => {
                out.s("directory ");
                out.num(d);
                out.s(": an entry's name is not packed as names are");
            }
            CheckError::ExtentBirth { ino: i, birth: b, seq: q } => {
                out.s("file ");
                out.num(i);
                out.s(": an extent born at commit ");
                out.num(b);
                out.s(", not one up to its leaf's ");
                out.num(q);
                out.s(", or with blocks outside the disk");
            }
            CheckError::ExtentShape { ino: i } => {
                out.s("file ");
                out.num(i);
                out.s(": an extent whose length and sums do not fit");
            }
            CheckError::BadKind { ino: i, kind: k } => {
                out.s("inode ");
                out.num(i);
                out.s(": a record of kind ");
                out.num(k);
                out.s(" that makes no sense");
            }
            CheckError::NeverHandedOut { ino: i } => {
                out.s("inode ");
                out.num(i);
                out.s(": a number never handed out");
            }
            CheckError::BadType { ino: i, typ: t } => {
                out.s("inode ");
                out.num(i);
                out.s(": type ");
                out.num(t);
            }
            CheckError::BadMode { ino: i, mode: m } => {
                out.s("inode ");
                out.num(i);
                out.s(": permissions ");
                out.num(m);
            }
            CheckError::SizeLinks { ino: i, size: z, links: l } => {
                out.s("inode ");
                out.num(i);
                out.s(": size ");
                out.num(z);
                out.s(" and ");
                out.num(l);
                out.s(" links");
            }
            CheckError::BadNanos { ino: i, nanos: n } => {
                out.s("inode ");
                out.num(i);
                out.s(": a time of ");
                out.num(n);
                out.s(" nanoseconds");
            }
            CheckError::InodeCount { counted: c, held: h } => {
                out.s("the superblock counts ");
                out.num(c);
                out.s(" inodes, the tree holds ");
                out.num(h);
            }
            CheckError::BadRoot => out.s("the root is not a directory that is its own parent"),
            CheckError::EntryOutsideDir { dir: d, name: n } => {
                out.s("an entry ");
                out.name(n.text());
                out.s(" in ");
                out.num(d);
                out.s(", which is no directory");
            }
            CheckError::BadName { dir: d, name: n } => {
                out.s("directory ");
                out.num(d);
                out.s(": an entry named ");
                out.name(n.text());
            }
            CheckError::NamesMissing { dir: d, name: n, ino: i } => {
                out.s("directory ");
                out.num(d);
                out.s(": ");
                out.name(n.text());
                out.s(" names inode ");
                out.num(i);
                out.s(", which is not there");
            }
            CheckError::WrongType { dir: d, name: n } => {
                out.s("directory ");
                out.num(d);
                out.s(": ");
                out.name(n.text());
                out.s(" has the wrong type");
            }
            CheckError::WrongParent { ino: i, parent: p, dir: d } => {
                out.s("directory ");
                out.num(i);
                out.s(": its parent is ");
                out.num(p);
                out.s(", but ");
                out.num(d);
                out.s(" lists it");
            }
            CheckError::DirNamed { ino: i, named: n } => {
                out.s("directory ");
                out.num(i);
                out.s(": named ");
                out.num(n);
                out.s(" times");
            }
            CheckError::RootNamed => out.s("the root has a name"),
            CheckError::DirLinks { ino: i, links: l, want: w } => {
                out.s("directory ");
                out.num(i);
                out.s(": ");
                out.num(l);
                out.s(" links, should be ");
                out.num(w);
            }
            CheckError::DirSize { ino: i, size: z, want: w } => {
                out.s("directory ");
                out.num(i);
                out.s(": size ");
                out.num(z);
                out.s(", should be ");
                out.num(w);
            }
            CheckError::DirBlocks { ino: i } => {
                out.s("directory ");
                out.num(i);
                out.s(": has data blocks");
            }
            CheckError::FileLinks { ino: i, links: l, named: n } => {
                out.s("file ");
                out.num(i);
                out.s(": ");
                out.num(l);
                out.s(" links, named ");
                out.num(n);
                out.s(" times");
            }
            CheckError::Unreachable { ino: i } => {
                out.s("inode ");
                out.num(i);
                out.s(": not reachable from the root");
            }
            CheckError::InlineOrphan { ino: i } => {
                out.s("inline data of inode ");
                out.num(i);
                out.s(", which is not there");
            }
            CheckError::DirInline { ino: i } => {
                out.s("directory ");
                out.num(i);
                out.s(": has inline data");
            }
            CheckError::InlinePast { ino: i, size: z } => {
                out.s("file ");
                out.num(i);
                out.s(": inline, but its size ");
                out.num(z);
                out.s(" is past ");
                out.num(INLINE_MAX);
            }
            CheckError::InlineWords { ino: i, words: n, size: z, want: w } => {
                out.s("file ");
                out.num(i);
                out.s(": ");
                out.num(n);
                out.s(" words inline for size ");
                out.num(z);
                out.s(", should be ");
                out.num(w);
            }
            CheckError::InlineAndExtents { ino: i } => {
                out.s("file ");
                out.num(i);
                out.s(": both inline data and extents");
            }
            CheckError::ExtentOrphan { ino: i } => {
                out.s("extents of inode ");
                out.num(i);
                out.s(", which is not there");
            }
            CheckError::ExtentsOverlap { ino: i } => {
                out.s("file ");
                out.num(i);
                out.s(": extents overlap");
            }
            CheckError::PastSize { ino: i } => {
                out.s("file ");
                out.num(i);
                out.s(": a block past its size");
            }
        }
    }

    // The message, as a Text of its own.
    pub fn text(self) -> Text {
        let mut t = Text::new();
        self.describe(inout t);
        t
    }
}

// What the walk keeps of an inode's record, and what the checks after it
// count for it.
#[derive(Copy, Clone)]
struct Row {
    ino: Word,
    typ: Word,
    mode: Word,
    size: Word,
    links: Word,
    parent: Word,
    // atime's, mtime's, ctime's and btime's nanoseconds.
    nanos: [Word; 4],
    // Entries naming it; and for a directory, its entries naming a
    // directory, and all its entries.
    named: Word,
    subdirs: Word,
    entries: Word,
    seen: bool,
}

// An entry: its directory, the inode it names and that inode's type, as
// it says, and its name, trytes `start` to `end` of the tables' names.
#[derive(Copy, Clone)]
struct Entry {
    dir: Word,
    ino: Word,
    typ: Word,
    start: Word,
    end: Word,
}

// An inline value: its inode and its words.
#[derive(Copy, Clone)]
struct Inline {
    ino: Word,
    words: Word,
}

// An extent the walk found sound: its inode, the file block it ends
// before, and its blocks.
#[derive(Copy, Clone)]
struct Span {
    ino: Word,
    end: Word,
    len: Word,
}

// What the walk found, each in key order, and so by inode or directory.
pub struct Tables {
    rows: Vec[Row],
    entries: Vec[Entry],
    names: Vec[Tryte],
    inline: Vec[Inline],
    spans: Vec[Span],
    // The items there were, those of no table too.
    pub items: Word,
}

// The first of `n` things in order that is not `below`, or `n`.
fn first[F: Fn(Word) -> bool](n: Word, below: F) -> Word {
    let mut lo = 0;
    let mut hi = n;
    while lo < hi {
        let mid = (lo + hi) / 2;
        if below(mid) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    lo
}

impl Tables {
    // The row of inode `ino`; -1 for none.
    fn row(self, ino: Word) -> Word {
        let i = first(self.rows.len(), fn(i) self.rows[i].ino < ino);
        if i < self.rows.len() && self.rows[i].ino == ino { i } else { -1 }
    }

    // Whether inode `ino` has a sound extent.
    fn has_extents(self, ino: Word) -> bool {
        let i = first(self.spans.len(), fn(i) self.spans[i].ino < ino);
        i < self.spans.len() && self.spans[i].ino == ino
    }

    // The first entry of directory `dir`, or where it would be.
    fn first_entry(self, dir: Word) -> Word {
        first(self.entries.len(), fn(i) self.entries[i].dir < dir)
    }

    fn name(self, e: Entry) -> Name { Name::of(self.names[e.start..e.end]) }
}

// Every leaf item in key order, checking the tree's shape on the way:
// keys rise within each node and stay within what their parent says,
// each child is of the sum its parent records, and the root of the sum
// the root table records. A root the table does not name yet (a call's
// own, before its commit) has no recorded sum to compare. What is wrong
// with an item on its own goes into `found`.
pub fn records[S: Store](inout fs: Fs[S], inout found: Vec[CheckError]) -> Result[Tables, CheckError] {
    let mut t = Tables {
        rows: Vec::new(),
        entries: Vec::new(),
        names: Vec::new(),
        inline: Vec::new(),
        spans: Vec::new(),
        items: 0,
    };
    let root = fs.root;
    if fs.root == fs.live.root {
        let s = match fs.node(root) {
            Ok(s) => s,
            Err(e) => return Err(CheckError::Unreadable { node: root, error: e }),
        };
        if fs.store.word(s, N_SUM) != fs.live.sum {
            return Err(CheckError::RootSum { node: root });
        }
    }
    collect(inout fs, root, None, None, inout found, inout t)?;
    Ok(t)
}

fn collect[S: Store](
    inout fs: Fs[S],
    b: Word,
    lo: Option[Key],
    hi: Option[Key],
    inout found: Vec[CheckError],
    inout t: Tables,
) -> Result[(), CheckError] {
    let s = match fs.node(b) {
        Ok(s) => s,
        Err(e) => return Err(CheckError::Unreadable { node: b, error: e }),
    };
    let level = node::level(fs.store, s);
    let n = node::count(fs.store, s);
    if level > 0 && n == 0 {
        return Err(CheckError::NoChildren { node: b });
    }
    // An inner node's first key bounds nothing: its child covers every key
    // below the second's. It may be past the second, or the parent's next:
    // the key of a child whose left neighbour went, with lesser keys put in
    // under it since. The Rust takes that for damage.
    let bounds = if level > 0 { 1 } else { 0 };
    // The keys' order first, as the Rust reads the node's items before it
    // looks at any.
    let mut pos = node::ITEMS;
    let mut prev = Key::empty();
    for i in 0..n {
        let k = node::key(fs.store, s, pos);
        if i > bounds && cmp(prev.words(), k.words()) != Trit::Neg {
            return Err(CheckError::KeysOutOfOrder { node: b });
        }
        prev = k;
        pos += node::size(fs.store, s, pos);
    }
    let mut pos = node::ITEMS;
    for i in 0..n {
        let s = match fs.node(b) {
            Ok(s) => s, // the walk below may have moved it
            Err(e) => return Err(CheckError::Unreadable { node: b, error: e }),
        };
        let k = node::key(fs.store, s, pos);
        let next = pos + node::size(fs.store, s, pos);
        if i >= bounds {
            if let Some(lo) = lo {
                if cmp(k.words(), lo.words()) == Trit::Neg {
                    return Err(CheckError::KeyBelowParent { node: b });
                }
            }
            if let Some(hi) = hi {
                if cmp(k.words(), hi.words()) != Trit::Neg {
                    return Err(CheckError::KeyPastParent { node: b });
                }
            }
        }
        if level == 0 {
            let seq = if fs.is_fresh(b) { fs.this_commit() } else { fs.store.word(s, N_SEQ) };
            keep(fs, s, pos, k, seq, inout found, inout t);
            t.items += 1;
        } else {
            if node::vlen(fs.store, s, pos) != CHILD_WORDS {
                return Err(CheckError::NotAChild { node: b });
            }
            let c = node::value(fs.store, s, pos, CH_BLOCK);
            let sum = node::value(fs.store, s, pos, CH_SUM);
            // The next key, the child's bound above, or the parent's.
            let above = if i + 1 < n { Some(node::key(fs.store, s, next)) } else { hi };
            let cs = match fs.node(c) {
                Ok(cs) => cs,
                Err(e) => return Err(CheckError::Unreadable { node: c, error: e }),
            };
            if fs.store.word(cs, N_SUM) != sum {
                return Err(CheckError::ChildSum { node: b, child: c });
            }
            if node::level(fs.store, cs) != level - 1 {
                // The mount's own words for it. And so this walk ends,
                // though a node be its own child.
                return Err(CheckError::MountRefused);
            }
            let below = if i > 0 { Some(k) } else { lo };
            collect(inout fs, c, below, above, inout found, inout t)?;
        }
        pos = next;
    }
    Ok(())
}

// Sort the item at `pos`, key `k`, of the leaf in slot `s`, of commit
// `seq`, into the tables, or say what is wrong with it.
fn keep[S: Store](fs: Fs[S], s: Word, pos: Word, k: Key, seq: Word, inout found: Vec[CheckError], inout t: Tables) {
    let ino = k.ino();
    let kind = k.kind();
    let vlen = node::vlen(fs.store, s, pos);
    // The value, when it is no longer than an Item's: every value the
    // checks read whole is.
    let mut v: [Word; VALUE_MAX] = [0; VALUE_MAX];
    let short = vlen <= VALUE_MAX;
    if short {
        for i in 0..vlen {
            v[i] = node::value(fs.store, s, pos, i);
        }
    }
    if kind == K_INODE && k.len == 2 && vlen == INODE_WORDS {
        let inode = Inode::from_words(ino, v[0..vlen]);
        t.rows.push(Row {
            ino: ino,
            typ: inode.typ,
            mode: inode.mode,
            size: inode.size,
            links: inode.links,
            parent: inode.parent,
            nanos: [inode.atime.nanos, inode.mtime.nanos, inode.ctime.nanos, inode.btime.nanos],
            named: 0,
            subdirs: 0,
            entries: 0,
            seen: false,
        });
    } else if kind == K_DIRENT && k.len >= 2 && vlen == DIRENT_WORDS {
        let mut name: [Tryte; NAME_LEN] = [0; NAME_LEN];
        let n = k.name(inout name);
        if Key::dirent(ino, name[0..n]) != k {
            found.push(CheckError::NamePacking { dir: ino });
        }
        let start = t.names.len();
        t.names.append(name[0..n]);
        t.entries.push(Entry { dir: ino, ino: v[DE_INO], typ: v[DE_TYPE], start: start, end: start + n });
    } else if kind == K_EXTENT && k.len == 3 {
        // A value longer than an Item's is no extent's: Extent::from_value
        // refuses it for its length.
        let e = if short { Extent::from_value(v[0..vlen]) } else { None };
        match e {
            Some(e) => {
                if extent_ok(e.head(), seq, FS_SUPERS, fs.blocks - 1) {
                    t.spans.push(Span { ino: ino, end: k.w[2], len: e.len });
                } else {
                    found.push(CheckError::ExtentBirth { ino: ino, birth: e.birth, seq: seq });
                }
            }
            None => found.push(CheckError::ExtentShape { ino: ino }),
        }
    } else if kind == K_INLINE && k.len == 2 {
        t.inline.push(Inline { ino: ino, words: vlen });
    } else {
        found.push(CheckError::BadKind { ino: ino, kind: kind });
    }
}

// What is wrong with the superblocks, as mounting found them: one the
// filesystem did not mount from, and that the next commit writes over.
pub fn supers[S: Store](fs: Fs[S]) -> Vec[CheckError] {
    let mut bad: Vec[CheckError] = Vec::new();
    for b in 0..SUPERS {
        match fs.supers[b] {
            Super::Missing => bad.push(CheckError::SuperMissing { block: b }),
            Super::Damaged => bad.push(CheckError::SuperDamaged { block: b }),
            Super::TreeDamaged(seq) => bad.push(CheckError::SuperTreeDamaged { block: b, seq: seq }),
            Super::Good(_) => {}
            Super::Newer => {}
        }
    }
    // The boot ROM reads block 0's record alone. A sound block 0 whose
    // tree is damaged still boots: its record and the kernel's blocks are
    // whole. One that is damaged or missing may have lost the record.
    let lost = match fs.supers[0] {
        Super::Damaged => true,
        Super::Missing => true,
        _ => false,
    };
    if lost && fs.boot.is_some() {
        bad.push(CheckError::MayNotBoot);
    }
    bad
}

// What a mount that failed with E_IO means, as well as the checker can
// say: neither superblock was usable, or the tree of the newest sound one
// was damaged, and the checker's walk says where if it was a node.
// Unusable, not damaged: one may be missing and the other damaged.
pub fn why_not_mounted[S: Store](inout fs: Fs[S]) -> CheckError {
    // A failed mount leaves every sound superblock Good or TreeDamaged.
    let mut sound = false;
    for b in 0..SUPERS {
        match fs.supers[b] {
            Super::Good(_) => sound = true,
            Super::TreeDamaged(_) => sound = true,
            _ => {}
        }
    }
    if !sound {
        return CheckError::SupersUnusable;
    }
    let mut ignored: Vec[CheckError] = Vec::new();
    match records(inout fs, inout ignored) {
        Err(e) => e,
        Ok(_) => CheckError::MountRefused,
    }
}

// Check the whole filesystem, as mounted or committed (a call's new
// nodes have their sums filled in only at the commit): what is wrong,
// nothing if nothing is.
//
// The inodes, extents and inline data come from `records` in key order,
// which is inode order, so the tables are sorted and searched; every
// report walks them in that order, as the Rust's do.
pub fn check[S: Store](inout fs: Fs[S]) -> Vec[CheckError] {
    let mut bad = supers(fs);
    let before = bad.len();
    let mut t = match records(inout fs, inout bad) {
        Ok(t) => t,
        Err(e) => {
            // The Rust sorts the items only once the walk has ended.
            bad.truncate(before);
            bad.push(e);
            return bad;
        }
    };
    inodes(fs, t, inout bad);
    entries(inout t, inout bad);
    links(t, inout bad);
    reachable(inout t, inout bad);
    inline(t, inout bad);
    extents(t, inout bad);
    bad
}

// Inodes, each on its own, then their count and the root.
fn inodes[S: Store](fs: Fs[S], t: Tables, inout bad: Vec[CheckError]) {
    for r in 0..t.rows.len() {
        let row = t.rows[r];
        let ino = row.ino;
        if ino < ROOT_INO || ino >= fs.next_ino {
            bad.push(CheckError::NeverHandedOut { ino: ino });
        }
        if row.typ != T_FILE && row.typ != T_DIR {
            bad.push(CheckError::BadType { ino: ino, typ: row.typ });
        }
        if row.mode < 0 || row.mode > MODE_MAX {
            bad.push(CheckError::BadMode { ino: ino, mode: row.mode });
        }
        if row.size < 0 || row.links < 1 {
            bad.push(CheckError::SizeLinks { ino: ino, size: row.size, links: row.links });
        }
        for k in 0..4 {
            let nanos = row.nanos[k];
            if nanos < 0 || nanos >= 1000000000 {
                bad.push(CheckError::BadNanos { ino: ino, nanos: nanos });
            }
        }
    }
    if fs.inodes != t.rows.len() {
        bad.push(CheckError::InodeCount { counted: fs.inodes, held: t.rows.len() });
    }
    let root = t.row(ROOT_INO);
    if root < 0 || t.rows[root].typ != T_DIR || t.rows[root].parent != ROOT_INO {
        bad.push(CheckError::BadRoot);
    }
}

// Entries, in key order and so by directory; each counted for the inode
// it names, and for its directory.
fn entries(inout t: Tables, inout bad: Vec[CheckError]) {
    for i in 0..t.entries.len() {
        let e = t.entries[i];
        let d = t.row(e.dir);
        if d >= 0 {
            t.rows[d].entries += 1;
        }
        if d < 0 || t.rows[d].typ != T_DIR {
            bad.push(CheckError::EntryOutsideDir { dir: e.dir, name: t.name(e) });
        }
        if name_ok(t.names[e.start..e.end]).is_err() {
            bad.push(CheckError::BadName { dir: e.dir, name: t.name(e) });
        }
        let r = t.row(e.ino);
        if r < 0 {
            bad.push(CheckError::NamesMissing { dir: e.dir, name: t.name(e), ino: e.ino });
        } else if t.rows[r].typ != e.typ {
            bad.push(CheckError::WrongType { dir: e.dir, name: t.name(e) });
        } else if t.rows[r].typ == T_DIR {
            if d >= 0 {
                t.rows[d].subdirs += 1;
            }
            if t.rows[r].parent != e.dir {
                bad.push(CheckError::WrongParent { ino: e.ino, parent: t.rows[r].parent, dir: e.dir });
            }
        }
        if r >= 0 {
            t.rows[r].named += 1;
        }
    }
}

// Each inode's links and size against the entries counted for it.
fn links(t: Tables, inout bad: Vec[CheckError]) {
    for r in 0..t.rows.len() {
        let row = t.rows[r];
        let ino = row.ino;
        let named = row.named;
        if row.typ == T_DIR {
            if ino != ROOT_INO && named != 1 {
                bad.push(CheckError::DirNamed { ino: ino, named: named });
            }
            if ino == ROOT_INO && named != 0 {
                bad.push(CheckError::RootNamed);
            }
            let want = 2 + row.subdirs;
            if row.links != want {
                bad.push(CheckError::DirLinks { ino: ino, links: row.links, want: want });
            }
            let want = 2 + row.entries;
            if row.size != want {
                bad.push(CheckError::DirSize { ino: ino, size: row.size, want: want });
            }
            if t.has_extents(ino) {
                bad.push(CheckError::DirBlocks { ino: ino });
            }
        } else if row.links != named {
            bad.push(CheckError::FileLinks { ino: ino, links: row.links, named: named });
        }
    }
}

// Reachable from the root, going down.
fn reachable(inout t: Tables, inout bad: Vec[CheckError]) {
    let root = t.row(ROOT_INO);
    if root >= 0 {
        t.rows[root].seen = true;
    }
    let mut todo = Vec::of([ROOT_INO][..]);
    while let Some(dir) = todo.pop() {
        let mut i = t.first_entry(dir);
        while i < t.entries.len() && t.entries[i].dir == dir {
            let r = t.row(t.entries[i].ino);
            if r >= 0 && !t.rows[r].seen {
                t.rows[r].seen = true;
                if t.rows[r].typ == T_DIR {
                    todo.push(t.rows[r].ino);
                }
            }
            i += 1;
        }
    }
    for r in 0..t.rows.len() {
        if !t.rows[r].seen {
            bad.push(CheckError::Unreachable { ino: t.rows[r].ino });
        }
    }
}

// Inline data: a regular file's alone, of ceil(size / 3) words.
fn inline(t: Tables, inout bad: Vec[CheckError]) {
    for i in 0..t.inline.len() {
        let ino = t.inline[i].ino;
        let words = t.inline[i].words;
        let r = t.row(ino);
        if r < 0 {
            bad.push(CheckError::InlineOrphan { ino: ino });
            continue;
        }
        let row = t.rows[r];
        if row.typ == T_DIR {
            bad.push(CheckError::DirInline { ino: ino });
            continue;
        }
        let size = row.size;
        if row.typ != T_FILE {
            continue; // its type is reported already
        }
        if size > INLINE_MAX {
            bad.push(CheckError::InlinePast { ino: ino, size: size });
        } else {
            let want = (size + 2) / 3;
            if words != want {
                bad.push(CheckError::InlineWords { ino: ino, words: words, size: size, want: want });
            }
        }
        if t.has_extents(ino) {
            bad.push(CheckError::InlineAndExtents { ino: ino });
        }
    }
}

// Extents, a file's together.
fn extents(t: Tables, inout bad: Vec[CheckError]) {
    let mut i = 0;
    while i < t.spans.len() {
        let ino = t.spans[i].ino;
        let mut j = i;
        while j < t.spans.len() && t.spans[j].ino == ino {
            j += 1;
        }
        let r = t.row(ino);
        if r < 0 {
            bad.push(CheckError::ExtentOrphan { ino: ino });
            i = j;
            continue;
        }
        let size = t.rows[r].size;
        // ceil(size / PAGE), as an i64 had it: a size within a block of
        // the word's end would overflow the plain sum.
        let blocks = match size.checked_add(PAGE - 1) {
            Some(s) => s / PAGE,
            None => size / PAGE + if size % PAGE > 0 { 1 } else { 0 },
        };
        let mut prev_end = 0;
        for k in i..j {
            let end = t.spans[k].end;
            let len = t.spans[k].len;
            // An end past the word's start, less its length, is below
            // any previous end: as an i64 had it, where the plain
            // difference would wrap.
            let overlap = len < 1 || match end.checked_sub(len) {
                None => true,
                Some(start) => start < prev_end,
            };
            if overlap {
                bad.push(CheckError::ExtentsOverlap { ino: ino });
            }
            if end > blocks {
                bad.push(CheckError::PastSize { ino: ino });
            }
            prev_end = end;
        }
        i = j;
    }
}
