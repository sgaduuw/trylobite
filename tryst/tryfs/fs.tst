// crates/tryfs/src/fs.rs: the filesystem as a whole, the superblock,
// which blocks are in use, and transactions. The tree is in tree.tst,
// inodes, directories and files in ops.tst, file data in data.tst and
// inline.tst.
//
// Blocks 0 to FS_SUPERS - 1 are superblocks, written in turn: commit n
// writes block n's parity (`super_block`), so the one before stays whole
// on the disk while the next is written, and a superblock is sound only
// in the block its commit's parity names, which makes two sound ones of
// one commit impossible. `Fs::mount` takes the newer sound one, and the
// other when the newer one's tree is damaged.
//
// Which blocks are in use is not on the disk: `mount` works it out by
// walking the tree, which owns every block but the superblocks and the
// boot record's. While a call runs, blocks it allocates are fresh
// (nothing on the disk points to them, so they may change in place and
// be written at any time) and blocks it stops using are freed, but stay
// in use until the commit, since the tree on the disk still points to
// them. They stay in use one commit more, held: the older superblock
// names the tree they are in until the next commit writes over it, and
// a fallback to it needs that tree whole. The exception is a release
// (`settle`): when a commit has left more held than is free beyond the
// reserve, the next call that may change the filesystem first commits
// nothing, both superblocks name one tree, and the held blocks are free.
// Mount rebuilds the hold by walking the older superblock's tree past
// the blocks the newer one shares, and holds the blocks the older one's
// boot record alone names.
//
// Of the Rust's debug_asserts here, settle's two are debug asserts too;
// mount's check of the root's number, one compare, is kept in every build.

use layout::BLOCK_W0;
use layout::FS_SUPERS;
use layout::FS_MAX_BLOCKS;
use layout::FS_HEAD_MAGIC;
use layout::FS_HEAD_VERSION;
use layout::FS_HEAD_BLOCKS;
use layout::FS_HEAD_BOOT;
use layout::FS_MAGIC;
use layout::FS_VERSION;
use layout::BOOT_MAGIC;
use layout::BOOT_FIRST;
use layout::BOOT_COUNT;
use layout::BOOT_PAGE;
use layout::BOOT_ENTRY;
use layout::SB_SEQ;
use layout::SB_NEXT_INO;
use layout::SB_INODES;
use layout::SB_SUM;
use layout::SB_TABLE;
use layout::SB_ROOT;
use layout::SB_WORDS;
use layout::RT_KIND;
use layout::RT_ROOT;
use layout::RT_SUM;
use layout::RT_ORIGIN;
use layout::RT_BASE;
use layout::RT_ATTACH;
use layout::RT_TIME;
use layout::RT_OWNER;
use layout::RT_NAME;
use layout::RT_WORDS;
use layout::RT_NONE;
use layout::RT_LIVE;
use layout::ROOT_MAX;
use layout::NAME_WORDS;
use layout::RESERVE_BLOCKS;
use layout::RESERVE_SHARE;
use layout::N_SUM;
use layout::N_SEQ;
use layout::IT_KEY;
use layout::CH_BLOCK;
use layout::CH_SUM;
use layout::CHILD_WORDS;
use layout::EX_SUMS;
use layout::K_EXTENT;
use layout::K_INODE;
use layout::INODE_WORDS;
use layout::IN_TYPE;
use layout::IN_MODE;
use layout::IN_UID;
use layout::IN_GID;
use layout::IN_LINKS;
use layout::IN_SIZE;
use layout::IN_ATIME;
use layout::IN_MTIME;
use layout::IN_CTIME;
use layout::IN_BTIME;
use layout::IN_PARENT;
use layout::T_DIR;
use layout::MODE_DIR;
use layout::ROOT_INO;
use layout::NO_BLOCK;
use layout::E_IO;
use layout::E_INVAL;
use layout::E_NOFS;
use layout::E_NOMEM;
use layout::E_NOSPC;
use bits::Bits;
use extent::Extent;
use extent::ExtentHead;
use extent::extent_ok;
use key::Key;
use node;
use store::Store;
use tree::DEPTH;
use tree::SIZED_MAX;

// A time: seconds since 1970-01-01 UTC and nanoseconds.
#[derive(Copy, Clone, Eq)]
pub struct Time {
    pub secs: Word,
    pub nanos: Word,
}

// An inode's record, as INODE_WORDS words.
#[derive(Copy, Clone, Eq)]
pub struct Inode {
    pub ino: Word,
    pub typ: Word,
    pub mode: Word,
    pub uid: Word,
    pub gid: Word,
    pub links: Word,
    pub size: Word,
    pub atime: Time,
    pub mtime: Time,
    pub ctime: Time,
    pub btime: Time,
    pub parent: Word,
}

impl Inode {
    pub fn is_dir(self) -> bool {
        self.typ == T_DIR
    }

    pub fn to_words(self) -> [Word; INODE_WORDS] {
        let mut w = [0; INODE_WORDS];
        w[IN_TYPE] = self.typ;
        w[IN_MODE] = self.mode;
        w[IN_UID] = self.uid;
        w[IN_GID] = self.gid;
        w[IN_LINKS] = self.links;
        w[IN_SIZE] = self.size;
        let at = [IN_ATIME, IN_MTIME, IN_CTIME, IN_BTIME];
        let t = [self.atime, self.mtime, self.ctime, self.btime];
        for i in 0..4 {
            w[at[i]] = t[i].secs;
            w[at[i] + 1] = t[i].nanos;
        }
        w[IN_PARENT] = self.parent;
        w
    }

    pub fn from_words(ino: Word, w: [Word]) -> Inode {
        Inode {
            ino: ino,
            typ: w[IN_TYPE],
            mode: w[IN_MODE],
            uid: w[IN_UID],
            gid: w[IN_GID],
            links: w[IN_LINKS],
            size: w[IN_SIZE],
            atime: Time { secs: w[IN_ATIME], nanos: w[IN_ATIME + 1] },
            mtime: Time { secs: w[IN_MTIME], nanos: w[IN_MTIME + 1] },
            ctime: Time { secs: w[IN_CTIME], nanos: w[IN_CTIME + 1] },
            btime: Time { secs: w[IN_BTIME], nanos: w[IN_BTIME + 1] },
            parent: w[IN_PARENT],
        }
    }
}

// An entry of the superblock's root table: a tree and where it came
// from. Entry 0 is the live filesystem; the table has room for more
// (snapshots, transactions, subvolumes), and entries never move, so
// `origin` names one for good.
#[derive(Copy, Clone, Eq)]
pub struct Root {
    // RT_NONE or RT_LIVE.
    pub kind: Word,
    // The tree's root node.
    pub root: Word,
    // That node's sum.
    pub sum: Word,
    // The index of the entry it was made from.
    pub origin: Word,
    // The commit it was made at.
    pub base: Word,
    // The inode it is attached to.
    pub attach: Word,
    pub made: Time,
    // Who made it.
    pub owner: Word,
    // Its name, packed as a directory entry's is.
    pub name: [Word; NAME_WORDS],
}

impl Root {
    // The Rust's `Root::EMPTY`: a Tryst `const` holds no struct.
    pub const fn empty() -> Root {
        Root {
            kind: RT_NONE,
            root: 0,
            sum: 0,
            origin: 0,
            base: 0,
            attach: 0,
            made: Time { secs: 0, nanos: 0 },
            owner: 0,
            name: [0; NAME_WORDS],
        }
    }
}

// The root table entry whose first word is word `at` of slot `s`.
pub fn read_root[S: Store](st: S, s: Word, at: Word) -> Root {
    let mut r = Root::empty();
    r.kind = st.word(s, at + RT_KIND);
    r.root = st.word(s, at + RT_ROOT);
    r.sum = st.word(s, at + RT_SUM);
    r.origin = st.word(s, at + RT_ORIGIN);
    r.base = st.word(s, at + RT_BASE);
    r.attach = st.word(s, at + RT_ATTACH);
    r.made.secs = st.word(s, at + RT_TIME);
    r.made.nanos = st.word(s, at + RT_TIME + 1);
    r.owner = st.word(s, at + RT_OWNER);
    for i in 0..NAME_WORDS {
        r.name[i] = st.word(s, at + RT_NAME + i);
    }
    r
}

// Write `r` as the root table entry whose first word is word `at` of
// slot `s`. Field by field, not word by word through a chain of tests
// on the word's number: the table is written whole at every commit.
pub fn write_root[S: Store](inout st: S, s: Word, at: Word, r: Root) {
    st.set_word(s, at + RT_KIND, r.kind);
    st.set_word(s, at + RT_ROOT, r.root);
    st.set_word(s, at + RT_SUM, r.sum);
    st.set_word(s, at + RT_ORIGIN, r.origin);
    st.set_word(s, at + RT_BASE, r.base);
    st.set_word(s, at + RT_ATTACH, r.attach);
    st.set_word(s, at + RT_TIME, r.made.secs);
    st.set_word(s, at + RT_TIME + 1, r.made.nanos);
    st.set_word(s, at + RT_OWNER, r.owner);
    for i in 0..NAME_WORDS {
        st.set_word(s, at + RT_NAME + i, r.name[i]);
    }
}

// detrytus' boot record (its docs/platform.md, Booting from a disk): the
// blocks holding the kernel's image, the page the boot ROM loads the
// first into and where it starts. The boot ROM reads block 0's alone,
// but every superblock carries it, in words 3 to 7 (BOOT_MAGIC first),
// so that it survives whichever superblock mounts and is written
// forward: a damaged block 0 mounts from block 1 with the kernel's
// blocks still in use, and the next commit rewrites block 0.
#[derive(Copy, Clone, Eq)]
pub struct Boot {
    pub first: Word,
    pub count: Word,
    pub page: Word,
    pub entry: Word,
}

// The boot record in words 3 to 7 of superblock slot `s`, if word 3 is
// BOOT_MAGIC.
fn read_boot[S: Store](st: S, s: Word) -> Option[Boot] {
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

// Whether a boot record names blocks a disk of `blocks` blocks can give
// it: at least one, none a superblock, none past the end.
fn boot_fits(boot: Option[Boot], blocks: Word) -> bool {
    match boot {
        None => true,
        Some(b) => b.first >= FS_SUPERS && b.count >= 1 && b.count <= blocks - b.first, // a sum could wrap
    }
}

// The superblock commit `seq` is written to: the one place its parity is
// worked out. Two's-complement parity, as `seq & 1` gave before words
// (#220, pattern 6): a balanced remainder is another function, and would
// move a negative commit's superblock. `%` truncates toward zero, as the
// Rust's does.
pub fn super_block(seq: Word) -> Word {
    let r = seq % 2;
    if r < 0 { r + 2 } else { r }
}

// What one superblock holds, as `Fs::mount` found it.
#[derive(Copy, Clone, Eq)]
pub enum Super {
    // No superblock of this version: no FS_MAGIC, or another FS_VERSION.
    Missing,
    // A wrong sum, parity, block count, root, boot record or entry 0.
    Damaged,
    // A root table entry of a kind this version does not read.
    Newer,
    // Sound, of that commit.
    Good(Word),
    // Sound, of that commit, its tree damaged.
    TreeDamaged(Word),
}

// The superblock's fields that change, as one call left them. The root
// is the live entry's.
#[derive(Copy, Clone)]
struct Head {
    next_ino: Word,
    inodes: Word,
    boot: Option[Boot],
}

// The superblocks, as a count of them.
pub const SUPERS: Word = FS_SUPERS;

pub const CACHED: Word = 4;

// An extent bmap found, as `Fs::ecache` keeps it: its inode, its first
// file block, and itself, every block's sum with it, so that a block of
// it read for the first time is checked with no lookup of its sum.
#[derive(Copy, Clone)]
pub struct CachedExtent {
    pub ino: Word,
    pub first: Word,
    pub e: Extent,
}

// Where read_at last found an inline value (inline.tst): the inode, its
// leaf's block, the value's first word in it, its words, and the
// generation it was found at. The Rust keeps it as a tuple.
#[derive(Copy, Clone)]
pub struct Placed {
    pub ino: Word,
    pub leaf: Word,
    pub at: Word,
    pub n: Word,
    pub generation: Word,
}

pub struct Fs[S: Store] {
    pub store: S,
    // What `mount` found in each superblock, and Good for one a commit
    // has written since. Good for one not mounted means its tree walked
    // whole: the fallback to it is there.
    pub supers: [Super; SUPERS],
    // The superblock holding the state this Fs has: the one `mount`
    // took, then the one each commit writes, which a mount afresh would
    // take.
    pub super_used: Word,
    // Whether the disk holds a filesystem this tree can read, as far as
    // `mount` found.
    pub mounted: bool,
    // Blocks in the filesystem.
    pub blocks: Word,
    // The live tree's root node as this call has it.
    pub root: Word,
    // The root table's live entry as the last commit wrote it, its root
    // included: what an abort goes back to.
    pub live: Root,
    pub seq: Word,
    pub next_ino: Word,
    pub inodes: Word,
    // The boot record this call has: what the next commit writes.
    pub boot: Option[Boot],
    // The time this call happens at: what it stamps on what it changes.
    pub now: Time,
    // Who this call is for, the owner and group of what it makes: the
    // file server's caller (root, 0 and 0, for the host's tool).
    pub owner: (Word, Word),
    committed: Head,
    pub used: Bits,
    pub fresh: Bits,
    pub freed: Bits,
    // Blocks the older superblock's tree uses and the newer one does not,
    // in `used` too, so that nothing is put there before the next commit
    // makes that tree no superblock's.
    pub held: Bits,
    // Where the next allocation looks first.
    rotor: Word,
    // Whether this call may take the reserve's blocks (`reserve`): only a
    // call that frees space or moves an access time opens it.
    pub reserve_open: bool,
    // The inodes iget last read or iput last wrote, and the extents bmap
    // last found, their sums with them, CACHED of each, the oldest
    // replaced. A change to a record forgets what they hold of it.
    pub icache: [Option[Inode]; CACHED],
    pub ecache: [Option[CachedExtent]; CACHED],
    pub inext: Word,
    pub enext: Word,
    // Where read_at last found inline values, CACHED of them, the oldest
    // replaced, so that a repeat read of a small file loads its leaf
    // alone (inline.tst).
    pub vcache: [Option[Placed]; CACHED],
    pub vnext: Word,
    // Where the last search in a leaf ended (`Fs::find_in`): (leaf block,
    // the item's position, generation). Only a leaf not fresh is
    // remembered.
    pub cursor: Option[(Word, Word, Word)],
    // Moves on at every change to the tree (`Fs::forget_for`). A place in
    // the tree is good only at the generation it was found at.
    pub generation: Word,
    // The last block whose sum did not match, a node's or a file's data:
    // NO_BLOCK (0, a superblock, never either) when nothing is wrong.
    pub bad_block: Word,
}

// A superblock word's index from its offset from the block's centre.
pub fn word_of(offset: Word) -> Word {
    (offset - BLOCK_W0) / 3
}

impl[S: Store] Fs[S] {
    pub fn new(sink store: S) -> Fs[S] {
        Fs {
            store: store,
            supers: [Super::Missing; SUPERS],
            super_used: 0,
            mounted: false,
            blocks: 0,
            root: 0,
            live: Root::empty(),
            seq: 0,
            next_ino: 0,
            inodes: 0,
            boot: None,
            now: Time { secs: 0, nanos: 0 },
            owner: (0, 0),
            committed: Head { next_ino: 0, inodes: 0, boot: None },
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

    // Make an Fs whose memory was all zeros what `new` makes, its store
    // aside: for a program that keeps it in pages it maps (the file
    // server's heap) rather than in its image.
    pub fn reset(inout self) {
        self.supers = [Super::Missing; SUPERS];
        self.super_used = 0;
        self.mounted = false;
        self.blocks = 0;
        self.root = 0;
        self.live = Root::empty();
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

    // Blocks only a call that frees space or moves an access time may
    // take: RESERVE_BLOCKS, or a share of a small disk (RESERVE_SHARE),
    // none below that many blocks.
    pub fn reserve(self) -> Word {
        RESERVE_BLOCKS.min(self.blocks / RESERVE_SHARE)
    }

    // Make a new, empty filesystem of `blocks` blocks on the store's
    // disk: two superblocks, a root directory and a leaf holding it. The
    // boot record block 0 had is kept, and written into both.
    pub fn format(inout self, blocks: Word) -> Result[(), Word] {
        if blocks <= FS_SUPERS || blocks > FS_MAX_BLOCKS {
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
        let s = self.store.load(0)?;
        self.boot = read_boot(self.store, s);
        if !boot_fits(self.boot, blocks) {
            return Err(E_IO);
        }
        self.mark_boot();
        let leaf = self.alloc_node()?;
        let s = self.store.zeros(leaf)?;
        node::init(inout self.store, s, 0);
        self.root = leaf;
        // No tree is committed yet: the commit below fills in the root.
        let mut live = Root::empty();
        live.kind = RT_LIVE;
        live.attach = ROOT_INO;
        live.made = self.now;
        live.owner = self.owner.0;
        self.live = live;
        self.next_ino = ROOT_INO;
        self.inodes = 0;
        self.committed = Head { next_ino: ROOT_INO, inodes: 0, boot: self.boot };
        self.mounted = true;
        let ino = self.new_inode(T_DIR, MODE_DIR, ROOT_INO)?;
        assert(ino.ino == ROOT_INO);
        // Commits 1 and 2: block 1, then block 0, both naming this tree.
        self.commit_both()
    }

    // Read the superblocks and walk the tree of the newest sound one, to
    // learn which blocks are in use; if that tree is damaged, the
    // other's. Then the other sound one's tree, to hold the blocks it
    // alone uses (`hold_older`). E_NOFS if neither superblock is of this
    // version, or if either holds a root table entry of a kind this
    // version does not know. E_IO if no superblock is sound or every
    // sound one's tree is damaged; the fields are then the newest sound
    // one's, `root` and `live` together, for a checker to walk and
    // compare. Mounting writes nothing. `supers` says what each held.
    pub fn mount(inout self) -> Result[(), Word] {
        self.mounted = false;
        self.forget_cached();
        self.rotor = FS_SUPERS; // the disk may be smaller than the last
        let mut missing = true;
        let mut newer = false;
        for b in 0..SUPERS {
            let found = self.read_super(b)?;
            self.supers[b] = found;
            missing = missing && found == Super::Missing;
            newer = newer || found == Super::Newer;
        }
        if newer {
            return Err(E_NOFS);
        }
        let mut newest: Option[Word] = None;
        loop {
            // The sound superblock of the highest commit not yet tried: a
            // damaged tree makes it TreeDamaged, so it is tried once.
            let mut best: Option[(Word, Word)] = None;
            for b in 0..SUPERS {
                let found = self.supers[b];
                if let Super::Good(seq) = found {
                    let better = match best {
                        None => true,
                        Some((_, most)) => seq > most,
                    };
                    if better {
                        best = Some((b, seq));
                    }
                }
            }
            let (b, seq) = match best {
                Some(x) => x,
                None => break,
            };
            self.used.empty();
            self.fresh.empty();
            self.freed.empty();
            self.held.empty();
            self.take_super(b)?;
            if newest.is_none() {
                newest = Some(b);
            }
            self.mark_supers();
            self.mark_boot();
            let root = self.root;
            let sum = self.live.sum;
            let mut last = Key::empty();
            match self.walk(root, -1, sum, false, inout last) {
                Ok(_) => {
                    self.super_used = b;
                    self.committed = Head { next_ino: self.next_ino, inodes: self.inodes, boot: self.boot };
                    self.hold_older(b)?;
                    self.mounted = true;
                    return Ok(());
                }
                Err(e) => {
                    if e != E_IO {
                        return Err(e);
                    }
                    self.supers[b] = Super::TreeDamaged(seq);
                }
            }
        }
        // The newest sound superblock's fields whole, not the last one
        // tried: a checker compares its root with its root table entry.
        match newest {
            Some(b) => self.take_super(b)?,
            None => {
                self.root = 0;
                self.live.root = 0;
            }
        }
        Err(if missing { E_NOFS } else { E_IO })
    }

    // Hold the blocks the tree of each sound superblock but `mounted`
    // uses alone, walking it past the blocks the mounted tree shares, and
    // those its boot record alone names. One whose tree is damaged
    // becomes TreeDamaged, and what it held stays held: holding too much
    // is harmless. So a superblock not mounted that stays Good has its
    // tree whole, and the fallback to it is really there.
    fn hold_older(inout self, mounted: Word) -> Result[(), Word] {
        for b in 0..SUPERS {
            let found = self.supers[b];
            let seq = match found {
                Super::Good(seq) => seq,
                _ => continue,
            };
            if b == mounted {
                continue;
            }
            // Its root and sum alone: read_super found them sound.
            let s = self.store.load(b)?;
            let root = self.store.word(s, SB_TABLE + RT_ROOT);
            let sum = self.store.word(s, SB_TABLE + RT_SUM);
            let mut last = Key::empty();
            match self.walk(root, -1, sum, true, inout last) {
                Ok(_) => {}
                Err(e) => {
                    if e != E_IO {
                        return Err(e);
                    }
                    self.supers[b] = Super::TreeDamaged(seq);
                }
            }
            // Loaded again: the walk may have moved it. read_super found
            // the record past the superblocks and within that
            // superblock's own disk, which may say more blocks than the
            // mounted one: a block past this disk is none of its, and is
            // not counted. A block already in use is the mounted state's
            // or the older tree's, held just now.
            let s = self.store.load(b)?;
            if let Some(boot) = read_boot(self.store, s) {
                let mut k = boot.first;
                while k < boot.first + boot.count {
                    if self.in_range(k) && !self.used.has(k) {
                        self.mark(k, true);
                    }
                    k += 1;
                }
            }
        }
        Ok(())
    }

    // What superblock `b` holds, as Super says, reading only it. A block
    // the disk cannot give is Missing, as a disk too small for it.
    fn read_super(inout self, b: Word) -> Result[Super, Word] {
        let s = match self.store.load(b) {
            Ok(s) => s,
            Err(e) => {
                if e == E_NOMEM {
                    return Err(E_NOMEM);
                }
                return Ok(Super::Missing);
            }
        };
        if self.store.word(s, word_of(FS_HEAD_MAGIC)) != FS_MAGIC
            || self.store.word(s, word_of(FS_HEAD_VERSION)) != FS_VERSION
        {
            return Ok(Super::Missing);
        }
        if self.store.word(s, SB_SUM) != self.store.sum_words(s, SB_WORDS, SB_SUM) {
            return Ok(Super::Damaged);
        }
        // Only the live entry is in use in this version.
        for i in 1..ROOT_MAX {
            if self.store.word(s, SB_TABLE + i * RT_WORDS + RT_KIND) != RT_NONE {
                return Ok(Super::Newer);
            }
        }
        let seq = self.store.word(s, SB_SEQ);
        let blocks = self.store.word(s, word_of(FS_HEAD_BLOCKS));
        let root = self.store.word(s, SB_ROOT);
        if super_block(seq) != b
            || blocks <= FS_SUPERS
            || blocks > FS_MAX_BLOCKS
            || self.store.word(s, SB_TABLE + RT_KIND) != RT_LIVE
            || root < FS_SUPERS
            || root >= blocks
            || !boot_fits(read_boot(self.store, s), blocks)
        {
            return Ok(Super::Damaged);
        }
        Ok(Super::Good(seq))
    }

    // Take the fields of superblock `b`, which read_super found sound.
    fn take_super(inout self, b: Word) -> Result[(), Word] {
        let s = self.store.load(b)?;
        self.live = read_root(self.store, s, SB_TABLE);
        self.blocks = self.store.word(s, word_of(FS_HEAD_BLOCKS));
        self.root = self.live.root;
        self.seq = self.store.word(s, SB_SEQ);
        self.next_ino = self.store.word(s, SB_NEXT_INO);
        self.inodes = self.store.word(s, SB_INODES);
        self.boot = read_boot(self.store, s);
        Ok(())
    }

    // The highest commit of a sound superblock on the disk now, read
    // afresh (E_IO if neither is sound): for a checker that reads while
    // the file server writes, to tell whether a commit came between.
    pub fn newest_seq(inout self) -> Result[Word, Word] {
        let mut newest: Option[Word] = None;
        for b in 0..SUPERS {
            self.store.forget(b);
            if let Super::Good(seq) = self.read_super(b)? {
                newest = match newest {
                    Some(n) => Some(n.max(seq)),
                    None => Some(seq),
                };
            }
        }
        newest.ok_or(E_IO)
    }

    // Mark the superblocks in use, so that nothing else is put there.
    fn mark_supers(inout self) {
        for b in 0..SUPERS {
            self.used.set(b);
        }
    }

    // Mark the boot record's blocks in use; boot_fits has said they are
    // blocks of this disk.
    fn mark_boot(inout self) {
        if let Some(boot) = self.boot {
            let mut b = boot.first;
            while b < boot.first + boot.count {
                self.used.set(b);
                b += 1;
            }
        }
    }

    // Whether `b` is a block the tree or a file may have.
    fn in_range(self, b: Word) -> bool {
        FS_SUPERS <= b && b < self.blocks
    }

    // Mark node `b` and everything under it in use: E_IO for a node that
    // is damaged, at the wrong level (`level`, or any at the root: -1),
    // not of the sum `sum` its parent (or the root table) records, or has
    // a key out of its place (`last` is the last one met), or a block used
    // twice. With `hold`, for the older superblock's tree
    // after the mounted one's: a block already in use but not held ends
    // its branch, since the mounted tree has it and, copied on write, it
    // is the same node with the same nodes under it; every other block is
    // held as well, and one held twice is used twice.
    fn walk(inout self, b: Word, level: Word, sum: Word, hold: bool, inout last: Key) -> Result[(), Word] {
        if !self.in_range(b) {
            return Err(E_IO);
        }
        if self.used.has(b) {
            return if hold && !self.held.has(b) { Ok(()) } else { Err(E_IO) };
        }
        self.mark(b, hold);
        let s = self.node(b)?;
        let here = node::level(self.store, s);
        if (level >= 0 && here != level) || here < 0 || here >= DEPTH || self.store.word(s, N_SUM) != sum {
            return Err(E_IO); // and so the walk goes at most DEPTH deep
        }
        let n = node::count(self.store, s);
        let inner = here > 0;
        let mut pos = node::ITEMS;
        for _ in 0..n {
            let s = self.node(b)?; // the walk below may have moved it
            let size = node::size(self.store, s, pos);
            let next = pos + size;
            let klen = node::klen(self.store, s, pos);
            if size > SIZED_MAX {
                return Err(E_IO); // a split might not make room (Fs::room_at)
            }
            // The walk meets the keys in order: each is past the last one
            // met, but for a leaf's first, which may be its parent's. An
            // inner node's first bounds nothing, no search reads it, and a
            // sound one may be past the next (check::collect).
            let first = pos == node::ITEMS;
            if !(inner && first) {
                let order = node::cmp_key(self.store, s, pos, last.words());
                if order == Trit::Neg || (order == Trit::Zero && !first) {
                    return Err(E_IO);
                }
                node::key_into(self.store, s, pos, inout last);
            }
            if inner {
                if node::vlen(self.store, s, pos) != CHILD_WORDS {
                    return Err(E_IO); // and no word past it is read
                }
                let child = node::value(self.store, s, pos, CH_BLOCK);
                let sum = node::value(self.store, s, pos, CH_SUM);
                self.walk(child, here - 1, sum, hold, inout last)?;
            } else if klen >= 2 && self.store.word(s, pos + IT_KEY + 1) == K_EXTENT {
                // What frees or reads an extent goes by its kind alone.
                if klen != 3 {
                    return Err(E_IO);
                }
                // Only an extent names blocks: an inline value is the
                // leaf's own words, under the leaf's sum, checked above.
                let (start, len) = self.leaf_extent(s, pos).ok_or(E_IO)?;
                let mut d = start;
                while d < start + len {
                    // A block of the file the mounted tree has too is
                    // passed by; any other already in use is used twice.
                    if !self.used.has(d) {
                        self.mark(d, hold);
                    } else if !hold || self.held.has(d) {
                        return Err(E_IO);
                    }
                    d += 1;
                }
            }
            pos = next;
        }
        Ok(())
    }

    // The blocks, first and how many, of the extent at `pos` of the leaf
    // in slot `s`, if it is a sound one (extent_ok). Only its head is
    // read (ExtentHead): its sums are the reads' to check, not the
    // mount's.
    fn leaf_extent(self, s: Word, pos: Word) -> Option[(Word, Word)] {
        let n = node::vlen(self.store, s, pos);
        let mut w = [0; EX_SUMS];
        if n < EX_SUMS {
            return None; // and no word of another item is read
        }
        for i in 0..EX_SUMS {
            w[i] = node::value(self.store, s, pos, i);
        }
        let leaf_seq = self.store.word(s, N_SEQ);
        let e = ExtentHead::of(w[..], n)?;
        // The Rust's `in_range` closure, FS_SUPERS..blocks, as closed
        // ends (extent.tst).
        if extent_ok(e, leaf_seq, FS_SUPERS, self.blocks - 1) {
            Some((e.start, e.len))
        } else {
            None
        }
    }

    // Mark block `b` in use, and held with `hold`.
    fn mark(inout self, b: Word, hold: bool) {
        self.used.set(b);
        if hold {
            self.held.set(b);
        }
    }

    // Node `b`'s slot, its sum checked if it was just read.
    pub fn node(inout self, b: Word) -> Result[Word, Word] {
        let s = self.store.load(b)?;
        if !self.store.checked(s) {
            match node::verify(self.store, s) {
                Ok(_) => {}
                Err(e) => {
                    self.bad_block = b;
                    return Err(e);
                }
            }
            self.store.set_checked(s);
            self.store.set_node(s);
        }
        Ok(s)
    }

    // Node `b`'s slot, as `node`, reached from a parent, or for the live
    // root from the root table, that records its sum as `sum`: E_IO if it
    // is not the node written there (a lost or misplaced write of a sound
    // node). Not compared: a fresh node, whose sum is filled in at the
    // commit, and a root that is not the live one (the child `delete`
    // gave way to, compared when it took over). The fresh set is asked
    // only when the sums differ: a read asks for every level.
    pub fn child(inout self, b: Word, sum: Word) -> Result[Word, Word] {
        let s = self.node(b)?;
        if self.store.word(s, N_SUM) != sum && !self.fresh.has(b) && !(b == self.root && b != self.live.root) {
            self.bad_block = b;
            return Err(E_IO);
        }
        Ok(s)
    }

    // Whether no more than the reserve is free, so that only a call with
    // the reserve open may allocate.
    fn short(self) -> bool {
        self.free_blocks() <= self.reserve()
    }

    // Open the reserve, for an operation that frees space, which on a
    // full disk still needs blocks to copy the nodes it changes before
    // the commit gives back what it freed: whether it was open, which the
    // caller puts back (`reserve_open = was`) when the operation is done,
    // whether it worked or not. It opens for the operation, not the whole
    // call, because one transaction can free and then write. The Rust's
    // `with_reserve` runs a closure between the two, which Tryst has not
    // yet (stage 3).
    pub fn open_reserve(inout self) -> bool {
        let was = self.reserve_open;
        self.reserve_open = true;
        was
    }

    // A free block, fresh: one after `near` if there is one, else the
    // first free one. E_NOSPC if there are none, or none beyond the
    // reserve for a call that has not opened it.
    pub fn alloc(inout self, near: Word) -> Result[Word, Word] {
        if !self.reserve_open && self.short() {
            return Err(E_NOSPC);
        }
        let start = if self.in_range(near) { near } else { self.rotor };
        let b = match self.used.first_clear(start, self.blocks) {
            Some(b) => b,
            None => self.used.first_clear(FS_SUPERS, start).ok_or(E_NOSPC)?,
        };
        self.used.set(b);
        self.fresh.set(b);
        self.rotor = b + 1;
        Ok(b)
    }

    // A free block for a node of the tree, fresh: the last free one.
    // Nodes are taken from the end of the disk and data from the start,
    // so that copying a node at every change does not scatter free blocks
    // among a file's. E_NOSPC as for alloc.
    pub fn alloc_node(inout self) -> Result[Word, Word] {
        if !self.reserve_open && self.short() {
            return Err(E_NOSPC);
        }
        let b = self.used.last_clear(FS_SUPERS, self.blocks).ok_or(E_NOSPC)?;
        self.used.set(b);
        self.fresh.set(b);
        Ok(b)
    }

    // Block `b` if it is free, fresh: for growing an extent in place.
    // False, as for a block in use, when alloc would say E_NOSPC; the
    // caller then asks it, and it does.
    pub fn alloc_at(inout self, b: Word) -> bool {
        if !self.in_range(b) || self.used.has(b) || !self.reserve_open && self.short() {
            return false;
        }
        self.used.set(b);
        self.fresh.set(b);
        true
    }

    // Stop using block `b`: at once if it is fresh, else at the commit.
    pub fn release(inout self, b: Word) {
        if self.fresh.has(b) {
            self.fresh.clear(b);
            self.used.clear(b);
            self.store.forget(b);
        } else {
            self.freed.set(b);
        }
    }

    pub fn is_fresh(self, b: Word) -> bool {
        self.fresh.has(b)
    }

    // Node `b`, ready to change: itself if it is fresh, else a copy in a
    // fresh block, `b` to be freed at the commit. The block it is in now.
    pub fn cow(inout self, b: Word) -> Result[Word, Word] {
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

    // Whether this call has changed anything.
    pub fn changed(self) -> bool {
        !self.fresh.is_empty()
            || !self.freed.is_empty()
            || self.root != self.live.root
            || self.next_ino != self.committed.next_ino
            || self.inodes != self.committed.inodes
            || self.boot != self.committed.boot
    }

    // The commit a change made now goes out in: the next one, which a
    // call's new nodes are sealed with, and an extent born in this call
    // records as its birth.
    pub fn this_commit(self) -> Word {
        self.seq + 1
    }

    // Put what this call did on the disk: every changed block, then the
    // superblock naming the new root, in the block the last commit did
    // not write. Each new node is sealed first, children before parents.
    // Then the blocks held since the commit before are free, and those
    // this one freed are held in their place. E_IO if the disk refused
    // it, after which nothing of the call is left in memory and the
    // filesystem must be mounted again. One write of a superblock per
    // call, so that the answer can say what happened.
    pub fn commit(inout self) -> Result[(), Word] {
        if !self.changed() {
            return Ok(());
        }
        self.write_commit()
    }

    // Write the release commit if one is due: a commit of nothing, so that
    // both superblocks name the tree and the blocks held for the older
    // one are free. Due when fewer blocks are free beyond the reserve than
    // are held. Called at the start of a call that may change the
    // filesystem, before it changes anything. E_IO if the disk refuses it.
    pub fn settle(inout self) -> Result[(), Word] {
        // The counts read here are kept as blocks change (Bits::len). The
        // walk of the words that checks them would cost every changing call
        // of a shipped server, so only tests and a checks build make it.
        debug_assert_eq(self.used.len(), self.used.count(self.blocks));
        debug_assert_eq(self.held.len(), self.held.count(self.blocks));
        if self.changed() || self.held.is_empty() || self.free_blocks() >= self.reserve() + self.held_count() {
            return Ok(());
        }
        self.write_commit()
    }

    // commit, then a commit of nothing, so that both superblocks hold this
    // state: for a disk made or changed on the host, which then names one
    // tree from either, and has the boot record in block 0 whichever block
    // the first commit wrote.
    pub fn commit_both(inout self) -> Result[(), Word] {
        self.commit()?;
        self.write_commit()
    }

    // The commit itself, whether anything changed or not.
    fn write_commit(inout self) -> Result[(), Word] {
        let seq = self.this_commit();
        self.store.set_seq(seq);
        // The live entry changes in place, and goes back if the disk
        // refuses.
        let was_root = self.live.root;
        let was_sum = self.live.sum;
        let written = match self.seal_tree(seq) {
            Ok(sum) => {
                self.live.root = self.root;
                self.live.sum = sum;
                self.write_super(seq)
            }
            Err(e) => Err(e),
        };
        if let Err(e) = written {
            // Nothing of the refused call is left for a later commit: its
            // fresh blocks may hold older sealed nodes on the disk. A
            // refused release has nothing to forget: its commit had none
            // fresh or freed, and what it held stays held.
            self.mounted = false;
            self.live.root = was_root;
            self.live.sum = was_sum;
            self.abort();
            return Err(e);
        }
        self.seq = seq;
        self.super_used = super_block(seq);
        self.supers[self.super_used] = Super::Good(seq);
        self.used.remove_all(self.held);
        self.held.empty();
        self.held.add_all(self.freed);
        self.freed.empty();
        self.fresh.empty();
        self.committed = Head { next_ino: self.next_ino, inodes: self.inodes, boot: self.boot };
        Ok(())
    }

    // Seal every fresh node of the tree for commit `seq`, children first,
    // writing each one's sum into its parent: the root's sum. An unchanged
    // live root keeps the sum the root table records, not one read from
    // its block, so that a lost write of it is not recorded as sound; the
    // other root that is not fresh, the child `delete` gave way to, has
    // the sum its parent recorded, compared then. Fresh nodes hang only
    // from fresh parents, so the walk goes down into fresh children alone.
    // Not recursive, so that the file server's stack stays bounded: a
    // stack of each node's block and the position of the child it is at,
    // and every slot found again after a load, which may have moved it.
    fn seal_tree(inout self, seq: Word) -> Result[Word, Word] {
        if self.root == self.live.root {
            return Ok(self.live.sum); // not fresh: the live root is in use
        }
        let mut block = [0; DEPTH];
        let mut pos = [0; DEPTH];
        block[0] = self.root;
        pos[0] = node::ITEMS;
        let mut top = 0; // the stack's last entry
        let mut sealed: Option[Word] = None; // the child just sealed's sum
        loop {
            // The one load: an item taken or a sum put back is a turn.
            let b = block[top];
            let p = pos[top];
            let s = self.node(b)?;
            if let Some(sum) = sealed {
                sealed = None;
                let at = node::value_at(self.store, s, p) + CH_SUM;
                self.store.set_word(s, at, sum);
                pos[top] = p + node::size(self.store, s, p);
                continue;
            }
            let fresh = self.fresh.has(b); // only the root may not be
            if fresh && node::level(self.store, s) > 0 && p < node::end(self.store, s) {
                let c = node::value(self.store, s, p, CH_BLOCK);
                if self.fresh.has(c) {
                    if top + 1 == DEPTH {
                        return Err(E_IO);
                    }
                    top += 1;
                    block[top] = c;
                    pos[top] = node::ITEMS;
                } else {
                    pos[top] = p + node::size(self.store, s, p);
                }
                continue;
            }
            if fresh {
                node::seal(inout self.store, s, seq);
            }
            let sum = self.store.word(s, N_SUM);
            if top == 0 {
                return Ok(sum);
            }
            top -= 1;
            sealed = Some(sum);
        }
    }

    // Flush every changed block, then write superblock `seq` and flush it:
    // the superblock goes on the disk only once the tree it names is all
    // there. It is made from zeros, not read, so nothing of a damaged one
    // is left behind, and the other superblock is not touched.
    fn write_super(inout self, seq: Word) -> Result[(), Word] {
        self.store.flush()?;
        let s = self.store.zeros(super_block(seq))?;
        self.store.set_word(s, word_of(FS_HEAD_MAGIC), FS_MAGIC);
        self.store.set_word(s, word_of(FS_HEAD_VERSION), FS_VERSION);
        self.store.set_word(s, word_of(FS_HEAD_BLOCKS), self.blocks);
        // The boot record's words; word 8 after them stays 0.
        let boot = self.boot;
        if let Some(b) = boot {
            self.store.set_word(s, word_of(FS_HEAD_BOOT), BOOT_MAGIC);
            self.store.set_word(s, word_of(BOOT_FIRST), b.first);
            self.store.set_word(s, word_of(BOOT_COUNT), b.count);
            self.store.set_word(s, word_of(BOOT_PAGE), b.page);
            self.store.set_word(s, word_of(BOOT_ENTRY), b.entry);
        }
        write_root(inout self.store, s, SB_TABLE, self.live);
        self.store.set_word(s, SB_SEQ, seq);
        self.store.set_word(s, SB_NEXT_INO, self.next_ino);
        self.store.set_word(s, SB_INODES, self.inodes);
        let sum = self.store.sum_words(s, SB_WORDS, SB_SUM);
        self.store.set_word(s, SB_SUM, sum);
        self.store.flush()
    }

    // Forget what this call did: the disk still holds the tree as the
    // last commit left it.
    pub fn abort(inout self) {
        self.forget_cached();
        self.store.discard();
        self.used.remove_all(self.fresh);
        self.fresh.empty();
        self.freed.empty();
        self.root = self.live.root;
        self.next_ino = self.committed.next_ino;
        self.inodes = self.committed.inodes;
        self.boot = self.committed.boot;
    }

    // Forget what the caches hold of the record of key `k`, which is
    // changing: an inode's own record, or a file's extents; and every
    // inline value's place, since the change may move any of them
    // (`generation`). Every change to the tree (put, size_value, delete,
    // and the splits they make) starts here.
    pub fn forget_for(inout self, k: Key) {
        self.generation = self.generation.wrapping_add(1);
        let ino = k.ino();
        let kind = k.kind();
        if kind == K_INODE {
            for i in 0..CACHED {
                let gone = match self.icache[i] {
                    Some(n) => n.ino == ino,
                    None => false,
                };
                if gone {
                    self.icache[i] = None;
                }
            }
        } else if kind == K_EXTENT {
            for i in 0..CACHED {
                let gone = match self.ecache[i] {
                    Some(e) => e.ino == ino,
                    None => false,
                };
                if gone {
                    self.ecache[i] = None;
                }
            }
        }
    }

    // Forget every inode, extent and inline value's place cached, and the
    // leaf cursor: the tree is not what it was (an abort, a mount, a
    // reset).
    pub fn forget_cached(inout self) {
        for i in 0..CACHED {
            self.icache[i] = None;
            self.ecache[i] = None;
            self.vcache[i] = None;
        }
        self.cursor = None;
    }

    // The cache slot holding inode `ino`'s record, if one does.
    pub fn cached_inode(self, ino: Word) -> Option[Word] {
        for i in 0..CACHED {
            if let Some(n) = self.icache[i] {
                if n.ino == ino {
                    return Some(i);
                }
            }
        }
        None
    }

    pub fn cache_inode(inout self, node: Inode) {
        let k = match self.cached_inode(node.ino) {
            Some(k) => k,
            None => {
                self.inext = (self.inext + 1) % CACHED;
                self.inext
            }
        };
        self.icache[k] = Some(node);
    }

    // Keep extent `e` of inode `ino`, whose first file block is `first`.
    pub fn cache_extent(inout self, ino: Word, first: Word, e: Extent) {
        self.enext = (self.enext + 1) % CACHED;
        self.ecache[self.enext] = Some(CachedExtent { ino: ino, first: first, e: e });
    }

    // How many blocks are free, counting those this call freed and those
    // held as used: none of them can be had now. Kept as blocks change
    // (Bits::len), so reading it costs the same on any disk.
    pub fn free_blocks(self) -> Word {
        self.blocks - self.used.len()
    }

    // Whether block `b` is in use.
    pub fn in_use(self, b: Word) -> bool {
        self.used.has(b)
    }

    // Whether block `b` is held: freed by the last commit, or used by the
    // older superblock's tree alone, and so in use until the next.
    pub fn is_held(self, b: Word) -> bool {
        self.held.has(b)
    }

    // How many blocks are held, kept as they change (Bits::len).
    pub fn held_count(self) -> Word {
        self.held.len()
    }
}

// Tests.

const WORD_MAX: Word = 3812798742493;

// The superblock a commit goes to, pinned before the parity moved off
// `&` (#220): negatives and a word's edges as `seq & 1` gave.
#[test]
fn super_block_is_the_parity_it_always_was() {
    let seqs = [-WORD_MAX, -3, -2, -1, 0, 1, 2, 3, WORD_MAX];
    let want = [1, 1, 0, 1, 0, 1, 0, 1, 1];
    for i in 0..seqs.len() {
        assert_eq(super_block(seqs[i]), want[i]);
    }
}
