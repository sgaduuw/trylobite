// crates/tryfs/src/check_tests.rs: each checker message, as the checker
// wrote it with `format!` before CheckError. The Rust's oracle is the old
// `format!` strings, copied; here it is the same strings' text, copied
// as literals, with the numbers written in decimal by `Want`, a writer
// of the test's own (checked against literals first), and the names as
// the literals Rust's `{:?}` wrote for them.

use layout::INLINE_MAX;
use check::CheckError;
use check::Name;
use check::Text;
use common::same;

// Numbers to try in every slot: small, zero, negative and a word's ends.
static NUMS: [Word; 5] = [7, 0, -42, 3812798742493, -3812798742493];

// A message as the test expects it: literal text and numbers.
struct Want {
    n: Word,
    t: [Tryte; 400],
}

impl Want {
    fn new() -> Want {
        Want { n: 0, t: [0; 400] }
    }

    fn s(inout self, s: [Tryte]) {
        for i in 0..s.len() {
            self.t[self.n] = s[i];
            self.n += 1;
        }
    }

    // A number in decimal, most significant digit first, by recursion:
    // another way than check.tst's.
    fn d(inout self, x: Word) {
        if x < 0 {
            self.s("-");
            self.d(-x);
            return;
        }
        if x >= 10 {
            self.d(x / 10);
        }
        self.t[self.n] = ('0' as Word + x % 10) as Tryte;
        self.n += 1;
    }

    fn text(self) -> [Tryte] from self {
        self.t[0..self.n]
    }
}

// Whether `e` says exactly `want`.
fn says(e: CheckError, want: Want) -> bool {
    let t = e.text();
    same(t.text(), want.text())
}

#[test]
fn the_tests_decimals_are_rusts() {
    for i in 0..5 {
        let mut w = Want::new();
        w.d(NUMS[i]);
        let mut t = Text::new();
        t.num(NUMS[i]);
        match i {
            0 => assert(same(w.text(), "7") && same(t.text(), "7")),
            1 => assert(same(w.text(), "0") && same(t.text(), "0")),
            2 => assert(same(w.text(), "-42") && same(t.text(), "-42")),
            3 => assert(same(w.text(), "3812798742493") && same(t.text(), "3812798742493")),
            _ => assert(same(w.text(), "-3812798742493") && same(t.text(), "-3812798742493")),
        }
    }
}

#[test]
fn every_message_is_what_format_wrote() {
    for i in 0..5 {
        let a = NUMS[i];
        let b = a / 3 + 1;
        let c = -a / 7;
        let d = a / 11 - 5;
        let mut w = Want::new();
        w.s("node ");
        w.d(a);
        w.s(": unreadable (");
        w.d(b);
        w.s(")");
        assert(says(CheckError::Unreadable { node: a, error: b }, w));
        let mut w = Want::new();
        w.s("the root, node ");
        w.d(a);
        w.s(": its sum is not the one the root table records");
        assert(says(CheckError::RootSum { node: a }, w));
        let mut w = Want::new();
        w.s("node ");
        w.d(a);
        w.s(": an inner node with no children");
        assert(says(CheckError::NoChildren { node: a }, w));
        let mut w = Want::new();
        w.s("node ");
        w.d(a);
        w.s(": keys out of order");
        assert(says(CheckError::KeysOutOfOrder { node: a }, w));
        let mut w = Want::new();
        w.s("node ");
        w.d(a);
        w.s(": a key below its parent's");
        assert(says(CheckError::KeyBelowParent { node: a }, w));
        let mut w = Want::new();
        w.s("node ");
        w.d(a);
        w.s(": a key past its parent's next");
        assert(says(CheckError::KeyPastParent { node: a }, w));
        let mut w = Want::new();
        w.s("node ");
        w.d(a);
        w.s(": a child that is not a block and a sum");
        assert(says(CheckError::NotAChild { node: a }, w));
        let mut w = Want::new();
        w.s("node ");
        w.d(a);
        w.s(": child ");
        w.d(b);
        w.s("'s sum is not the one it records");
        assert(says(CheckError::ChildSum { node: a, child: b }, w));
        let mut w = Want::new();
        w.s("superblock ");
        w.d(a);
        w.s(": none of this version");
        assert(says(CheckError::SuperMissing { block: a }, w));
        let mut w = Want::new();
        w.s("superblock ");
        w.d(a);
        w.s(": damaged (its sum or its fields are wrong)");
        assert(says(CheckError::SuperDamaged { block: a }, w));
        let mut w = Want::new();
        w.s("superblock ");
        w.d(a);
        w.s(": commit ");
        w.d(b);
        w.s("'s tree is damaged");
        assert(says(CheckError::SuperTreeDamaged { block: a, seq: b }, w));
        let mut w = Want::new();
        w.s("the disk may not boot until the next commit rewrites block 0");
        assert(says(CheckError::MayNotBoot, w));
        let mut w = Want::new();
        w.s("both superblocks are unusable (their sums or their fields are wrong)");
        assert(says(CheckError::SupersUnusable, w));
        let mut w = Want::new();
        w.s("a block is used twice, or a node is at the wrong level, or an item is too long, or an extent makes no sense, is born after its leaf or reaches outside the disk");
        assert(says(CheckError::MountRefused, w));
        let mut w = Want::new();
        w.s("directory ");
        w.d(a);
        w.s(": an entry's name is not packed as names are");
        assert(says(CheckError::NamePacking { dir: a }, w));
        let mut w = Want::new();
        w.s("file ");
        w.d(a);
        w.s(": an extent born at commit ");
        w.d(b);
        w.s(", not one up to its leaf's ");
        w.d(c);
        w.s(", or with blocks outside the disk");
        assert(says(CheckError::ExtentBirth { ino: a, birth: b, seq: c }, w));
        let mut w = Want::new();
        w.s("file ");
        w.d(a);
        w.s(": an extent whose length and sums do not fit");
        assert(says(CheckError::ExtentShape { ino: a }, w));
        let mut w = Want::new();
        w.s("inode ");
        w.d(a);
        w.s(": a record of kind ");
        w.d(b);
        w.s(" that makes no sense");
        assert(says(CheckError::BadKind { ino: a, kind: b }, w));
        let mut w = Want::new();
        w.s("inode ");
        w.d(a);
        w.s(": a number never handed out");
        assert(says(CheckError::NeverHandedOut { ino: a }, w));
        let mut w = Want::new();
        w.s("inode ");
        w.d(a);
        w.s(": type ");
        w.d(b);
        assert(says(CheckError::BadType { ino: a, typ: b }, w));
        let mut w = Want::new();
        w.s("inode ");
        w.d(a);
        w.s(": permissions ");
        w.d(b);
        assert(says(CheckError::BadMode { ino: a, mode: b }, w));
        let mut w = Want::new();
        w.s("inode ");
        w.d(a);
        w.s(": size ");
        w.d(b);
        w.s(" and ");
        w.d(c);
        w.s(" links");
        assert(says(CheckError::SizeLinks { ino: a, size: b, links: c }, w));
        let mut w = Want::new();
        w.s("inode ");
        w.d(a);
        w.s(": a time of ");
        w.d(b);
        w.s(" nanoseconds");
        assert(says(CheckError::BadNanos { ino: a, nanos: b }, w));
        let mut w = Want::new();
        w.s("the superblock counts ");
        w.d(a);
        w.s(" inodes, the tree holds ");
        w.d(b);
        assert(says(CheckError::InodeCount { counted: a, held: b }, w));
        let mut w = Want::new();
        w.s("the root is not a directory that is its own parent");
        assert(says(CheckError::BadRoot, w));
        let mut w = Want::new();
        w.s("directory ");
        w.d(a);
        w.s(": its parent is ");
        w.d(b);
        w.s(", but ");
        w.d(c);
        w.s(" lists it");
        assert(says(CheckError::WrongParent { ino: a, parent: b, dir: c }, w));
        let mut w = Want::new();
        w.s("directory ");
        w.d(a);
        w.s(": named ");
        w.d(b);
        w.s(" times");
        assert(says(CheckError::DirNamed { ino: a, named: b }, w));
        let mut w = Want::new();
        w.s("the root has a name");
        assert(says(CheckError::RootNamed, w));
        let mut w = Want::new();
        w.s("directory ");
        w.d(a);
        w.s(": ");
        w.d(b);
        w.s(" links, should be ");
        w.d(c);
        assert(says(CheckError::DirLinks { ino: a, links: b, want: c }, w));
        let mut w = Want::new();
        w.s("directory ");
        w.d(a);
        w.s(": size ");
        w.d(b);
        w.s(", should be ");
        w.d(c);
        assert(says(CheckError::DirSize { ino: a, size: b, want: c }, w));
        let mut w = Want::new();
        w.s("directory ");
        w.d(a);
        w.s(": has data blocks");
        assert(says(CheckError::DirBlocks { ino: a }, w));
        let mut w = Want::new();
        w.s("file ");
        w.d(a);
        w.s(": ");
        w.d(b);
        w.s(" links, named ");
        w.d(c);
        w.s(" times");
        assert(says(CheckError::FileLinks { ino: a, links: b, named: c }, w));
        let mut w = Want::new();
        w.s("inode ");
        w.d(a);
        w.s(": not reachable from the root");
        assert(says(CheckError::Unreachable { ino: a }, w));
        let mut w = Want::new();
        w.s("inline data of inode ");
        w.d(a);
        w.s(", which is not there");
        assert(says(CheckError::InlineOrphan { ino: a }, w));
        let mut w = Want::new();
        w.s("directory ");
        w.d(a);
        w.s(": has inline data");
        assert(says(CheckError::DirInline { ino: a }, w));
        let mut w = Want::new();
        w.s("file ");
        w.d(a);
        w.s(": inline, but its size ");
        w.d(b);
        w.s(" is past ");
        w.d(INLINE_MAX);
        assert(says(CheckError::InlinePast { ino: a, size: b }, w));
        let mut w = Want::new();
        w.s("file ");
        w.d(a);
        w.s(": ");
        w.d(b);
        w.s(" words inline for size ");
        w.d(c);
        w.s(", should be ");
        w.d(d);
        assert(says(CheckError::InlineWords { ino: a, words: b, size: c, want: d }, w));
        let mut w = Want::new();
        w.s("file ");
        w.d(a);
        w.s(": both inline data and extents");
        assert(says(CheckError::InlineAndExtents { ino: a }, w));
        let mut w = Want::new();
        w.s("extents of inode ");
        w.d(a);
        w.s(", which is not there");
        assert(says(CheckError::ExtentOrphan { ino: a }, w));
        let mut w = Want::new();
        w.s("file ");
        w.d(a);
        w.s(": extents overlap");
        assert(says(CheckError::ExtentsOverlap { ino: a }, w));
        let mut w = Want::new();
        w.s("file ");
        w.d(a);
        w.s(": a block past its size");
        assert(says(CheckError::PastSize { ino: a }, w));
    }
}

// Names case `c`: its trytes into `name`, and into `shown` the String it
// was shown as, written as `{:?}` writes it (the Rust test's oracle,
// copied): quotes, a single quote, a backslash, control characters, a
// combining mark first and in the middle, non-ASCII, and trytes that are
// no char (a negative one: a tryte cannot reach a surrogate).
fn case(c: Word, inout name: Name, inout shown: Want) {
    match c {
        0 => {
            let n: [Tryte; 2] = [104, 105]; // hi
            name = Name::of(n[..]);
            shown.s("\"hi\"");
        }
        1 => {
            let n: [Tryte; 3] = [34, 39, 92]; // " ' backslash
            name = Name::of(n[..]);
            shown.s("\"\\\"'\\\\\"");
        }
        2 => {
            let n: [Tryte; 6] = [9, 10, 13, 0, 27, 127]; // tab, newline, return, NUL, escape, delete
            name = Name::of(n[..]);
            shown.s("\"\\t\\n\\r\\0\\u{1b}\\u{7f}\"");
        }
        3 => {
            let n: [Tryte; 3] = [769, 97, 98]; // a combining acute first
            name = Name::of(n[..]);
            shown.s("\"\\u{301}ab\"");
        }
        4 => {
            let n: [Tryte; 3] = [97, 769, 98]; // and in the middle
            name = Name::of(n[..]);
            shown.s("\"a\\u{301}b\"");
        }
        5 => {
            let n: [Tryte; 3] = [233, 8364, 9731]; // é € ☃
            name = Name::of(n[..]);
            shown.s("\"é€☃\"");
        }
        6 => {
            let n: [Tryte; 4] = [97, -5, 98, -9841]; // trytes that are no char
            name = Name::of(n[..]);
            shown.s("\"ab\"");
        }
        7 => {
            let n: [Tryte; 3] = [8203, 173, 8232]; // zero width space, soft hyphen, line separator
            name = Name::of(n[..]);
            shown.s("\"\\u{200b}\\u{ad}\\u{2028}\"");
        }
        _ => {
            name = Name::of("");
            shown.s("\"\"");
        }
    }
}

#[test]
fn names_are_written_as_debug_writes_them() {
    for c in 0..9 {
        let mut n = Name::of("");
        let mut shown = Want::new();
        case(c, inout n, inout shown);
        let mut w = Want::new();
        w.s("an entry ");
        w.s(shown.text());
        w.s(" in 5, which is no directory");
        assert(says(CheckError::EntryOutsideDir { dir: 5, name: n }, w));
        let mut w = Want::new();
        w.s("directory -5: an entry named ");
        w.s(shown.text());
        assert(says(CheckError::BadName { dir: -5, name: n }, w));
        let mut w = Want::new();
        w.s("directory 5: ");
        w.s(shown.text());
        w.s(" names inode 9, which is not there");
        assert(says(CheckError::NamesMissing { dir: 5, name: n, ino: 9 }, w));
        let mut w = Want::new();
        w.s("directory 5: ");
        w.s(shown.text());
        w.s(" has the wrong type");
        assert(says(CheckError::WrongType { dir: 5, name: n }, w));
    }
}
