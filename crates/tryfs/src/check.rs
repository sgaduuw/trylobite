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

use alloc::collections::{BTreeMap, BTreeSet};
use alloc::format;
use alloc::string::String;
use alloc::vec::Vec;

use crate::extent::{Extent, extent_ok};
use crate::fs::{Fs, Inode, Super};
use crate::key::{self, Key, NAME_LEN};
use crate::layout::*;
use crate::node;
use crate::shim;
use trynum::{Tryte, Word};
use crate::ops::name_ok;
use crate::store::Store;

/// One leaf item: its key and value.
pub struct Record {
    pub key: Key,
    pub value: Vec<Word>,
    /// The commit its leaf was written in (N_SEQ), or this call's for a
    /// leaf not sealed yet, whose N_SEQ is the one it was copied from.
    pub seq: i64,
}

/// Every leaf item in key order, checking the tree's shape on the way:
/// keys rise within each node and stay within what their parent says,
/// each child is of the sum its parent records, and the root of the sum
/// the root table records. A root the table does not name yet (a call's
/// own, before its commit) has no recorded sum to compare.
pub fn records<S: Store>(fs: &mut Fs<S>) -> Result<Vec<Record>, String> {
    let mut out = Vec::new();
    let root = shim::i(fs.root);
    if fs.root == fs.live.root {
        let s = fs.node(fs.root).map_err(|e| format!("node {root}: unreadable ({})", e.to_i64()))?;
        if fs.store.word(s, N_SUM as usize) != fs.live.sum {
            return Err(format!("the root, node {root}: its sum is not the one the root table records"));
        }
    }
    collect(fs, root, None, None, &mut out)?;
    Ok(out)
}

fn collect<S: Store>(
    fs: &mut Fs<S>,
    b: i64,
    lo: Option<&Key>,
    hi: Option<&Key>,
    out: &mut Vec<Record>,
) -> Result<(), String> {
    let s = fs.node(shim::w(b)).map_err(|e| format!("node {b}: unreadable ({})", e.to_i64()))?;
    let level = shim::i(node::level(&fs.store, s));
    let n = node::count(&fs.store, s);
    if level > 0 && n == 0 {
        return Err(format!("node {b}: an inner node with no children"));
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
            return Err(format!("node {b}: keys out of order"));
        }
    }
    for (i, (k, v)) in items.iter().enumerate() {
        // An inner node's first key bounds nothing: its child covers
        // every key below the second's.
        let bound = level == 0 || i > 0;
        if bound && lo.is_some_and(|lo| key::cmp(k.words(), lo.words()).is_lt()) {
            return Err(format!("node {b}: a key below its parent's"));
        }
        if hi.is_some_and(|hi| key::cmp(k.words(), hi.words()).is_ge()) {
            return Err(format!("node {b}: a key past its parent's next"));
        }
        if level == 0 {
            let seq = shim::i(if fs.is_fresh(shim::w(b)) { fs.this_commit() } else { fs.store.word(s, N_SEQ as usize) });
            out.push(Record { key: *k, value: v.clone(), seq });
        } else {
            if v.len() != CHILD_WORDS as usize {
                return Err(format!("node {b}: a child that is not a block and a sum"));
            }
            let (c, sum) = (shim::i(v[CH_BLOCK as usize]), v[CH_SUM as usize]);
            let cs = fs.node(shim::w(c)).map_err(|e| format!("node {c}: unreadable ({})", e.to_i64()))?;
            if fs.store.word(cs, N_SUM as usize) != sum {
                return Err(format!("node {b}: child {c}'s sum is not the one it records"));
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
pub fn supers<S: Store>(fs: &Fs<S>) -> Vec<String> {
    let mut bad = Vec::new();
    for (b, found) in fs.supers.iter().enumerate() {
        match found {
            Super::Missing => bad.push(format!("superblock {b}: none of this version")),
            Super::Damaged => bad.push(format!("superblock {b}: damaged (its sum or its fields are wrong)")),
            Super::TreeDamaged(seq) => bad.push(format!("superblock {b}: commit {}'s tree is damaged", shim::i(*seq))),
            Super::Good(_) | Super::Newer => {}
        }
    }
    // The boot ROM reads block 0's record alone. A sound block 0 whose
    // tree is damaged still boots: its record and the kernel's blocks are
    // whole. One that is damaged or missing may have lost the record.
    if matches!(fs.supers[0], Super::Damaged | Super::Missing) && fs.boot.is_some() {
        bad.push(String::from("the disk may not boot until the next commit rewrites block 0"));
    }
    bad
}

/// What a mount that failed with E_IO means, as well as the checker can
/// say: neither superblock was usable, or the tree of the newest sound
/// one was damaged, and the checker's walk says where if it was a node.
/// Unusable, not damaged: one may be missing and the other damaged.
pub fn why_not_mounted<S: Store>(fs: &mut Fs<S>) -> String {
    // A failed mount leaves every sound superblock Good or TreeDamaged.
    if !fs.supers.iter().any(|s| matches!(s, Super::Good(_) | Super::TreeDamaged(_))) {
        return String::from("both superblocks are unusable (their sums or their fields are wrong)");
    }
    match records(fs) {
        Err(e) => e,
        Ok(_) => String::from(
            "a block is used twice, or a node is at the wrong level, or an extent is born after its leaf or reaches outside the disk",
        ),
    }
}

/// Check the whole filesystem, as mounted or committed (a call's new
/// nodes have their sums filled in only at the commit): a list of what
/// is wrong, empty if nothing is.
pub fn check<S: Store>(fs: &mut Fs<S>) -> Vec<String> {
    let mut bad = supers(fs);
    let all = match records(fs) {
        Ok(all) => all,
        Err(e) => {
            bad.push(e);
            return bad;
        }
    };
    let mut inodes: BTreeMap<i64, Inode> = BTreeMap::new();
    let mut entries: Vec<(i64, Vec<Tryte>, i64, i64)> = Vec::new(); // dir, name, ino, type
    let mut extents: BTreeMap<i64, Vec<(i64, i64, i64)>> = BTreeMap::new(); // ino: end, start, len
    let mut inline: BTreeMap<i64, usize> = BTreeMap::new(); // ino: words
    let disk_blocks = shim::i(fs.blocks);
    let in_range = |b: i64| (FS_SUPERS..disk_blocks).contains(&b);
    for r in &all {
        let (ino, kind) = (shim::i(r.key.ino()), shim::i(r.key.kind()));
        match kind {
            K_INODE if r.key.len == 2 && r.value.len() == INODE_WORDS as usize => {
                inodes.insert(ino, Inode::from_words(r.key.ino(), &r.value));
            }
            K_DIRENT if r.value.len() == DIRENT_WORDS as usize => {
                let mut name = [Tryte::ZERO; NAME_LEN];
                let n = r.key.name(&mut name);
                if Key::dirent(shim::w(ino), &name[..n]) != r.key {
                    bad.push(format!("directory {ino}: an entry's name is not packed as names are"));
                }
                entries.push((ino, name[..n].to_vec(), shim::i(r.value[DE_INO as usize]), shim::i(r.value[DE_TYPE as usize])));
            }
            K_EXTENT if r.key.len == 3 => match Extent::from_value(&r.value) {
                Some(e) if extent_ok(&e.head(), shim::w(r.seq), |b| in_range(shim::i(b))) => {
                    extents.entry(ino).or_default().push((shim::i(r.key.w[2]), shim::i(e.start), shim::i(e.len)));
                }
                Some(e) => bad.push(format!(
                    "file {ino}: an extent born at commit {}, not one up to its leaf's {}, or with blocks outside the disk",
                    shim::i(e.birth), r.seq
                )),
                None => bad.push(format!("file {ino}: an extent whose length and sums do not fit")),
            },
            K_INLINE if r.key.len == 2 => {
                inline.insert(ino, r.value.len());
            }
            _ => bad.push(format!("inode {ino}: a record of kind {kind} that makes no sense")),
        }
    }

    // Inodes.
    for node in inodes.values() {
        let ino = shim::i(node.ino);
        let (typ, mode, size, links) = (shim::i(node.typ), shim::i(node.mode), shim::i(node.size), shim::i(node.links));
        if ino < ROOT_INO || ino >= shim::i(fs.next_ino) {
            bad.push(format!("inode {ino}: a number never handed out"));
        }
        if typ != T_FILE && typ != T_DIR {
            bad.push(format!("inode {ino}: type {typ}"));
        }
        if !(0..=MODE_MAX).contains(&mode) {
            bad.push(format!("inode {ino}: permissions {mode}"));
        }
        if size < 0 || links < 1 {
            bad.push(format!("inode {ino}: size {size} and {links} links"));
        }
        for t in [node.atime, node.mtime, node.ctime, node.btime] {
            let nanos = shim::i(t.nanos);
            if !(0..1_000_000_000).contains(&nanos) {
                bad.push(format!("inode {ino}: a time of {nanos} nanoseconds"));
            }
        }
    }
    if shim::i(fs.inodes) != inodes.len() as i64 {
        bad.push(format!("the superblock counts {} inodes, the tree holds {}", shim::i(fs.inodes), inodes.len()));
    }
    match inodes.get(&ROOT_INO) {
        Some(root) if root.is_dir() && shim::i(root.parent) == ROOT_INO => {}
        _ => bad.push(String::from("the root is not a directory that is its own parent")),
    }

    // Entries.
    let mut names: BTreeMap<i64, Vec<i64>> = BTreeMap::new(); // ino: directories naming it
    let mut counts: BTreeMap<i64, i64> = BTreeMap::new(); // dir: entries
    let mut subdirs: BTreeMap<i64, i64> = BTreeMap::new();
    for (dir, name, ino, typ) in &entries {
        let shown = String::from_iter(name.iter().filter_map(|&c| Word::from(c).to_u32().and_then(char::from_u32)));
        match inodes.get(dir) {
            Some(d) if d.is_dir() => {}
            _ => bad.push(format!("an entry {shown:?} in {dir}, which is no directory")),
        }
        if name_ok(name).is_err() {
            bad.push(format!("directory {dir}: an entry named {shown:?}"));
        }
        match inodes.get(ino) {
            None => bad.push(format!("directory {dir}: {shown:?} names inode {ino}, which is not there")),
            Some(n) if shim::i(n.typ) != *typ => bad.push(format!("directory {dir}: {shown:?} has the wrong type")),
            Some(n) => {
                if n.is_dir() {
                    *subdirs.entry(*dir).or_default() += 1;
                    if shim::i(n.parent) != *dir {
                        bad.push(format!("directory {ino}: its parent is {}, but {dir} lists it", shim::i(n.parent)));
                    }
                }
            }
        }
        names.entry(*ino).or_default().push(*dir);
        *counts.entry(*dir).or_default() += 1;
    }
    for node in inodes.values() {
        let ino = shim::i(node.ino);
        let (size, links) = (shim::i(node.size), shim::i(node.links));
        let named = names.get(&ino).map_or(0, |v| v.len() as i64);
        if node.is_dir() {
            if ino != ROOT_INO && named != 1 {
                bad.push(format!("directory {ino}: named {named} times"));
            }
            if ino == ROOT_INO && named != 0 {
                bad.push(String::from("the root has a name"));
            }
            let want = 2 + subdirs.get(&ino).copied().unwrap_or(0);
            if links != want {
                bad.push(format!("directory {ino}: {links} links, should be {want}"));
            }
            let want = 2 + counts.get(&ino).copied().unwrap_or(0);
            if size != want {
                bad.push(format!("directory {ino}: size {size}, should be {want}"));
            }
            if extents.contains_key(&ino) {
                bad.push(format!("directory {ino}: has data blocks"));
            }
        } else if links != named {
            bad.push(format!("file {ino}: {links} links, named {named} times"));
        }
    }
    // Reachable from the root, going down.
    let mut seen = BTreeSet::from([ROOT_INO]);
    let mut todo = alloc::vec![ROOT_INO];
    while let Some(dir) = todo.pop() {
        for (d, _, ino, _) in &entries {
            if *d == dir && seen.insert(*ino) && inodes.get(ino).is_some_and(Inode::is_dir) {
                todo.push(*ino);
            }
        }
    }
    for ino in inodes.keys() {
        if !seen.contains(ino) {
            bad.push(format!("inode {ino}: not reachable from the root"));
        }
    }

    // Inline data: a regular file's alone, of ceil(size / 3) words.
    for (ino, &words) in &inline {
        let Some(node) = inodes.get(ino) else {
            bad.push(format!("inline data of inode {ino}, which is not there"));
            continue;
        };
        if node.is_dir() {
            bad.push(format!("directory {ino}: has inline data"));
            continue;
        }
        let size = shim::i(node.size);
        if shim::i(node.typ) != T_FILE {
            continue; // its type is reported already
        }
        if size > INLINE_MAX {
            bad.push(format!("file {ino}: inline, but its size {size} is past {INLINE_MAX}"));
        } else {
            let want = (size + 2) / 3;
            if words as i64 != want {
                bad.push(format!("file {ino}: {words} words inline for size {size}, should be {want}"));
            }
        }
        if extents.contains_key(ino) {
            bad.push(format!("file {ino}: both inline data and extents"));
        }
    }

    // Extents.
    for (ino, list) in &extents {
        let Some(node) = inodes.get(ino) else {
            bad.push(format!("extents of inode {ino}, which is not there"));
            continue;
        };
        let blocks = (shim::i(node.size) + PAGE - 1) / PAGE;
        let mut prev_end = 0;
        for &(end, _, len) in list {
            if len < 1 || end - len < prev_end {
                bad.push(format!("file {ino}: extents overlap"));
            }
            if end > blocks {
                bad.push(format!("file {ino}: a block past its size"));
            }
            prev_end = end;
        }
    }
    bad
}
