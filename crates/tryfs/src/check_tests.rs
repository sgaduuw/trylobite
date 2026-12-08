//! Each checker message, byte for byte what the checker wrote with
//! `format!` before `CheckError` (stage 17 of #220). The `format!`
//! strings here are the old ones, copied, and stay as the oracle.

use std::format;
use std::string::String;
use std::vec::Vec;

use trynum::{Tryte, Word};

use crate::check::CheckError::{self, *};
use crate::consts::INLINE_MAX;
use crate::tests::text;

fn w(v: i64) -> Word {
    Word::new(v)
}

/// A name as trytes, and as the String the old checker showed it as: a
/// tryte that is no char left out.
fn name(cps: &[i32]) -> (Vec<Tryte>, String) {
    let trytes: Vec<Tryte> = cps.iter().map(|&c| Tryte::new(c)).collect();
    let shown = String::from_iter(trytes.iter().filter_map(|&c| Word::from(c).to_u32().and_then(char::from_u32)));
    (trytes, shown)
}

/// Numbers to try in every slot: small, zero, negative and a word's ends.
const NUMS: [i64; 5] = [7, 0, -42, 3_812_798_742_493, -3_812_798_742_493];

#[test]
fn every_message_is_what_format_wrote() {
    for &a in &NUMS {
        let (b, c, d) = (a / 3 + 1, -a / 7, a / 11 - 5);
        let cases: Vec<(CheckError, String)> = Vec::from([
            (Unreadable { node: w(a), error: w(b) }, format!("node {a}: unreadable ({b})")),
            (RootSum { node: w(a) }, format!("the root, node {a}: its sum is not the one the root table records")),
            (NoChildren { node: w(a) }, format!("node {a}: an inner node with no children")),
            (KeysOutOfOrder { node: w(a) }, format!("node {a}: keys out of order")),
            (KeyBelowParent { node: w(a) }, format!("node {a}: a key below its parent's")),
            (KeyPastParent { node: w(a) }, format!("node {a}: a key past its parent's next")),
            (NotAChild { node: w(a) }, format!("node {a}: a child that is not a block and a sum")),
            (ChildSum { node: w(a), child: w(b) }, format!("node {a}: child {b}'s sum is not the one it records")),
            (SuperMissing { block: w(a) }, format!("superblock {a}: none of this version")),
            (SuperDamaged { block: w(a) }, format!("superblock {a}: damaged (its sum or its fields are wrong)")),
            (SuperTreeDamaged { block: w(a), seq: w(b) }, format!("superblock {a}: commit {b}'s tree is damaged")),
            (MayNotBoot, String::from("the disk may not boot until the next commit rewrites block 0")),
            (SupersUnusable, String::from("both superblocks are unusable (their sums or their fields are wrong)")),
            (MountRefused, String::from(
                "a block is used twice, or a node is at the wrong level, or an extent is born after its leaf or reaches outside the disk",
            )),
            (NamePacking { dir: w(a) }, format!("directory {a}: an entry's name is not packed as names are")),
            (ExtentBirth { ino: w(a), birth: w(b), seq: w(c) }, format!(
                "file {a}: an extent born at commit {b}, not one up to its leaf's {c}, or with blocks outside the disk"
            )),
            (ExtentShape { ino: w(a) }, format!("file {a}: an extent whose length and sums do not fit")),
            (BadKind { ino: w(a), kind: w(b) }, format!("inode {a}: a record of kind {b} that makes no sense")),
            (NeverHandedOut { ino: w(a) }, format!("inode {a}: a number never handed out")),
            (BadType { ino: w(a), typ: w(b) }, format!("inode {a}: type {b}")),
            (BadMode { ino: w(a), mode: w(b) }, format!("inode {a}: permissions {b}")),
            (SizeLinks { ino: w(a), size: w(b), links: w(c) }, format!("inode {a}: size {b} and {c} links")),
            (BadNanos { ino: w(a), nanos: w(b) }, format!("inode {a}: a time of {b} nanoseconds")),
            (InodeCount { counted: w(a), held: w(b) }, format!("the superblock counts {a} inodes, the tree holds {b}")),
            (BadRoot, String::from("the root is not a directory that is its own parent")),
            (WrongParent { ino: w(a), parent: w(b), dir: w(c) }, format!("directory {a}: its parent is {b}, but {c} lists it")),
            (DirNamed { ino: w(a), named: w(b) }, format!("directory {a}: named {b} times")),
            (RootNamed, String::from("the root has a name")),
            (DirLinks { ino: w(a), links: w(b), want: w(c) }, format!("directory {a}: {b} links, should be {c}")),
            (DirSize { ino: w(a), size: w(b), want: w(c) }, format!("directory {a}: size {b}, should be {c}")),
            (DirBlocks { ino: w(a) }, format!("directory {a}: has data blocks")),
            (FileLinks { ino: w(a), links: w(b), named: w(c) }, format!("file {a}: {b} links, named {c} times")),
            (Unreachable { ino: w(a) }, format!("inode {a}: not reachable from the root")),
            (InlineOrphan { ino: w(a) }, format!("inline data of inode {a}, which is not there")),
            (DirInline { ino: w(a) }, format!("directory {a}: has inline data")),
            (InlinePast { ino: w(a), size: w(b) }, format!("file {a}: inline, but its size {b} is past {}", INLINE_MAX.to_i64())),
            (InlineWords { ino: w(a), words: w(b), size: w(c), want: w(d) }, format!(
                "file {a}: {b} words inline for size {c}, should be {d}"
            )),
            (InlineAndExtents { ino: w(a) }, format!("file {a}: both inline data and extents")),
            (ExtentOrphan { ino: w(a) }, format!("extents of inode {a}, which is not there")),
            (ExtentsOverlap { ino: w(a) }, format!("file {a}: extents overlap")),
            (PastSize { ino: w(a) }, format!("file {a}: a block past its size")),
        ]);
        for (e, want) in &cases {
            assert_eq!(&text(e), want);
        }
    }
}

/// Names written as `{:?}` writes the String they were shown as: quotes,
/// a single quote, a backslash, control characters, a combining mark
/// first and in the middle, non-ASCII, and trytes that are no char (a
/// negative one: a tryte cannot reach a surrogate).
#[test]
fn names_are_written_as_debug_writes_them() {
    let names: [&[i32]; 9] = [
        &[104, 105],                // hi
        &[34, 39, 92],              // " ' backslash
        &[9, 10, 13, 0, 27, 127],   // tab, newline, return, NUL, escape, delete
        &[769, 97, 98],             // a combining acute first
        &[97, 769, 98],             // and in the middle
        &[233, 8364, 9731],         // é € ☃
        &[97, -5, 98, -9841],       // trytes that are no char
        &[8203, 173, 8232],         // zero width space, soft hyphen, line separator
        &[],
    ];
    for cps in names {
        let (n, shown) = name(cps);
        let cases = [
            (EntryOutsideDir { dir: w(5), name: n.clone() }, format!("an entry {shown:?} in 5, which is no directory")),
            (BadName { dir: w(-5), name: n.clone() }, format!("directory -5: an entry named {shown:?}")),
            (NamesMissing { dir: w(5), name: n.clone(), ino: w(9) }, format!("directory 5: {shown:?} names inode 9, which is not there")),
            (WrongType { dir: w(5), name: n.clone() }, format!("directory 5: {shown:?} has the wrong type")),
        ];
        for (e, want) in &cases {
            assert_eq!(&text(e), want, "{cps:?}");
        }
    }
}
