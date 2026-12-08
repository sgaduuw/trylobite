//! The filesystem as a whole: the superblock, which blocks are in use,
//! and transactions. The tree is in tree.rs, inodes, directories and
//! files in ops.rs.
//!
//! Blocks 0 to FS_SUPERS - 1 are superblocks, written in turn: commit n
//! writes block n & 1 ([`super_block`]), so the one before stays whole
//! on the disk while the next is written, and a superblock is sound only
//! in the block its commit's parity names, which makes two sound ones of
//! one commit impossible. [`Fs::mount`] takes the newer sound one, and
//! the other when the newer one's tree is damaged.
//!
//! Which blocks are in use is not on the disk: [`Fs::mount`] works it
//! out by walking the tree, which owns every block but the superblocks
//! and the boot record's. While a call runs, blocks it allocates are
//! *fresh* (nothing on the disk points to them, so they may change in
//! place and be written at any time) and blocks it stops using are
//! *freed*, but stay in use until the commit, since the tree on the disk
//! still points to them. They stay in use one commit more, *held*: the
//! older superblock names the tree they are in until the next commit
//! writes over it, and a fallback to it needs that tree whole. The
//! exception is a release ([`Fs::settle`]): when a commit has left more
//! held than is free beyond the reserve, the next call that may change
//! the filesystem first commits nothing, both superblocks name one tree,
//! and the held blocks are free. Mount
//! rebuilds the hold by walking the older superblock's tree past the
//! blocks the newer one shares, and holds the blocks the older one's
//! boot record alone names.

use trynum::Word;

use crate::bits::Bits;
use crate::extent::{Extent, ExtentHead, extent_ok};
use crate::layout::*;
use crate::consts::{E_INVAL, E_IO, E_NOFS, E_NOMEM, E_NOSPC};
use crate::node;
use crate::shim;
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

    pub fn from_words(ino: i64, v: &[Word]) -> Inode {
        let w = |at: usize| shim::i(v[at]);
        let t = |at: i64| Time { secs: w(at as usize), nanos: w(at as usize + 1) };
        Inode {
            ino,
            typ: w(IN_TYPE as usize),
            mode: w(IN_MODE as usize),
            uid: w(IN_UID as usize),
            gid: w(IN_GID as usize),
            links: w(IN_LINKS as usize),
            size: w(IN_SIZE as usize),
            atime: t(IN_ATIME),
            mtime: t(IN_MTIME),
            ctime: t(IN_CTIME),
            btime: t(IN_BTIME),
            parent: w(IN_PARENT as usize),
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
        r.set_word(k, shim::i(st.word(s, at + k as usize)));
    }
    r
}

/// Write `r` as the root table entry whose first word is word `at` of
/// slot `s`.
pub(crate) fn write_root<S: Store>(st: &mut S, s: Slot, at: usize, r: &Root) {
    for k in 0..RT_WORDS {
        st.set_word(s, at + k as usize, shim::w(r.word(k)));
    }
}

/// detrytus' boot record (its docs/platform.md, Booting from a disk):
/// the blocks holding the kernel's image, the page the boot ROM loads
/// the first into and where it starts. The boot ROM reads block 0's
/// alone, but every superblock carries it, in words 3 to 7 (BOOT_MAGIC
/// first), so that it survives whichever superblock mounts and is
/// written forward: a damaged block 0 mounts from block 1 with the
/// kernel's blocks still in use, and the next commit rewrites block 0.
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
    if shim::i(st.word(s, word_of(FS_HEAD_BOOT))) != BOOT_MAGIC {
        return None;
    }
    Some(Boot {
        first: shim::i(st.word(s, word_of(BOOT_FIRST))),
        count: shim::i(st.word(s, word_of(BOOT_COUNT))),
        page: shim::i(st.word(s, word_of(BOOT_PAGE))),
        entry: shim::i(st.word(s, word_of(BOOT_ENTRY))),
    })
}

/// Whether a boot record names blocks a disk of `blocks` blocks can
/// give it: at least one, none a superblock, none past the end.
fn boot_fits(boot: &Option<Boot>, blocks: i64) -> bool {
    match boot {
        None => true,
        Some(b) => b.first >= FS_SUPERS && b.count >= 1 && b.first + b.count <= blocks,
    }
}

/// The superblock commit `seq` is written to: the one place its parity
/// is worked out (a `%` on a word would be a helper call).
const fn super_block(seq: i64) -> i64 {
    seq & 1
}

/// What one superblock holds, as [`Fs::mount`] found it.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Super {
    /// No superblock of this version: no FS_MAGIC, or another FS_VERSION.
    Missing,
    /// A wrong sum, parity, block count, root, boot record or entry 0.
    Damaged,
    /// A root table entry of a kind this version does not read.
    Newer,
    /// Sound, of that commit.
    Good(i64),
    /// Sound, of that commit, its tree damaged.
    TreeDamaged(i64),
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
    /// What [`Fs::mount`] found in each superblock, and Good for one a
    /// commit has written since. Good for one not mounted means its tree
    /// walked whole: the fallback to it is there.
    pub supers: [Super; FS_SUPERS as usize],
    /// The superblock holding the state this Fs has: the one
    /// [`Fs::mount`] took, then the one each commit writes, which a mount
    /// afresh would take.
    pub super_used: usize,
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
    /// Blocks the older superblock's tree uses and the newer one does not,
    /// in `used` too, so that nothing is put there before the next commit
    /// makes that tree no superblock's.
    pub(crate) held: Bits,
    /// Where the next allocation looks first.
    rotor: i64,
    /// Whether this call may take the reserve's blocks
    /// ([`Fs::reserve`]): only a call that frees space or moves an access
    /// time opens it.
    pub(crate) reserve_open: bool,
    /// The inodes iget last read or iput last wrote, and the extents
    /// bmap last found, their sums with them, CACHED of each, the oldest
    /// replaced. A file read a few trytes at a time asks for both again
    /// and again, and so do two read at once, and a file read through
    /// asks for each block's sum once; a change to a record forgets what
    /// they hold of it.
    pub(crate) icache: [Option<Inode>; CACHED],
    pub(crate) ecache: [Option<CachedExtent>; CACHED],
    pub(crate) inext: usize,
    pub(crate) enext: usize,
    /// Where read_at last found inline values: (inode, leaf block, first
    /// word of the value in it, words, generation), CACHED of them, the
    /// oldest replaced, so that a repeat read of a small file loads its
    /// leaf alone, as a cached block's read loads its block (crate::inline).
    pub(crate) vcache: [Option<(i64, i64, usize, usize, i64)>; CACHED],
    pub(crate) vnext: usize,
    /// Where the last search in a leaf ended (`Fs::find_in`): (leaf
    /// block, the item's position, generation). The next search in that
    /// leaf starts there when its key is no less than the item's, as long
    /// as the tree has not changed; only a leaf not fresh is remembered.
    pub(crate) cursor: Option<(i64, usize, i64)>,
    /// Moves on at every change to the tree ([`Fs::forget_for`]). A
    /// place in the tree is good only at the generation it was found at:
    /// any change may move every value in a leaf, or split it, and asking
    /// which did is the reasoning this spares.
    pub(crate) generation: i64,
    /// The last block whose sum did not match, a node's or a file's data:
    /// NO_BLOCK (0, a superblock, never either) when nothing is wrong.
    /// The file server logs it, and sets it back.
    pub bad_block: i64,
}

pub(crate) const CACHED: usize = 4;

/// An extent bmap found, as [`Fs::ecache`] keeps it: its inode, its first
/// file block, and itself, every block's sum with it, so that a block of
/// it read for the first time is checked with no lookup of its sum.
#[derive(Clone, Copy)]
pub(crate) struct CachedExtent {
    pub ino: i64,
    pub first: i64,
    pub e: Extent,
}

/// A superblock word's index from its offset from the block's centre.
pub(crate) const fn word_of(offset: i64) -> usize {
    ((offset - BLOCK_W0) / 3) as usize
}

impl<S: Store> Fs<S> {
    pub const fn new(store: S) -> Self {
        let none = Head { next_ino: 0, inodes: 0, boot: None };
        Fs {
            store,
            supers: [Super::Missing; FS_SUPERS as usize],
            super_used: 0,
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
            held: Bits::new(),
            rotor: FS_SUPERS,
            reserve_open: false,
            icache: [None; CACHED],
            ecache: [None; CACHED],
            inext: 0,
            enext: 0,
            vcache: [None; CACHED],
            vnext: 0,
            cursor: None,
            generation: 0,
            bad_block: NO_BLOCK,
        }
    }

    /// Make an `Fs` whose memory was all zeros what [`Fs::new`] makes,
    /// its store aside: for a program that keeps it in pages it maps (the
    /// file server's heap) rather than in its image, where its bit sets
    /// would take thousands of trytes of zeros.
    pub fn reset(&mut self) {
        self.supers = [Super::Missing; FS_SUPERS as usize];
        self.super_used = 0;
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
        self.held.empty();
        self.rotor = FS_SUPERS;
        self.reserve_open = false;
        self.forget_cached();
        self.inext = 0;
        self.enext = 0;
        self.vnext = 0;
        self.generation = 0;
        self.bad_block = NO_BLOCK;
    }

    /// Blocks only a call that frees space or moves an access time may
    /// take: [`RESERVE_BLOCKS`], or a share of a small disk
    /// ([`RESERVE_SHARE`]), none below that many blocks. u32 division,
    /// the machine's own, as `statfs` does it.
    pub fn reserve(&self) -> i64 {
        RESERVE_BLOCKS.min((self.blocks as u32 / RESERVE_SHARE as u32) as i64)
    }

    /// Make a new, empty filesystem of `blocks` blocks on the store's
    /// disk: two superblocks, a root directory and a leaf holding it.
    /// The boot record block 0 had is kept, and written into both.
    pub fn format(&mut self, blocks: i64) -> Result<()> {
        if !(FS_SUPERS + 1..=FS_MAX_BLOCKS).contains(&blocks) {
            return Err(E_INVAL);
        }
        self.used.empty();
        self.fresh.empty();
        self.freed.empty();
        self.held.empty();
        self.blocks = blocks;
        self.rotor = FS_SUPERS; // an Fs may have had a bigger disk
        self.seq = 0;
        self.mark_supers();
        // Block 0's record, as the boot ROM reads it. Whatever else the
        // superblocks held goes: each commit writes its superblock whole.
        let s = self.store.load(Word::ZERO)?;
        self.boot = read_boot(&self.store, s);
        if !boot_fits(&self.boot, blocks) {
            return Err(E_IO);
        }
        self.mark_boot();
        let leaf = self.alloc_node()?;
        let s = self.store.zero(shim::w(leaf))?;
        node::init(&mut self.store, s, Word::ZERO);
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
        // Commits 1 and 2: block 1, then block 0, both naming this tree.
        self.commit_both()
    }

    /// Read the superblocks and walk the tree of the newest sound one,
    /// to learn which blocks are in use; if that tree is damaged, the
    /// other's. Then the other sound one's tree, to hold the blocks it
    /// alone uses ([`Fs::hold_older`]). E_NOFS if neither superblock is
    /// of this version, or if either holds a root table entry of a kind
    /// this version does not know: a newer version wrote it, and half
    /// reading its disk, or falling back to the older superblock, could
    /// write over what it meant. E_IO if no superblock is sound or every
    /// sound one's tree is damaged; the fields are then the newest sound
    /// one's, `root` and `live` together, for a checker to walk and
    /// compare. Mounting writes nothing. [`Fs::supers`] says
    /// what each held.
    pub fn mount(&mut self) -> Result<()> {
        self.mounted = false;
        self.forget_cached();
        self.rotor = FS_SUPERS; // the disk may be smaller than the last
        // matches!, not ==: the derived comparison is a function the
        // file server would carry for these two tests alone.
        let (mut missing, mut newer) = (true, false);
        for b in 0..FS_SUPERS as usize {
            let found = self.read_super(b as i64)?;
            self.supers[b] = found;
            missing &= matches!(found, Super::Missing);
            newer |= matches!(found, Super::Newer);
        }
        if newer {
            return Err(E_NOFS);
        }
        let mut newest = None;
        loop {
            // The sound superblock of the highest commit not yet tried: a
            // damaged tree makes it TreeDamaged, so it is tried once.
            let mut best = None;
            for (b, &found) in self.supers.iter().enumerate() {
                if let Super::Good(seq) = found {
                    if best.is_none_or(|(_, most)| seq > most) {
                        best = Some((b, seq));
                    }
                }
            }
            let Some((b, seq)) = best else { break };
            self.used.empty();
            self.fresh.empty();
            self.freed.empty();
            self.held.empty();
            self.take_super(b as i64)?;
            newest = newest.or(Some(b));
            self.mark_supers();
            self.mark_boot();
            match self.walk(self.root, -1, self.live.sum, false) {
                Ok(()) => {
                    self.super_used = b;
                    self.committed = Head { next_ino: self.next_ino, inodes: self.inodes, boot: self.boot };
                    self.hold_older(b)?;
                    self.mounted = true;
                    return Ok(());
                }
                Err(E_IO) => self.supers[b] = Super::TreeDamaged(seq),
                Err(e) => return Err(e),
            }
        }
        // The newest sound superblock's fields whole, not the last one
        // tried: a checker compares its root with its root table entry.
        match newest {
            Some(b) => self.take_super(b as i64)?,
            None => (self.root, self.live.root) = (0, 0),
        }
        Err(if missing { E_NOFS } else { E_IO })
    }

    /// Hold the blocks the tree of each sound superblock but `mounted`
    /// uses alone, walking it past the blocks the mounted tree shares,
    /// and those its boot record alone names: a commit that moved the
    /// boot record held the old kernel's blocks, and when the older
    /// superblock is block 0 the boot ROM still loads them. One whose
    /// tree is damaged becomes TreeDamaged, and what it held stays held:
    /// holding too much is harmless. So a superblock not mounted that
    /// stays Good has its tree whole, and the fallback to it is really
    /// there.
    fn hold_older(&mut self, mounted: usize) -> Result<()> {
        for b in 0..FS_SUPERS as usize {
            let Super::Good(seq) = self.supers[b] else { continue };
            if b == mounted {
                continue;
            }
            // Its root and sum alone: read_super found them sound, and a
            // whole Root is costly to copy in the file server.
            let s = self.store.load(crate::consts::word(b))?;
            let root = shim::i(self.store.word(s, (SB_TABLE + RT_ROOT) as usize));
            let sum = shim::i(self.store.word(s, (SB_TABLE + RT_SUM) as usize));
            match self.walk(root, -1, sum, true) {
                Ok(()) => {}
                Err(E_IO) => self.supers[b] = Super::TreeDamaged(seq),
                Err(e) => return Err(e),
            }
            // Loaded again: the walk may have moved it. read_super found
            // the record past the superblocks and within that
            // superblock's own disk, which may say more blocks than the
            // mounted one: a block past this disk is none of its, and is
            // not counted. A block already in use is the mounted state's
            // (its own kernel, or a block it reused) or the older tree's,
            // held just now.
            let s = self.store.load(crate::consts::word(b))?;
            if let Some(Boot { first, count, .. }) = read_boot(&self.store, s) {
                for k in first..first + count {
                    if self.in_range(k) && !self.used.has(shim::w(k)) {
                        self.mark(k, true);
                    }
                }
            }
        }
        Ok(())
    }

    /// What superblock `b` holds, as [`Super`] says, reading only it. A
    /// block the disk cannot give is Missing, as a disk too small for it.
    fn read_super(&mut self, b: i64) -> Result<Super> {
        let s = match self.store.load(shim::w(b)) {
            Ok(s) => s,
            Err(E_NOMEM) => return Err(E_NOMEM),
            Err(_) => return Ok(Super::Missing),
        };
        let st = &self.store;
        if shim::i(st.word(s, word_of(FS_HEAD_MAGIC))) != FS_MAGIC || shim::i(st.word(s, word_of(FS_HEAD_VERSION))) != FS_VERSION {
            return Ok(Super::Missing);
        }
        if st.word(s, SB_SUM as usize) != st.sum_words(s, SB_WORDS as usize, SB_SUM as usize) {
            return Ok(Super::Damaged);
        }
        // Only the live entry is in use in this version.
        for i in 1..ROOT_MAX {
            if shim::i(st.word(s, (SB_TABLE + i * RT_WORDS + RT_KIND) as usize)) != RT_NONE {
                return Ok(Super::Newer);
            }
        }
        let seq = shim::i(st.word(s, SB_SEQ as usize));
        let blocks = shim::i(st.word(s, word_of(FS_HEAD_BLOCKS)));
        let root = shim::i(st.word(s, SB_ROOT as usize));
        if super_block(seq) != b
            || !(FS_SUPERS + 1..=FS_MAX_BLOCKS).contains(&blocks)
            || shim::i(st.word(s, (SB_TABLE + RT_KIND) as usize)) != RT_LIVE
            || !(FS_SUPERS..blocks).contains(&root)
            || !boot_fits(&read_boot(st, s), blocks)
        {
            return Ok(Super::Damaged);
        }
        Ok(Super::Good(seq))
    }

    /// Take the fields of superblock `b`, which [`Fs::read_super`] found
    /// sound.
    fn take_super(&mut self, b: i64) -> Result<()> {
        let s = self.store.load(shim::w(b))?;
        let st = &self.store;
        self.live = read_root(st, s, SB_TABLE as usize);
        self.blocks = shim::i(st.word(s, word_of(FS_HEAD_BLOCKS)));
        self.root = self.live.root;
        self.seq = shim::i(st.word(s, SB_SEQ as usize));
        self.next_ino = shim::i(st.word(s, SB_NEXT_INO as usize));
        self.inodes = shim::i(st.word(s, SB_INODES as usize));
        self.boot = read_boot(st, s);
        Ok(())
    }

    /// The highest commit of a sound superblock on the disk now, read
    /// afresh (E_IO if neither is sound): for a checker that reads while
    /// the file server writes, to tell whether a commit came between.
    pub fn newest_seq(&mut self) -> Result<i64> {
        let mut newest = None;
        for b in 0..FS_SUPERS {
            self.store.forget(shim::w(b));
            if let Super::Good(seq) = self.read_super(b)? {
                newest = newest.max(Some(seq));
            }
        }
        newest.ok_or(E_IO)
    }

    /// Mark the superblocks in use, so that nothing else is put there.
    fn mark_supers(&mut self) {
        for b in 0..FS_SUPERS {
            self.used.set(shim::w(b));
        }
    }

    /// Mark the boot record's blocks in use; [`boot_fits`] has said they
    /// are blocks of this disk.
    fn mark_boot(&mut self) {
        if let Some(Boot { first, count, .. }) = self.boot {
            for b in first..first + count {
                self.used.set(shim::w(b));
            }
        }
    }

    /// Whether `b` is a block the tree or a file may have.
    fn in_range(&self, b: i64) -> bool {
        FS_SUPERS <= b && b < self.blocks
    }

    /// Mark node `b` and everything under it in use: E_IO for a node that
    /// is damaged, at the wrong level (`level`, or any at the root: -1),
    /// not of the sum `sum` its parent (or the root table) records, or a
    /// block used twice. With `hold`, for the older superblock's tree
    /// after the mounted one's: a block already in use but not held ends
    /// its branch, since the mounted tree has it and, copied on write, it
    /// is the same node with the same nodes under it; every other block
    /// is held as well, and one held twice is used twice.
    fn walk(&mut self, b: i64, level: i64, sum: i64, hold: bool) -> Result<()> {
        if !self.in_range(b) {
            return Err(E_IO);
        }
        if self.used.has(shim::w(b)) {
            return if hold && !self.held.has(shim::w(b)) { Ok(()) } else { Err(E_IO) };
        }
        self.mark(b, hold);
        let s = self.node(b)?;
        let here = shim::i(node::level(&self.store, s));
        if (level >= 0 && here != level)
            || !(0..crate::tree::DEPTH as i64).contains(&here)
            || shim::i(self.store.word(s, N_SUM as usize)) != sum
        {
            return Err(E_IO); // and so the walk goes at most DEPTH deep
        }
        let n = node::count(&self.store, s);
        let mut pos = node::ITEMS;
        for _ in 0..n {
            let s = self.node(b)?; // the walk below may have moved it
            let next = pos + node::size(&self.store, s, pos);
            if here > 0 {
                let child = shim::i(node::value(&self.store, s, pos, CH_BLOCK as usize));
                let sum = shim::i(node::value(&self.store, s, pos, CH_SUM as usize));
                self.walk(child, here - 1, sum, hold)?;
            } else if node::klen(&self.store, s, pos) == 3
                && shim::i(self.store.word(s, pos + IT_KEY as usize + 1)) == K_EXTENT
            {
                // Only an extent names blocks: an inline value is the
                // leaf's own words, under the leaf's sum, checked above.
                let (start, len) = self.leaf_extent(s, pos).ok_or(E_IO)?;
                for d in start..start + len {
                    if self.used.has(shim::w(d)) {
                        if hold && !self.held.has(shim::w(d)) {
                            continue; // a block of the file the mounted tree has too
                        }
                        return Err(E_IO);
                    }
                    self.mark(d, hold);
                }
            }
            pos = next;
        }
        Ok(())
    }

    /// The blocks, first and how many, of the extent at `pos` of the leaf
    /// in slot `s`, if it is a sound one ([`extent_ok`]). Only its head is
    /// read ([`ExtentHead`]): its sums are the reads' to check, not the mount's.
    /// Not inlined, so that its words are not in the frame of
    /// [`Fs::walk`], which recurses on the file server's stack (tight under
    /// its old limit of 9,597 trytes; each level still counts).
    #[inline(never)]
    fn leaf_extent(&self, s: Slot, pos: usize) -> Option<(i64, i64)> {
        let n = node::vlen(&self.store, s, pos);
        let mut w = [Word::ZERO; EX_SUMS as usize];
        if n < w.len() {
            return None; // and no word of another item is read
        }
        for (i, x) in w.iter_mut().enumerate() {
            *x = node::value(&self.store, s, pos, i);
        }
        let leaf_seq = self.store.word(s, N_SEQ as usize);
        let e = ExtentHead::of(&w, n)?;
        extent_ok(&e, leaf_seq, |b| self.in_range(shim::i(b))).then_some((shim::i(e.start), shim::i(e.len)))
    }

    /// Mark block `b` in use, and held with `hold`.
    fn mark(&mut self, b: i64, hold: bool) {
        self.used.set(shim::w(b));
        if hold {
            self.held.set(shim::w(b));
        }
    }

    /// Node `b`'s slot, its sum checked if it was just read.
    pub fn node(&mut self, b: i64) -> Result<usize> {
        let s = self.store.load(shim::w(b))?;
        if !self.store.checked(s) {
            node::verify(&self.store, s).inspect_err(|_| self.bad_block = b)?;
            self.store.set_checked(s);
            self.store.set_node(s);
        }
        Ok(s)
    }

    /// Node `b`'s slot, as [`Fs::node`], reached from a parent, or for
    /// the live root from the root table, that records its sum as `sum`:
    /// E_IO if it is not the node written there (a lost or misplaced write
    /// of a sound node). Not compared: a fresh node, whose sum is filled
    /// in at the commit, and a root that is not the live one (the child
    /// [`Fs::delete`] gave way to, compared when it took over). The fresh
    /// set is asked only when the sums differ: a read asks for every level.
    pub fn child(&mut self, b: i64, sum: i64) -> Result<Slot> {
        let s = self.node(b)?;
        if shim::i(self.store.word(s, N_SUM as usize)) != sum
            && !self.fresh.has(shim::w(b))
            && !(b == self.root && b != self.live.root)
        {
            self.bad_block = b;
            return Err(E_IO);
        }
        Ok(s)
    }

    /// Whether no more than the reserve is free, so that only a call
    /// with the reserve open may allocate. It reads [`Fs::free_blocks`],
    /// as statfs and the release in [`Fs::commit`] do: one free count,
    /// so that what a program is told it may have and what the server
    /// lets it have cannot drift apart.
    fn short(&self) -> bool {
        self.free_blocks() <= self.reserve()
    }

    /// Run `f` with the reserve open, then put it back as it was, whether
    /// `f` worked or not: for an operation that frees space, which on a
    /// full disk still needs blocks to copy the nodes it changes before
    /// the commit gives back what it freed. It opens for the operation,
    /// not the whole call, because one transaction can free and then
    /// write: the host's put truncates a file, then writes its new data,
    /// and that data must stop at the reserve like any other.
    pub(crate) fn with_reserve<T>(&mut self, f: impl FnOnce(&mut Self) -> Result<T>) -> Result<T> {
        let was = self.reserve_open;
        self.reserve_open = true;
        let r = f(self);
        self.reserve_open = was;
        r
    }

    /// A free block, fresh: one after `near` if there is one, else the
    /// first free one. E_NOSPC if there are none, or none beyond the
    /// reserve for a call that has not opened it.
    pub fn alloc(&mut self, near: i64) -> Result<i64> {
        if !self.reserve_open && self.short() {
            return Err(E_NOSPC);
        }
        let from = if self.in_range(near) { near } else { self.rotor };
        let b = match self.used.first_clear(shim::w(from), shim::w(self.blocks)) {
            Some(b) => shim::i(b),
            None => shim::i(self.used.first_clear(shim::w(FS_SUPERS), shim::w(from)).ok_or(E_NOSPC)?),
        };
        self.used.set(shim::w(b));
        self.fresh.set(shim::w(b));
        self.rotor = b + 1;
        Ok(b)
    }

    /// A free block for a node of the tree, fresh: the last free one.
    /// Nodes are taken from the end of the disk and data from the start,
    /// so that copying a node at every change does not scatter free
    /// blocks among a file's, and the free space between stays in one
    /// run. E_NOSPC as for [`Fs::alloc`].
    pub fn alloc_node(&mut self) -> Result<i64> {
        if !self.reserve_open && self.short() {
            return Err(E_NOSPC);
        }
        let b = shim::i(self.used.last_clear(shim::w(FS_SUPERS), shim::w(self.blocks)).ok_or(E_NOSPC)?);
        self.used.set(shim::w(b));
        self.fresh.set(shim::w(b));
        Ok(b)
    }

    /// Block `b` if it is free, fresh: for growing an extent in place.
    /// False, as for a block in use, when [`Fs::alloc`] would say
    /// E_NOSPC; the caller then asks it, and it does.
    pub fn alloc_at(&mut self, b: i64) -> bool {
        if !self.in_range(b) || self.used.has(shim::w(b)) || !self.reserve_open && self.short() {
            return false;
        }
        self.used.set(shim::w(b));
        self.fresh.set(shim::w(b));
        true
    }

    /// Stop using block `b`: at once if it is fresh, else at the commit.
    pub fn release(&mut self, b: i64) {
        if self.fresh.has(shim::w(b)) {
            self.fresh.clear(shim::w(b));
            self.used.clear(shim::w(b));
            self.store.forget(shim::w(b));
        } else {
            self.freed.set(shim::w(b));
        }
    }

    pub fn is_fresh(&self, b: i64) -> bool {
        self.fresh.has(shim::w(b))
    }

    /// Node `b`, ready to change: itself if it is fresh, else a copy in a
    /// fresh block, `b` to be freed at the commit. The block it is in
    /// now.
    pub fn cow(&mut self, b: i64) -> Result<i64> {
        if self.fresh.has(shim::w(b)) {
            return Ok(b);
        }
        let s = self.node(b)?;
        let nb = self.alloc_node()?;
        let s = self.store.copy_to(s, shim::w(nb))?;
        self.store.set_node(s);
        self.freed.set(shim::w(b));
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

    /// The commit a change made now goes out in: the next one, which a
    /// call's new nodes are sealed with, and an extent born in this call
    /// records as its birth.
    pub fn this_commit(&self) -> i64 {
        self.seq + 1
    }

    /// Put what this call did on the disk: every changed block, then the
    /// superblock naming the new root, in the block the last commit did
    /// not write. Each new node is sealed first, children before parents,
    /// since a parent records its children's sums and the superblock the
    /// root's. Then the blocks held since the commit before are free, and
    /// those this one freed are held in their place: the older superblock
    /// now names the tree they are in. E_IO if the disk refused it, after
    /// which nothing of the call is left in memory and the filesystem
    /// must be mounted again.
    ///
    /// One write of a superblock per call, so that the answer can say
    /// what happened: a call whose commit lands did happen. The release
    /// commit that frees a hold at once is the next changing call's
    /// ([`Fs::settle`]), not a second write here, which could be refused
    /// after this one landed and leave the call to report a failure that
    /// had happened (CONTEXT.md, "Answers that tell the truth").
    pub fn commit(&mut self) -> Result<()> {
        if !self.changed() {
            return Ok(());
        }
        self.write_commit()
    }

    /// Write the release commit if one is due: a commit of nothing, so
    /// that both superblocks name the tree and the blocks held for the
    /// older one are free. Due when fewer blocks are free beyond the
    /// reserve than are held. Called at the start of a call that may
    /// change the filesystem, before it changes anything (with changes
    /// in flight it does nothing, since a commit would carry them). E_IO
    /// if the disk refuses it, which fails that call with nothing done.
    pub fn settle(&mut self) -> Result<()> {
        // The release fires after any commit that holds more than is free
        // beyond the reserve (free < reserve + held), full disk or not:
        // a delete of more blocks than that fires it on a disk with room
        // to spare. The full disk is why it exists. A full disk settles
        // with the reserve plus the last commit's old path free and as
        // many held, so `free <= reserve` never holds in memory once
        // settled (a mount after a cut before a release can come up
        // there, and the first changing call settles: docs/filesystem.md);
        // a delete there holds its old path and the file's data, more
        // than is free, and the hold, not the data, fills the disk. A
        // fill (held equal to what is free beyond the reserve) and a
        // commit freeing less than that do not fire it, and keep the
        // fallback. The cost, accepted: after a release, until the next
        // commit, the older superblock names this same tree, so a
        // damaged newest tree has no older one to fall back to; that
        // follows any delete bigger than the free space beyond the
        // reserve (CONTEXT.md, "A full disk stops writes, not reads", its
        // accepted limits). Both superblocks keep their parity and the
        // root table's sum: the release writes the other block, naming
        // the root the last commit sealed.
        // The counts read here are kept as blocks change (Bits::len); a
        // debug build checks them against a walk of the words.
        debug_assert!(self.used.len() == self.used.count(shim::w(self.blocks)));
        debug_assert!(self.held.len() == self.held.count(shim::w(self.blocks)));
        if self.changed() || self.held.is_empty() || self.free_blocks() >= self.reserve() + self.held_count() {
            return Ok(());
        }
        self.write_commit()
    }

    /// [`Fs::commit`], then a commit of nothing, so that both superblocks
    /// hold this state: for a disk made or changed on the host, which
    /// then names one tree from either, and has the boot record in block
    /// 0 whichever block the first commit wrote.
    pub fn commit_both(&mut self) -> Result<()> {
        self.commit()?;
        self.write_commit()
    }

    /// The commit itself, whether anything changed or not.
    fn write_commit(&mut self) -> Result<()> {
        let seq = self.this_commit();
        self.store.set_seq(shim::w(seq));
        // The live entry changes in place (a Root is costly to copy in the
        // file server), and goes back if the disk refuses.
        let was = (self.live.root, self.live.sum);
        let written = match self.seal_tree(seq) {
            Ok(sum) => {
                (self.live.root, self.live.sum) = (self.root, sum);
                self.write_super(seq)
            }
            Err(e) => Err(e),
        };
        if let Err(e) = written {
            // Nothing of the refused call is left for a later commit: its
            // fresh blocks may hold older sealed nodes on the disk, and a
            // commit with no mount between (the file server commits after
            // any call that returns Ok, lseek's among them) would seal
            // them and name that tree. A refused release has nothing to
            // forget: its commit had none fresh or freed, and what it
            // held stays held, since the older superblock still names it.
            self.mounted = false;
            (self.live.root, self.live.sum) = was;
            self.abort();
            return Err(e);
        }
        self.seq = seq;
        self.super_used = super_block(seq) as usize;
        self.supers[self.super_used] = Super::Good(seq);
        self.used.remove_all(&self.held);
        self.held.empty();
        self.held.add_all(&self.freed);
        self.freed.empty();
        self.fresh.empty();
        self.committed = Head { next_ino: self.next_ino, inodes: self.inodes, boot: self.boot };
        Ok(())
    }

    /// Seal every fresh node of the tree for commit `seq`, children
    /// first, writing each one's sum into its parent: the root's sum. An
    /// unchanged live root keeps the sum the root table records, not one
    /// read from its block, so that a lost write of it is not recorded as
    /// sound; the other root that is not fresh, the child [`Fs::delete`]
    /// gave way to, has the sum its parent recorded, compared then. Fresh
    /// nodes hang only from fresh parents (a change copies the path up to
    /// the root), so the walk goes down into fresh children alone. Not
    /// recursive, so that the file server's stack stays bounded: a stack
    /// of each node's block and the position of the child it is at, and
    /// every slot found again after a load, which may have moved it.
    fn seal_tree(&mut self, seq: i64) -> Result<i64> {
        use crate::tree::DEPTH;
        if self.root == self.live.root {
            return Ok(self.live.sum); // not fresh: the live root is in use
        }
        let mut block = [0; DEPTH];
        let mut pos = [0; DEPTH];
        block[0] = self.root;
        pos[0] = node::ITEMS;
        let mut top = 0; // the stack's last entry
        let mut sealed = None; // the sum of the child just sealed, for its parent
        loop {
            // The one load: an item taken or a sum put back is a turn.
            let (b, p) = (block[top], pos[top]);
            let s = self.node(b)?;
            if let Some(sum) = sealed.take() {
                let at = node::value_at(&self.store, s, p) + CH_SUM as usize;
                self.store.set_word(s, at, shim::w(sum));
                pos[top] = p + node::size(&self.store, s, p);
                continue;
            }
            let fresh = self.fresh.has(shim::w(b)); // only the root may not be
            if fresh && node::level(&self.store, s) > Word::ZERO && p < node::end(&self.store, s) {
                let c = shim::i(node::value(&self.store, s, p, CH_BLOCK as usize));
                if self.fresh.has(shim::w(c)) {
                    if top + 1 == DEPTH {
                        return Err(E_IO);
                    }
                    top += 1;
                    block[top] = c;
                    pos[top] = node::ITEMS;
                } else {
                    pos[top] = p + node::size(&self.store, s, p);
                }
                continue;
            }
            if fresh {
                node::seal(&mut self.store, s, shim::w(seq));
            }
            let sum = shim::i(self.store.word(s, N_SUM as usize));
            if top == 0 {
                return Ok(sum);
            }
            top -= 1;
            sealed = Some(sum);
        }
    }

    /// Flush every changed block, then write superblock `seq` and flush
    /// it: the superblock goes on the disk only once the tree it names
    /// is all there. It is made from zeros, not read, so nothing of a
    /// damaged one is left behind, and the other superblock, the last
    /// commit's, is not touched.
    fn write_super(&mut self, seq: i64) -> Result<()> {
        self.store.flush()?;
        let st = &mut self.store;
        let s = st.zero(shim::w(super_block(seq)))?;
        st.set_word(s, word_of(FS_HEAD_MAGIC), shim::w(FS_MAGIC));
        st.set_word(s, word_of(FS_HEAD_VERSION), shim::w(FS_VERSION));
        st.set_word(s, word_of(FS_HEAD_BLOCKS), shim::w(self.blocks));
        // The boot record's words; word 8 after them stays 0.
        if let Some(b) = &self.boot {
            st.set_word(s, word_of(FS_HEAD_BOOT), shim::w(BOOT_MAGIC));
            st.set_word(s, word_of(BOOT_FIRST), shim::w(b.first));
            st.set_word(s, word_of(BOOT_COUNT), shim::w(b.count));
            st.set_word(s, word_of(BOOT_PAGE), shim::w(b.page));
            st.set_word(s, word_of(BOOT_ENTRY), shim::w(b.entry));
        }
        write_root(st, s, SB_TABLE as usize, &self.live);
        st.set_word(s, SB_SEQ as usize, shim::w(seq));
        st.set_word(s, SB_NEXT_INO as usize, shim::w(self.next_ino));
        st.set_word(s, SB_INODES as usize, shim::w(self.inodes));
        let sum = st.sum_words(s, SB_WORDS as usize, SB_SUM as usize);
        st.set_word(s, SB_SUM as usize, sum);
        self.store.flush()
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
    /// changing: an inode's own record, or a file's extents; and every
    /// inline value's place, since the change may move any of them
    /// (`generation`). Every change to the tree (put, size_value,
    /// delete, and the splits they make) starts here.
    pub(crate) fn forget_for(&mut self, k: &crate::Key) {
        self.generation = self.generation.wrapping_add(1);
        let ino = shim::i(k.ino());
        match shim::i(k.kind()) {
            K_INODE => {
                for c in self.icache.iter_mut() {
                    if matches!(c, Some(n) if n.ino == ino) {
                        *c = None;
                    }
                }
            }
            K_EXTENT => {
                for c in self.ecache.iter_mut() {
                    if matches!(c, Some(e) if e.ino == ino) {
                        *c = None;
                    }
                }
            }
            _ => {}
        }
    }

    /// Forget every inode, extent and inline value's place cached, and
    /// the leaf cursor: the tree is not what it was (an abort, a mount, a
    /// reset).
    pub(crate) fn forget_cached(&mut self) {
        self.icache = [None; CACHED];
        self.ecache = [None; CACHED];
        self.vcache = [None; CACHED];
        self.cursor = None;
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

    /// Keep extent `e` of inode `ino`, whose first file block is `first`.
    pub(crate) fn cache_extent(&mut self, ino: i64, first: i64, e: &Extent) {
        self.enext = (self.enext + 1) % CACHED;
        self.ecache[self.enext] = Some(CachedExtent { ino, first, e: *e });
    }

    /// How many blocks are free, counting those this call freed and those
    /// held as used: none of them can be had now. Kept as blocks change
    /// ([`Bits::len`]), so reading it costs the same on any disk: no bit
    /// is ever set at or past `blocks`, so the count is of this disk.
    pub fn free_blocks(&self) -> i64 {
        self.blocks - shim::i(self.used.len())
    }

    /// Whether block `b` is in use.
    pub fn in_use(&self, b: i64) -> bool {
        self.used.has(shim::w(b))
    }

    /// Whether block `b` is held: freed by the last commit, or used by
    /// the older superblock's tree alone, and so in use until the next.
    pub fn is_held(&self, b: i64) -> bool {
        self.held.has(shim::w(b))
    }

    /// How many blocks are held, kept as they change ([`Bits::len`]).
    pub fn held_count(&self) -> i64 {
        shim::i(self.held.len())
    }
}

#[cfg(test)]
mod parity_tests {
    /// The superblock a commit goes to, pinned before the parity moves
    /// off `&` (#220): negatives and a word's edges as `seq & 1` gave.
    #[test]
    fn super_block_is_the_parity_it_always_was() {
        let w = trynum::Word::MAX.to_i64();
        let seqs = [-w, -3, -2, -1, 0, 1, 2, 3, w];
        let want = [1, 1, 0, 1, 0, 1, 0, 1, 1];
        for (seq, want) in seqs.into_iter().zip(want) {
            assert_eq!(super::super_block(seq), want, "seq {seq}");
        }
    }
}
