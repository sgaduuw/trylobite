//! The filesystem as a whole: the superblock, which blocks are in use,
//! and transactions. The tree is in tree.rs, inodes, directories and
//! files in ops.rs.
//!
//! Which blocks are in use is not on the disk: [`Fs::mount`] works it
//! out by walking the tree, which owns every block but the superblock
//! and the boot record's. While a call runs, blocks it allocates are
//! *fresh* (nothing on the disk points to them, so they may change in
//! place and be written at any time) and blocks it stops using are
//! *freed*, but stay in use until the commit, since the tree on the disk
//! still points to them.

use crate::bits::Bits;
use crate::layout::*;
use crate::node;
use crate::store::{Slot, Store};
use crate::Result;

/// A time: seconds since 1970-01-01 UTC and nanoseconds.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct Time {
    pub secs: i64,
    pub nanos: i64,
}

/// An inode's record, as INODE_WORDS words.
#[derive(Clone, Copy, PartialEq, Eq, Debug, Default)]
pub struct Inode {
    pub ino: i64,
    pub typ: i64,
    pub mode: i64,
    pub uid: i64,
    pub gid: i64,
    pub links: i64,
    pub size: i64,
    pub atime: Time,
    pub mtime: Time,
    pub ctime: Time,
    pub btime: Time,
    pub parent: i64,
}

impl Inode {
    pub fn is_dir(&self) -> bool {
        self.typ == T_DIR
    }

    pub fn to_words(&self) -> [i64; INODE_WORDS as usize] {
        let mut w = [0; INODE_WORDS as usize];
        w[IN_TYPE as usize] = self.typ;
        w[IN_MODE as usize] = self.mode;
        w[IN_UID as usize] = self.uid;
        w[IN_GID as usize] = self.gid;
        w[IN_LINKS as usize] = self.links;
        w[IN_SIZE as usize] = self.size;
        for (at, t) in [
            (IN_ATIME, self.atime),
            (IN_MTIME, self.mtime),
            (IN_CTIME, self.ctime),
            (IN_BTIME, self.btime),
        ] {
            w[at as usize] = t.secs;
            w[at as usize + 1] = t.nanos;
        }
        w[IN_PARENT as usize] = self.parent;
        w
    }

    pub fn from_words(ino: i64, w: &[i64]) -> Inode {
        let t = |at: i64| Time { secs: w[at as usize], nanos: w[at as usize + 1] };
        Inode {
            ino,
            typ: w[IN_TYPE as usize],
            mode: w[IN_MODE as usize],
            uid: w[IN_UID as usize],
            gid: w[IN_GID as usize],
            links: w[IN_LINKS as usize],
            size: w[IN_SIZE as usize],
            atime: t(IN_ATIME),
            mtime: t(IN_MTIME),
            ctime: t(IN_CTIME),
            btime: t(IN_BTIME),
            parent: w[IN_PARENT as usize],
        }
    }
}

/// An entry of the superblock's root table: a tree and where it came
/// from. Entry 0 is the live filesystem; the table has room for more
/// (snapshots, transactions, subvolumes), and entries never move, so
/// `origin` names one for good.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Root {
    /// RT_NONE or RT_LIVE.
    pub kind: i64,
    /// The tree's root node.
    pub root: i64,
    /// That node's sum.
    pub sum: i64,
    /// The index of the entry it was made from.
    pub origin: i64,
    /// The commit it was made at.
    pub base: i64,
    /// The inode it is attached to.
    pub attach: i64,
    pub made: Time,
    /// Who made it.
    pub owner: i64,
    /// Its name, packed as a directory entry's is.
    pub name: [i64; NAME_WORDS as usize],
}

impl Root {
    pub const EMPTY: Root = Root {
        kind: RT_NONE,
        root: 0,
        sum: 0,
        origin: 0,
        base: 0,
        attach: 0,
        made: Time { secs: 0, nanos: 0 },
        owner: 0,
        name: [0; NAME_WORDS as usize],
    };

    /// Word `k` of the entry, as the disk has it.
    fn word(&self, k: i64) -> i64 {
        const NANOS: i64 = RT_TIME + 1;
        match k {
            RT_KIND => self.kind,
            RT_ROOT => self.root,
            RT_SUM => self.sum,
            RT_ORIGIN => self.origin,
            RT_BASE => self.base,
            RT_ATTACH => self.attach,
            RT_TIME => self.made.secs,
            NANOS => self.made.nanos,
            RT_OWNER => self.owner,
            _ => self.name[(k - RT_NAME) as usize],
        }
    }

    /// Set word `k` of the entry.
    fn set_word(&mut self, k: i64, w: i64) {
        const NANOS: i64 = RT_TIME + 1;
        match k {
            RT_KIND => self.kind = w,
            RT_ROOT => self.root = w,
            RT_SUM => self.sum = w,
            RT_ORIGIN => self.origin = w,
            RT_BASE => self.base = w,
            RT_ATTACH => self.attach = w,
            RT_TIME => self.made.secs = w,
            NANOS => self.made.nanos = w,
            RT_OWNER => self.owner = w,
            _ => self.name[(k - RT_NAME) as usize] = w,
        }
    }
}

/// The root table entry whose first word is word `at` of slot `s`.
pub(crate) fn read_root<S: Store>(st: &S, s: Slot, at: usize) -> Root {
    let mut r = Root::EMPTY;
    for k in 0..RT_WORDS {
        r.set_word(k, st.word(s, at + k as usize));
    }
    r
}

/// Write `r` as the root table entry whose first word is word `at` of
/// slot `s`.
pub(crate) fn write_root<S: Store>(st: &mut S, s: Slot, at: usize, r: &Root) {
    for k in 0..RT_WORDS {
        st.set_word(s, at + k as usize, r.word(k));
    }
}

/// detrytus' boot record (its docs/platform.md, Booting from a disk):
/// the blocks holding the kernel's image, the page the boot ROM loads
/// the first into and where it starts. Every superblock carries it, in
/// words 3 to 7 (BOOT_MAGIC first), so a disk boots from either.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Boot {
    pub first: i64,
    pub count: i64,
    pub page: i64,
    pub entry: i64,
}

/// The boot record in words 3 to 7 of superblock slot `s`, if word 3 is
/// BOOT_MAGIC.
fn read_boot<S: Store>(st: &S, s: Slot) -> Option<Boot> {
    if st.word(s, word_of(FS_HEAD_BOOT)) != BOOT_MAGIC {
        return None;
    }
    Some(Boot {
        first: st.word(s, word_of(BOOT_FIRST)),
        count: st.word(s, word_of(BOOT_COUNT)),
        page: st.word(s, word_of(BOOT_PAGE)),
        entry: st.word(s, word_of(BOOT_ENTRY)),
    })
}

/// The superblock's fields that change, as one call left them. The
/// root is the live entry's.
#[derive(Clone, Copy)]
struct Head {
    next_ino: i64,
    inodes: i64,
    boot: Option<Boot>,
}

pub struct Fs<S: Store> {
    pub store: S,
    /// Whether the disk holds a filesystem this crate can read, as far as
    /// [`Fs::mount`] found.
    pub mounted: bool,
    /// Blocks in the filesystem.
    pub blocks: i64,
    /// The live tree's root node as this call has it.
    pub root: i64,
    /// The root table's live entry as the last commit wrote it, its root
    /// included: what an abort goes back to.
    pub live: Root,
    pub seq: i64,
    pub next_ino: i64,
    pub inodes: i64,
    /// The boot record this call has: what the next commit writes.
    pub boot: Option<Boot>,
    /// The time this call happens at: what it stamps on what it changes.
    pub now: Time,
    /// Who this call is for, the owner and group of what it makes: the
    /// file server's caller (root, 0 and 0, for the host's tool).
    pub owner: (i64, i64),
    committed: Head,
    pub(crate) used: Bits,
    pub(crate) fresh: Bits,
    pub(crate) freed: Bits,
    /// Where the next allocation looks first.
    rotor: i64,
    /// The inodes iget last read or iput last wrote, and the extents
    /// bmap last found: (inode, first file block, blocks, first disk
    /// block), CACHED of each, the oldest replaced. A file read a few
    /// trytes at a time asks for both again and again, and so do two
    /// read at once; a change to a record forgets what they hold of it.
    pub(crate) icache: [Option<Inode>; CACHED],
    pub(crate) ecache: [Option<(i64, i64, i64, i64)>; CACHED],
    pub(crate) inext: usize,
    pub(crate) enext: usize,
}

pub(crate) const CACHED: usize = 4;

/// A superblock word's index from its offset from the block's centre.
pub(crate) const fn word_of(offset: i64) -> usize {
    ((offset - BLOCK_W0) / 3) as usize
}

impl<S: Store> Fs<S> {
    pub const fn new(store: S) -> Self {
        let none = Head { next_ino: 0, inodes: 0, boot: None };
        Fs {
            store,
            mounted: false,
            blocks: 0,
            root: 0,
            live: Root::EMPTY,
            seq: 0,
            next_ino: 0,
            inodes: 0,
            boot: None,
            now: Time { secs: 0, nanos: 0 },
            owner: (0, 0),
            committed: none,
            used: Bits::new(),
            fresh: Bits::new(),
            freed: Bits::new(),
            rotor: 1,
            icache: [None; CACHED],
            ecache: [None; CACHED],
            inext: 0,
            enext: 0,
        }
    }

    /// Make an `Fs` whose memory was all zeros what [`Fs::new`] makes,
    /// its store aside: for a program that keeps it in pages it maps (the
    /// file server's heap) rather than in its image, where its bit sets
    /// would take thousands of trytes of zeros.
    pub fn reset(&mut self) {
        self.mounted = false;
        self.blocks = 0;
        self.root = 0;
        self.live = Root::EMPTY;
        self.seq = 0;
        self.next_ino = 0;
        self.inodes = 0;
        self.boot = None;
        self.now = Time { secs: 0, nanos: 0 };
        self.owner = (0, 0);
        self.committed = Head { next_ino: 0, inodes: 0, boot: None };
        self.used.empty();
        self.fresh.empty();
        self.freed.empty();
        self.rotor = 1;
        self.forget_cached();
        self.inext = 0;
        self.enext = 0;
    }

    /// Make a new, empty filesystem of `blocks` blocks on the store's
    /// disk: a superblock, a root directory and a leaf holding it. The
    /// boot record is left as it was.
    pub fn format(&mut self, blocks: i64) -> Result<()> {
        if !(2..=FS_MAX_BLOCKS).contains(&blocks) {
            return Err(E_INVAL);
        }
        self.used.empty();
        self.fresh.empty();
        self.freed.empty();
        self.blocks = blocks;
        self.seq = 0;
        self.used.set(0);
        let s = self.store.load(0)?;
        self.boot = read_boot(&self.store, s);
        // A new superblock: whatever was there before goes, and the
        // commit below writes the boot record back.
        for i in 0..BLOCK_WORDS as usize {
            if self.store.word(s, i) != 0 {
                self.store.set_word(s, i, 0);
            }
        }
        self.mark_boot()?;
        let leaf = self.alloc_node()?;
        let s = self.store.zero(leaf)?;
        node::init(&mut self.store, s, 0);
        self.root = leaf;
        // No tree is committed yet: the commit below fills in the root.
        self.live = Root {
            kind: RT_LIVE,
            attach: ROOT_INO,
            made: self.now,
            owner: self.owner.0,
            ..Root::EMPTY
        };
        self.next_ino = ROOT_INO;
        self.inodes = 0;
        self.committed = Head { next_ino: ROOT_INO, inodes: 0, boot: self.boot };
        self.mounted = true;
        let ino = self.new_inode(T_DIR, MODE_DIR, ROOT_INO)?;
        debug_assert_eq!(ino.ino, ROOT_INO);
        self.commit()
    }

    /// Read the superblock and walk the tree, to learn which blocks are
    /// in use: E_NOFS if the disk holds no filesystem of this version,
    /// E_IO if what it holds is damaged. A root table entry of a kind
    /// this version does not know is E_NOFS too: a newer version wrote
    /// it, and half reading its disk could write over what it meant.
    pub fn mount(&mut self) -> Result<()> {
        self.mounted = false;
        self.forget_cached();
        self.used.empty();
        self.fresh.empty();
        self.freed.empty();
        let s = self.store.load(0).map_err(|e| if e == E_NOMEM { e } else { E_NOFS })?;
        let st = &self.store;
        if st.word(s, word_of(FS_HEAD_MAGIC)) != FS_MAGIC
            || st.word(s, word_of(FS_HEAD_VERSION)) != FS_VERSION
        {
            return Err(E_NOFS);
        }
        if st.word(s, SB_SUM as usize) != st.sum_words(s, SB_WORDS as usize, SB_SUM as usize) {
            return Err(E_IO);
        }
        // Only the live entry is in use in this version.
        for i in 1..ROOT_MAX {
            if st.word(s, (SB_TABLE + i * RT_WORDS + RT_KIND) as usize) != RT_NONE {
                return Err(E_NOFS);
            }
        }
        self.live = read_root(st, s, SB_TABLE as usize);
        self.blocks = st.word(s, word_of(FS_HEAD_BLOCKS));
        self.root = self.live.root;
        self.seq = st.word(s, SB_SEQ as usize);
        self.next_ino = st.word(s, SB_NEXT_INO as usize);
        self.inodes = st.word(s, SB_INODES as usize);
        self.boot = read_boot(st, s);
        if self.live.kind != RT_LIVE
            || !(2..=FS_MAX_BLOCKS).contains(&self.blocks)
            || !self.in_range(self.root)
        {
            return Err(E_IO);
        }
        self.used.set(0);
        self.mark_boot()?;
        self.walk(self.root, -1)?;
        self.committed = Head { next_ino: self.next_ino, inodes: self.inodes, boot: self.boot };
        self.mounted = true;
        Ok(())
    }

    /// Mark the boot record's blocks in use: E_IO if it names a
    /// superblock or a block past the disk's end.
    fn mark_boot(&mut self) -> Result<()> {
        let Some(Boot { first, count: n, .. }) = self.boot else {
            return Ok(());
        };
        if first < FS_SUPERS || n < 1 || first + n > self.blocks {
            return Err(E_IO);
        }
        for b in first..first + n {
            self.used.set(b);
        }
        Ok(())
    }

    fn in_range(&self, b: i64) -> bool {
        0 < b && b < self.blocks
    }

    /// Mark node `b` and everything under it in use: E_IO for a node that
    /// is damaged, at the wrong level (`level`, or any at the root: -1),
    /// or a block used twice.
    fn walk(&mut self, b: i64, level: i64) -> Result<()> {
        if !self.in_range(b) || self.used.has(b) {
            return Err(E_IO);
        }
        self.used.set(b);
        let s = self.node(b)?;
        let here = node::level(&self.store, s);
        if (level >= 0 && here != level) || !(0..crate::tree::DEPTH as i64).contains(&here) {
            return Err(E_IO); // and so the walk goes at most DEPTH deep
        }
        let n = node::count(&self.store, s);
        let mut pos = node::ITEMS;
        for _ in 0..n {
            let s = self.node(b)?; // the walk below may have moved it
            let next = pos + node::size(&self.store, s, pos);
            if here > 0 {
                let child = node::value(&self.store, s, pos, 0);
                self.walk(child, here - 1)?;
            } else if node::klen(&self.store, s, pos) == 3
                && self.store.word(s, pos + IT_KEY as usize + 1) == K_EXTENT
            {
                let start = node::value(&self.store, s, pos, EX_START as usize);
                let len = node::value(&self.store, s, pos, EX_LEN as usize);
                if len < 1 || !self.in_range(start) || !self.in_range(start + len - 1) {
                    return Err(E_IO);
                }
                for d in start..start + len {
                    if self.used.has(d) {
                        return Err(E_IO);
                    }
                    self.used.set(d);
                }
            }
            pos = next;
        }
        Ok(())
    }

    /// Node `b`'s slot, its sum checked if it was just read.
    pub fn node(&mut self, b: i64) -> Result<usize> {
        let s = self.store.load(b)?;
        if !self.store.checked(s) {
            node::verify(&self.store, s)?;
            self.store.set_checked(s);
            self.store.set_node(s);
        }
        Ok(s)
    }

    /// A free block, fresh: one after `near` if there is one, else the
    /// first free one. E_NOSPC if there are none.
    pub fn alloc(&mut self, near: i64) -> Result<i64> {
        let from = if self.in_range(near) { near } else { self.rotor };
        let b = match self.used.first_clear(from, self.blocks) {
            Some(b) => b,
            None => self.used.first_clear(1, from).ok_or(E_NOSPC)?,
        };
        self.used.set(b);
        self.fresh.set(b);
        self.rotor = b + 1;
        Ok(b)
    }

    /// A free block for a node of the tree, fresh: the last free one.
    /// Nodes are taken from the end of the disk and data from the start,
    /// so that copying a node at every change does not scatter free
    /// blocks among a file's, and the free space between stays in one
    /// run. E_NOSPC if there are none.
    pub fn alloc_node(&mut self) -> Result<i64> {
        let b = self.used.last_clear(1, self.blocks).ok_or(E_NOSPC)?;
        self.used.set(b);
        self.fresh.set(b);
        Ok(b)
    }

    /// Block `b` if it is free, fresh: for growing an extent in place.
    pub fn alloc_at(&mut self, b: i64) -> bool {
        if !self.in_range(b) || self.used.has(b) {
            return false;
        }
        self.used.set(b);
        self.fresh.set(b);
        true
    }

    /// Stop using block `b`: at once if it is fresh, else at the commit.
    pub fn release(&mut self, b: i64) {
        if self.fresh.has(b) {
            self.fresh.clear(b);
            self.used.clear(b);
            self.store.forget(b);
        } else {
            self.freed.set(b);
        }
    }

    pub fn is_fresh(&self, b: i64) -> bool {
        self.fresh.has(b)
    }

    /// Node `b`, ready to change: itself if it is fresh, else a copy in a
    /// fresh block, `b` to be freed at the commit. The block it is in
    /// now.
    pub fn cow(&mut self, b: i64) -> Result<i64> {
        if self.fresh.has(b) {
            return Ok(b);
        }
        let s = self.node(b)?;
        let nb = self.alloc_node()?;
        let s = self.store.copy_to(s, nb)?;
        self.store.set_node(s);
        self.freed.set(b);
        Ok(nb)
    }

    /// Whether this call has changed anything.
    pub fn changed(&self) -> bool {
        !self.fresh.is_empty()
            || !self.freed.is_empty()
            || self.root != self.live.root
            || self.next_ino != self.committed.next_ino
            || self.inodes != self.committed.inodes
            || self.boot != self.committed.boot
    }

    /// Put what this call did on the disk: every changed block, then the
    /// superblock naming the new root. Then the blocks the old tree used
    /// are free. E_IO if the disk refused, after which the filesystem
    /// must be mounted again.
    pub fn commit(&mut self) -> Result<()> {
        if !self.changed() {
            return Ok(());
        }
        let seq = self.seq + 1;
        self.store.set_seq(seq);
        let s = self.store.load(0)?;
        // The live entry changes in place (a Root is costly to copy in the
        // file server), and goes back if the disk refuses. The root
        // node's sum is not recorded yet: RT_SUM is 0.
        let was = (self.live.root, self.live.sum);
        self.live.root = self.root;
        self.live.sum = 0;
        let st = &mut self.store;
        st.set_word(s, word_of(FS_HEAD_MAGIC), FS_MAGIC);
        st.set_word(s, word_of(FS_HEAD_VERSION), FS_VERSION);
        st.set_word(s, word_of(FS_HEAD_BLOCKS), self.blocks);
        // The boot record's words, and word 8 after them, which stays 0.
        const MAGIC: usize = word_of(FS_HEAD_BOOT);
        const FIRST: usize = word_of(BOOT_FIRST);
        const COUNT: usize = word_of(BOOT_COUNT);
        const ONTO: usize = word_of(BOOT_PAGE);
        const ENTRY: usize = word_of(BOOT_ENTRY);
        for i in MAGIC..=ENTRY + 1 {
            let w = match &self.boot {
                None => 0,
                Some(b) => match i {
                    MAGIC => BOOT_MAGIC,
                    FIRST => b.first,
                    COUNT => b.count,
                    ONTO => b.page,
                    ENTRY => b.entry,
                    _ => 0,
                },
            };
            st.set_word(s, i, w);
        }
        write_root(st, s, SB_TABLE as usize, &self.live);
        for i in (SB_TABLE + RT_WORDS) as usize..SB_WORDS as usize {
            st.set_word(s, i, 0);
        }
        st.set_word(s, SB_SEQ as usize, seq);
        st.set_word(s, SB_NEXT_INO as usize, self.next_ino);
        st.set_word(s, SB_INODES as usize, self.inodes);
        let sum = st.sum_words(s, SB_WORDS as usize, SB_SUM as usize);
        st.set_word(s, SB_SUM as usize, sum);
        if let Err(e) = self.store.flush() {
            self.mounted = false;
            self.store.discard();
            (self.live.root, self.live.sum) = was;
            return Err(e);
        }
        self.seq = seq;
        self.used.remove_all(&self.freed);
        self.freed.empty();
        self.fresh.empty();
        self.committed = Head { next_ino: self.next_ino, inodes: self.inodes, boot: self.boot };
        Ok(())
    }

    /// Forget what this call did: the disk still holds the tree as the
    /// last commit left it.
    pub fn abort(&mut self) {
        self.forget_cached();
        self.store.discard();
        self.used.remove_all(&self.fresh);
        self.fresh.empty();
        self.freed.empty();
        self.root = self.live.root;
        self.next_ino = self.committed.next_ino;
        self.inodes = self.committed.inodes;
        self.boot = self.committed.boot;
    }

    /// Forget what the caches hold of the record of key `k`, which is
    /// changing: an inode's own record, or a file's extents.
    pub(crate) fn forget_for(&mut self, k: &crate::Key) {
        let ino = k.ino();
        match k.kind() {
            K_INODE => {
                for c in self.icache.iter_mut() {
                    if matches!(c, Some(n) if n.ino == ino) {
                        *c = None;
                    }
                }
            }
            K_EXTENT => {
                for c in self.ecache.iter_mut() {
                    if matches!(c, Some(e) if e.0 == ino) {
                        *c = None;
                    }
                }
            }
            _ => {}
        }
    }

    /// Forget every inode and extent cached: the tree is not what it was.
    pub(crate) fn forget_cached(&mut self) {
        self.icache = [None; CACHED];
        self.ecache = [None; CACHED];
    }

    pub(crate) fn cache_inode(&mut self, node: &Inode) {
        let k = match self.icache.iter().position(|c| c.is_some_and(|c| c.ino == node.ino)) {
            Some(k) => k,
            None => {
                self.inext = (self.inext + 1) % CACHED;
                self.inext
            }
        };
        self.icache[k] = Some(*node);
    }

    pub(crate) fn cache_extent(&mut self, e: (i64, i64, i64, i64)) {
        self.enext = (self.enext + 1) % CACHED;
        self.ecache[self.enext] = Some(e);
    }

    /// How many blocks are free, counting those this call freed as used.
    pub fn free_blocks(&self) -> i64 {
        self.blocks - self.used.count(self.blocks)
    }

    /// Whether block `b` is in use.
    pub fn in_use(&self, b: i64) -> bool {
        self.used.has(b)
    }
}
