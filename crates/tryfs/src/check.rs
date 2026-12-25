//! The checker (fsck): what a filesystem's tree and records must be,
//! checked from a mounted one. Mounting has already checked each node's
//! sum and level, that each is the node its parent records, and that no
//! block is used twice; this checks the children's sums again, and the
//! root's against the root table, since the disk may have lost a write
//! since, and after a mount that failed it is the only walk that says
//! which node is wrong. Then the keys' order and the records' meaning:
//! entries name inodes that are there, links and sizes add up, extents
//! stay within their files and the disk and do not overlap, inline data
//! belongs to a file with no extents and is as long as its size says,
//! every inode is reachable from the root, and the superblock's inode
//! count and next inode number agree with the tree. It says first what
//! mounting found wrong with either superblock. File data is not read.

use alloc::vec;
use alloc::vec::Vec;

use crate::consts::*;
use crate::extent::{Extent, extent_ok};
use crate::fs::{Fs, Inode, Super};
use crate::key::{self, Key, NAME_LEN};
use crate::node;
use crate::ops::name_ok;
use crate::store::Store;
use trynum::{Tryte, Word};

/// One leaf item: its key and value.
pub struct Record {
    pub key: Key,
    pub value: Vec<Word>,
    /// The commit its leaf was written in (N_SEQ), or this call's for a
    /// leaf not sealed yet, whose N_SEQ is the one it was copied from.
    pub seq: Word,
}

/// What the checker found wrong, one variant a message. `describe`
/// writes the message: numbers as decimals, names as Rust's `{:?}`
/// writes a string, which is what the checker said before it was
/// free of `format!`.
#[cfg_attr(test, derive(Debug))]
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
    EntryOutsideDir { dir: Word, name: Vec<Tryte> },
    BadName { dir: Word, name: Vec<Tryte> },
    NamesMissing { dir: Word, name: Vec<Tryte>, ino: Word },
    WrongType { dir: Word, name: Vec<Tryte> },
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

/// A piece of a message: text, a number, or a name.
enum Part<'a> {
    S(&'a str),
    N(Word),
    Name(&'a [Tryte]),
}

fn put<W: FnMut(&[u8])>(out: &mut W, parts: &[Part]) {
    for p in parts {
        match p {
            Part::S(s) => out(s.as_bytes()),
            Part::N(n) => n.write_decimal(out),
            Part::Name(name) => {
                // As `{:?}` writes a String: quoted, each char escaped as
                // char::escape_debug escapes it, but for the single quote,
                // which a string's Debug leaves alone. A tryte that is no
                // char is left out, as the String it was shown from was.
                out(b"\"");
                for c in name.iter().filter_map(|&c| Word::from(c).to_u32().and_then(char::from_u32)) {
                    if c == '\'' {
                        out(b"'");
                        continue;
                    }
                    for e in c.escape_debug() {
                        let mut buf = [0u8; 4];
                        out(e.encode_utf8(&mut buf).as_bytes());
                    }
                }
                out(b"\"");
            }
        }
    }
}

impl CheckError {
    /// What [`describe`](Self::describe) writes, as a `String`, for the host.
    #[cfg(feature = "std")]
    pub fn text(&self) -> std::string::String {
        let mut out = std::vec::Vec::new();
        self.describe(&mut |b: &[u8]| out.extend_from_slice(b));
        std::string::String::from_utf8(out).expect("tryfs: describe writes UTF-8")
    }

    /// Write the message, without a newline.
    pub fn describe<W: FnMut(&[u8])>(&self, out: &mut W) {
        use CheckError::*;
        use Part::{N, Name, S};
        match self {
            Unreadable { node, error } => put(out, &[S("node "), N(*node), S(": unreadable ("), N(*error), S(")")]),
            RootSum { node } => put(out, &[S("the root, node "), N(*node), S(": its sum is not the one the root table records")]),
            NoChildren { node } => put(out, &[S("node "), N(*node), S(": an inner node with no children")]),
            KeysOutOfOrder { node } => put(out, &[S("node "), N(*node), S(": keys out of order")]),
            KeyBelowParent { node } => put(out, &[S("node "), N(*node), S(": a key below its parent's")]),
            KeyPastParent { node } => put(out, &[S("node "), N(*node), S(": a key past its parent's next")]),
            NotAChild { node } => put(out, &[S("node "), N(*node), S(": a child that is not a block and a sum")]),
            ChildSum { node, child } => {
                put(out, &[S("node "), N(*node), S(": child "), N(*child), S("'s sum is not the one it records")])
            }
            SuperMissing { block } => put(out, &[S("superblock "), N(*block), S(": none of this version")]),
            SuperDamaged { block } => {
                put(out, &[S("superblock "), N(*block), S(": damaged (its sum or its fields are wrong)")])
            }
            SuperTreeDamaged { block, seq } => {
                put(out, &[S("superblock "), N(*block), S(": commit "), N(*seq), S("'s tree is damaged")])
            }
            MayNotBoot => put(out, &[S("the disk may not boot until the next commit rewrites block 0")]),
            SupersUnusable => put(out, &[S("both superblocks are unusable (their sums or their fields are wrong)")]),
            MountRefused => put(out, &[S(
                "a block is used twice, or a node is at the wrong level, or an extent is born after its leaf or reaches outside the disk",
            )]),
            NamePacking { dir } => {
                put(out, &[S("directory "), N(*dir), S(": an entry's name is not packed as names are")])
            }
            ExtentBirth { ino, birth, seq } => put(out, &[
                S("file "),
                N(*ino),
                S(": an extent born at commit "),
                N(*birth),
                S(", not one up to its leaf's "),
                N(*seq),
                S(", or with blocks outside the disk"),
            ]),
            ExtentShape { ino } => put(out, &[S("file "), N(*ino), S(": an extent whose length and sums do not fit")]),
            BadKind { ino, kind } => {
                put(out, &[S("inode "), N(*ino), S(": a record of kind "), N(*kind), S(" that makes no sense")])
            }
            NeverHandedOut { ino } => put(out, &[S("inode "), N(*ino), S(": a number never handed out")]),
            BadType { ino, typ } => put(out, &[S("inode "), N(*ino), S(": type "), N(*typ)]),
            BadMode { ino, mode } => put(out, &[S("inode "), N(*ino), S(": permissions "), N(*mode)]),
            SizeLinks { ino, size, links } => {
                put(out, &[S("inode "), N(*ino), S(": size "), N(*size), S(" and "), N(*links), S(" links")])
            }
            BadNanos { ino, nanos } => {
                put(out, &[S("inode "), N(*ino), S(": a time of "), N(*nanos), S(" nanoseconds")])
            }
            InodeCount { counted, held } => {
                put(out, &[S("the superblock counts "), N(*counted), S(" inodes, the tree holds "), N(*held)])
            }
            BadRoot => put(out, &[S("the root is not a directory that is its own parent")]),
            EntryOutsideDir { dir, name } => {
                put(out, &[S("an entry "), Name(name), S(" in "), N(*dir), S(", which is no directory")])
            }
            BadName { dir, name } => put(out, &[S("directory "), N(*dir), S(": an entry named "), Name(name)]),
            NamesMissing { dir, name, ino } => put(out, &[
                S("directory "),
                N(*dir),
                S(": "),
                Name(name),
                S(" names inode "),
                N(*ino),
                S(", which is not there"),
            ]),
            WrongType { dir, name } => {
                put(out, &[S("directory "), N(*dir), S(": "), Name(name), S(" has the wrong type")])
            }
            WrongParent { ino, parent, dir } => put(out, &[
                S("directory "),
                N(*ino),
                S(": its parent is "),
                N(*parent),
                S(", but "),
                N(*dir),
                S(" lists it"),
            ]),
            DirNamed { ino, named } => put(out, &[S("directory "), N(*ino), S(": named "), N(*named), S(" times")]),
            RootNamed => put(out, &[S("the root has a name")]),
            DirLinks { ino, links, want } => {
                put(out, &[S("directory "), N(*ino), S(": "), N(*links), S(" links, should be "), N(*want)])
            }
            DirSize { ino, size, want } => {
                put(out, &[S("directory "), N(*ino), S(": size "), N(*size), S(", should be "), N(*want)])
            }
            DirBlocks { ino } => put(out, &[S("directory "), N(*ino), S(": has data blocks")]),
            FileLinks { ino, links, named } => {
                put(out, &[S("file "), N(*ino), S(": "), N(*links), S(" links, named "), N(*named), S(" times")])
            }
            Unreachable { ino } => put(out, &[S("inode "), N(*ino), S(": not reachable from the root")]),
            InlineOrphan { ino } => put(out, &[S("inline data of inode "), N(*ino), S(", which is not there")]),
            DirInline { ino } => put(out, &[S("directory "), N(*ino), S(": has inline data")]),
            InlinePast { ino, size } => put(out, &[
                S("file "),
                N(*ino),
                S(": inline, but its size "),
                N(*size),
                S(" is past "),
                N(INLINE_MAX),
            ]),
            InlineWords { ino, words, size, want } => put(out, &[
                S("file "),
                N(*ino),
                S(": "),
                N(*words),
                S(" words inline for size "),
                N(*size),
                S(", should be "),
                N(*want),
            ]),
            InlineAndExtents { ino } => put(out, &[S("file "), N(*ino), S(": both inline data and extents")]),
            ExtentOrphan { ino } => put(out, &[S("extents of inode "), N(*ino), S(", which is not there")]),
            ExtentsOverlap { ino } => put(out, &[S("file "), N(*ino), S(": extents overlap")]),
            PastSize { ino } => put(out, &[S("file "), N(*ino), S(": a block past its size")]),
        }
    }
}

/// Every leaf item in key order, checking the tree's shape on the way:
/// keys rise within each node and stay within what their parent says,
/// each child is of the sum its parent records, and the root of the sum
/// the root table records. A root the table does not name yet (a call's
/// own, before its commit) has no recorded sum to compare.
pub fn records<S: Store>(fs: &mut Fs<S>) -> Result<Vec<Record>, CheckError> {
    let mut out = Vec::new();
    let root = fs.root;
    if fs.root == fs.live.root {
        let s = fs.node(root).map_err(|error| CheckError::Unreadable { node: root, error })?;
        if fs.store.word(s, N_SUM) != fs.live.sum {
            return Err(CheckError::RootSum { node: root });
        }
    }
    collect(fs, root, None, None, &mut out)?;
    Ok(out)
}

fn collect<S: Store>(
    fs: &mut Fs<S>,
    b: Word,
    lo: Option<&Key>,
    hi: Option<&Key>,
    out: &mut Vec<Record>,
) -> Result<(), CheckError> {
    let s = fs.node(b).map_err(|error| CheckError::Unreadable { node: b, error })?;
    let level = node::level(&fs.store, s);
    let n = node::count(&fs.store, s);
    if level > Word::ZERO && n == 0 {
        return Err(CheckError::NoChildren { node: b });
    }
    let mut items = Vec::new();
    let mut pos = node::ITEMS;
    for _ in 0..n {
        let k = node::key(&fs.store, s, pos);
        let v: Vec<Word> = (0..node::vlen(&fs.store, s, pos)).map(|i| node::value(&fs.store, s, pos, i)).collect();
        items.push((k, v));
        pos += node::size(&fs.store, s, pos);
    }
    for w in items.windows(2) {
        if key::cmp(w[0].0.words(), w[1].0.words()).is_ge() {
            return Err(CheckError::KeysOutOfOrder { node: b });
        }
    }
    for (i, (k, v)) in items.iter().enumerate() {
        // An inner node's first key bounds nothing: its child covers
        // every key below the second's.
        let bound = level == Word::ZERO || i > 0;
        if bound && lo.is_some_and(|lo| key::cmp(k.words(), lo.words()).is_lt()) {
            return Err(CheckError::KeyBelowParent { node: b });
        }
        if hi.is_some_and(|hi| key::cmp(k.words(), hi.words()).is_ge()) {
            return Err(CheckError::KeyPastParent { node: b });
        }
        if level == Word::ZERO {
            let seq = if fs.is_fresh(b) { fs.this_commit() } else { fs.store.word(s, N_SEQ) };
            out.push(Record { key: *k, value: v.clone(), seq });
        } else {
            if v.len() != CHILD_WORDS {
                return Err(CheckError::NotAChild { node: b });
            }
            let (c, sum) = (v[CH_BLOCK], v[CH_SUM]);
            let cs = fs.node(c).map_err(|error| CheckError::Unreadable { node: c, error })?;
            if fs.store.word(cs, N_SUM) != sum {
                return Err(CheckError::ChildSum { node: b, child: c });
            }
            let lo = if i > 0 { Some(k) } else { lo };
            let next = items.get(i + 1).map(|(k, _)| k).or(hi);
            collect(fs, c, lo, next, out)?;
        }
    }
    Ok(())
}

/// What is wrong with the superblocks, as mounting found them: one the
/// filesystem did not mount from, and that the next commit writes over.
pub fn supers<S: Store>(fs: &Fs<S>) -> Vec<CheckError> {
    let mut bad = Vec::new();
    for (b, found) in fs.supers.iter().enumerate() {
        let block = word(b);
        match found {
            Super::Missing => bad.push(CheckError::SuperMissing { block }),
            Super::Damaged => bad.push(CheckError::SuperDamaged { block }),
            Super::TreeDamaged(seq) => bad.push(CheckError::SuperTreeDamaged { block, seq: *seq }),
            Super::Good(_) | Super::Newer => {}
        }
    }
    // The boot ROM reads block 0's record alone. A sound block 0 whose
    // tree is damaged still boots: its record and the kernel's blocks are
    // whole. One that is damaged or missing may have lost the record.
    if matches!(fs.supers[0], Super::Damaged | Super::Missing) && fs.boot.is_some() {
        bad.push(CheckError::MayNotBoot);
    }
    bad
}

/// What a mount that failed with E_IO means, as well as the checker can
/// say: neither superblock was usable, or the tree of the newest sound
/// one was damaged, and the checker's walk says where if it was a node.
/// Unusable, not damaged: one may be missing and the other damaged.
pub fn why_not_mounted<S: Store>(fs: &mut Fs<S>) -> CheckError {
    // A failed mount leaves every sound superblock Good or TreeDamaged.
    if !fs.supers.iter().any(|s| matches!(s, Super::Good(_) | Super::TreeDamaged(_))) {
        return CheckError::SupersUnusable;
    }
    match records(fs) {
        Err(e) => e,
        Ok(_) => CheckError::MountRefused,
    }
}

/// How many of the sorted `list` are `x`.
fn count(list: &[Word], x: Word) -> Word {
    word(list.partition_point(|&y| y <= x) - list.partition_point(|&y| y < x))
}

/// Check the whole filesystem, as mounted or committed (a call's new
/// nodes have their sums filled in only at the commit): a list of what
/// is wrong, empty if nothing is.
///
/// The inodes, extents and inline data come from `records` in key order,
/// which is inode order, so they are kept as sorted `Vec`s and searched;
/// every report walks them in that order, as the maps they replace did.
pub fn check<S: Store>(fs: &mut Fs<S>) -> Vec<CheckError> {
    let mut bad = supers(fs);
    let all = match records(fs) {
        Ok(all) => all,
        Err(e) => {
            bad.push(e);
            return bad;
        }
    };
    let mut inodes: Vec<Inode> = Vec::new();
    let mut entries: Vec<(Word, Vec<Tryte>, Word, Word)> = Vec::new(); // dir, name, ino, type
    let mut extents: Vec<(Word, Word, Word)> = Vec::new(); // ino, end, len
    let mut inline: Vec<(Word, usize)> = Vec::new(); // ino, words
    let in_range = |b: Word| (FS_SUPERS..fs.blocks).contains(&b);
    for r in &all {
        let (ino, kind) = (r.key.ino(), r.key.kind());
        match kind {
            K_INODE if r.key.len == 2 && r.value.len() == INODE_WORDS => {
                inodes.push(Inode::from_words(ino, &r.value));
            }
            K_DIRENT if r.key.len >= 2 && r.value.len() == DIRENT_WORDS => {
                let mut name = [Tryte::ZERO; NAME_LEN];
                let n = r.key.name(&mut name);
                if Key::dirent(ino, &name[..n]) != r.key {
                    bad.push(CheckError::NamePacking { dir: ino });
                }
                entries.push((ino, name[..n].to_vec(), r.value[DE_INO], r.value[DE_TYPE]));
            }
            K_EXTENT if r.key.len == 3 => match Extent::from_value(&r.value) {
                Some(e) if extent_ok(&e.head(), r.seq, in_range) => extents.push((ino, r.key.w[2], e.len)),
                Some(e) => bad.push(CheckError::ExtentBirth { ino, birth: e.birth, seq: r.seq }),
                None => bad.push(CheckError::ExtentShape { ino }),
            },
            K_INLINE if r.key.len == 2 => inline.push((ino, r.value.len())),
            _ => bad.push(CheckError::BadKind { ino, kind }),
        }
    }
    let inode = |ino: Word| inodes.binary_search_by_key(&ino, |n| n.ino).ok().map(|i| &inodes[i]);
    let has_extents = |ino: Word| extents.binary_search_by_key(&ino, |e| e.0).is_ok();

    // Inodes.
    for node in &inodes {
        let ino = node.ino;
        if ino < ROOT_INO || ino >= fs.next_ino {
            bad.push(CheckError::NeverHandedOut { ino });
        }
        if node.typ != T_FILE && node.typ != T_DIR {
            bad.push(CheckError::BadType { ino, typ: node.typ });
        }
        if !(Word::ZERO..=MODE_MAX).contains(&node.mode) {
            bad.push(CheckError::BadMode { ino, mode: node.mode });
        }
        if node.size < Word::ZERO || node.links < Word::ONE {
            bad.push(CheckError::SizeLinks { ino, size: node.size, links: node.links });
        }
        for t in [node.atime, node.mtime, node.ctime, node.btime] {
            if !(Word::ZERO..Word::new(1_000_000_000)).contains(&t.nanos) {
                bad.push(CheckError::BadNanos { ino, nanos: t.nanos });
            }
        }
    }
    if fs.inodes != word(inodes.len()) {
        bad.push(CheckError::InodeCount { counted: fs.inodes, held: word(inodes.len()) });
    }
    match inode(ROOT_INO) {
        Some(root) if root.is_dir() && root.parent == ROOT_INO => {}
        _ => bad.push(CheckError::BadRoot),
    }

    // Entries, in key order and so by directory.
    let mut names: Vec<Word> = Vec::new(); // the inode each entry names
    let mut subdirs: Vec<Word> = Vec::new(); // the directory of each entry naming a directory
    for (dir, name, ino, typ) in &entries {
        match inode(*dir) {
            Some(d) if d.is_dir() => {}
            _ => bad.push(CheckError::EntryOutsideDir { dir: *dir, name: name.clone() }),
        }
        if name_ok(name).is_err() {
            bad.push(CheckError::BadName { dir: *dir, name: name.clone() });
        }
        match inode(*ino) {
            None => bad.push(CheckError::NamesMissing { dir: *dir, name: name.clone(), ino: *ino }),
            Some(n) if n.typ != *typ => bad.push(CheckError::WrongType { dir: *dir, name: name.clone() }),
            Some(n) => {
                if n.is_dir() {
                    subdirs.push(*dir);
                    if n.parent != *dir {
                        bad.push(CheckError::WrongParent { ino: *ino, parent: n.parent, dir: *dir });
                    }
                }
            }
        }
        names.push(*ino);
    }
    names.sort_unstable();
    let dirs: Vec<Word> = entries.iter().map(|e| e.0).collect();
    for node in &inodes {
        let ino = node.ino;
        let (size, links) = (node.size, node.links);
        let named = count(&names, ino);
        if node.is_dir() {
            if ino != ROOT_INO && named != Word::ONE {
                bad.push(CheckError::DirNamed { ino, named });
            }
            if ino == ROOT_INO && named != Word::ZERO {
                bad.push(CheckError::RootNamed);
            }
            let two = Word::new(2);
            let want = two + count(&subdirs, ino);
            if links != want {
                bad.push(CheckError::DirLinks { ino, links, want });
            }
            let want = two + count(&dirs, ino);
            if size != want {
                bad.push(CheckError::DirSize { ino, size, want });
            }
            if has_extents(ino) {
                bad.push(CheckError::DirBlocks { ino });
            }
        } else if links != named {
            bad.push(CheckError::FileLinks { ino, links, named });
        }
    }
    // Reachable from the root, going down.
    let mut seen = vec![false; inodes.len()];
    if let Ok(i) = inodes.binary_search_by_key(&ROOT_INO, |n| n.ino) {
        seen[i] = true;
    }
    let mut todo = vec![ROOT_INO];
    while let Some(dir) = todo.pop() {
        for (d, _, ino, _) in &entries {
            if *d != dir {
                continue;
            }
            if let Ok(i) = inodes.binary_search_by_key(ino, |n| n.ino)
                && !seen[i]
            {
                seen[i] = true;
                if inodes[i].is_dir() {
                    todo.push(*ino);
                }
            }
        }
    }
    for (node, &seen) in inodes.iter().zip(&seen) {
        if !seen {
            bad.push(CheckError::Unreachable { ino: node.ino });
        }
    }

    // Inline data: a regular file's alone, of ceil(size / 3) words.
    for &(ino, words) in &inline {
        let Some(node) = inode(ino) else {
            bad.push(CheckError::InlineOrphan { ino });
            continue;
        };
        if node.is_dir() {
            bad.push(CheckError::DirInline { ino });
            continue;
        }
        let size = node.size;
        if node.typ != T_FILE {
            continue; // its type is reported already
        }
        if size > INLINE_MAX {
            bad.push(CheckError::InlinePast { ino, size });
        } else {
            let want = (size + Word::new(2)) / Word::new(3);
            if word(words) != want {
                bad.push(CheckError::InlineWords { ino, words: word(words), size, want });
            }
        }
        if has_extents(ino) {
            bad.push(CheckError::InlineAndExtents { ino });
        }
    }

    // Extents, a file's together.
    for list in extents.chunk_by(|a, b| a.0 == b.0) {
        let ino = list[0].0;
        let Some(node) = inode(ino) else {
            bad.push(CheckError::ExtentOrphan { ino });
            continue;
        };
        // ceil(size / PAGE), as an i64 had it: a size within a block of
        // the word's end would overflow the plain sum.
        let blocks = match node.size.checked_add(PAGE - Word::ONE) {
            Some(s) => s / PAGE,
            None => node.size / PAGE + if node.size % PAGE > Word::ZERO { Word::ONE } else { Word::ZERO },
        };
        let mut prev_end = Word::ZERO;
        for &(_, end, len) in list {
            // An end past the word's start, less its length, is below
            // any previous end: as an i64 had it, where the plain
            // difference would wrap.
            if len < Word::ONE || end.checked_sub(len).is_none_or(|start| start < prev_end) {
                bad.push(CheckError::ExtentsOverlap { ino });
            }
            if end > blocks {
                bad.push(CheckError::PastSize { ino });
            }
            prev_end = end;
        }
    }
    bad
}
