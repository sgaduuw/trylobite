// crates/tryfs/src/ops.rs: inodes, directories, paths and files, on the
// tree.
//
// Each operation changes the tree within the caller's transaction: the
// caller commits once the whole call has worked, or aborts.
//
// A directory's entries are its items [dir, K_DIRENT, name...], in name
// order; `.` and `..` are not stored, but answered from the directory
// itself and its IN_PARENT. A directory's size is its entry count, `.`
// and `..` included, and its links are 2 and one for each
// subdirectory's `..`. A file's data is its extents (data.tst), or its
// inline value (inline.tst).
//
// Three of the Rust's functions take closures, which Tryst has not yet
// (stage 3): `with_inode` lends the cached record to one, so here it
// gives the cache slot the record is in, for the caller to read in
// place; `walk_path_with` asks one whether a directory may be searched,
// so here it asks a `Search`; and `note_read` asks one for the time, so
// here it asks a `Clock`. `with_reserve` runs one with the reserve open:
// here the reserve is opened (Fs::open_reserve) and put back around a
// function of its own.

use layout::K_DIRENT;
use layout::INODE_WORDS;
use layout::DE_INO;
use layout::T_DIR;
use layout::ROOT_INO;
use layout::NO_INO;
use layout::E_IO;
use layout::E_NOENT;
use layout::E_NOTDIR;
use layout::E_ISDIR;
use layout::E_INVAL;
use layout::E_NAMETOOLONG;
use layout::E_EXIST;
use layout::E_NOTEMPTY;
use layout::E_ACCES;
use fs::Fs;
use fs::Inode;
use fs::Time;
use key::Key;
use key::NAME_LEN;
use store::Store;
use tree::Item;

// Code points: '.', '/', ' ' and DEL.
const DOT: Tryte = 46;
const SLASH: Tryte = 47;
const SPACE: Tryte = 32;
const DEL: Tryte = 127;

// Whether `name` is `.` or `..`.
pub fn is_dots(name: [Tryte]) -> bool {
    (name.len() == 1 && name[0] == DOT) || (name.len() == 2 && name[0] == DOT && name[1] == DOT)
}

// Whether `name` may be a new entry's: 1 to NAME_MAX code points, none a
// space, a slash or a control character, and not `.` or `..`.
pub fn name_ok(name: [Tryte]) -> Result[(), Word] {
    if name.len() > NAME_LEN {
        return Err(E_NAMETOOLONG);
    }
    if name.len() == 0 || is_dots(name) {
        return Err(E_INVAL);
    }
    for i in 0..name.len() {
        let c = name[i];
        if c <= SPACE || c == SLASH || c == DEL {
            return Err(E_INVAL);
        }
    }
    Ok(())
}

// Where a path's last name is, after the rest has been followed.
pub struct Last {
    // The directory it is in.
    pub dir: Word,
    // Its first code point's index in the path, and one past its last;
    // equal for a path with no last name (the root, or empty).
    pub start: Word,
    pub end: Word,
}

// Whether a directory may be searched, for Fs::walk_path_with: the
// Rust's closure.
pub trait Search {
    fn may(self, dir: Inode) -> bool;
}

// Every directory may be: walk_path's.
pub struct Anyone {}

impl Search for Anyone {
    fn may(self, _dir: Inode) -> bool {
        true
    }
}

// The time a read is noted at, for Fs::note_read, asked only when the
// read is due: the Rust's closure.
pub trait Clock {
    fn now(inout self) -> Time;
}

impl[S: Store] Fs[S] {
    // Inode `ino`'s record: E_IO if there is none. A copy, for a caller
    // that changes it and puts it back; one that only reads it uses
    // with_inode.
    pub fn iget(inout self, ino: Word) -> Result[Inode, Word] {
        let k = self.with_inode(ino)?;
        match self.icache[k] {
            Some(node) => Ok(node),
            None => Err(E_IO),
        }
    }

    // The cache slot holding inode `ino`'s record, read in first if it is
    // not cached: what a reader of a few fields wants, reading them in
    // place (`self.icache[k]`) rather than copying the record out. E_IO
    // for no such inode, and for a slot that cannot be empty here. The
    // slot holds the record until the next change to the tree, which
    // drops or replaces it first (forget_for, iput; an abort forgets
    // all). The Rust lends the record to a closure instead.
    pub fn with_inode(inout self, ino: Word) -> Result[Word, Word] {
        let k = match self.cached_inode(ino) {
            Some(k) => k,
            None => self.read_inode(ino)?,
        };
        if self.icache[k].is_none() {
            return Err(E_IO);
        }
        Ok(k)
    }

    // Read inode `ino`'s record into the cache: its slot there.
    fn read_inode(inout self, ino: Word) -> Result[Word, Word] {
        let mut it = Item::new();
        if !self.get(Key::inode(ino), inout it)? || it.len != INODE_WORDS {
            return Err(E_IO);
        }
        self.cache_inode(Inode::from_words(ino, it.value()));
        self.cached_inode(ino).ok_or(E_IO)
    }

    // Store an inode's record.
    pub fn iput(inout self, node: Inode) -> Result[(), Word] {
        let w = node.to_words();
        self.put(Key::inode(node.ino), w[..])?;
        self.cache_inode(node);
        Ok(())
    }

    // A new inode, stored: a directory with `parent` as its parent and 2
    // links, or a file with 1; its times all now.
    pub fn new_inode(inout self, typ: Word, mode: Word, parent: Word) -> Result[Inode, Word] {
        let ino = self.next_ino;
        let dir = typ == T_DIR;
        let node = Inode {
            ino: ino,
            typ: typ,
            mode: mode,
            uid: self.owner.0,
            gid: self.owner.1,
            links: if dir { 2 } else { 1 },
            size: if dir { 2 } else { 0 },
            atime: self.now,
            mtime: self.now,
            ctime: self.now,
            btime: self.now,
            parent: if dir { parent } else { NO_INO },
        };
        self.iput(node)?;
        self.next_ino += 1;
        self.inodes += 1;
        Ok(node)
    }

    // What `name` names in directory `dir`: its inode, or None.
    pub fn lookup(inout self, dir: Inode, name: [Tryte]) -> Result[Option[Word], Word] {
        if !dir.is_dir() {
            return Err(E_NOTDIR);
        }
        if name.len() == 1 && name[0] == DOT {
            return Ok(Some(dir.ino));
        }
        if name.len() == 2 && name[0] == DOT && name[1] == DOT {
            return Ok(Some(dir.parent));
        }
        if name.len() > NAME_LEN {
            return Err(E_NAMETOOLONG);
        }
        let mut it = Item::new();
        if self.get(Key::dirent(dir.ino, name), inout it)? {
            Ok(Some(it.value[DE_INO]))
        } else {
            Ok(None)
        }
    }

    // Follow `path` from `cwd` (or the root, for a path starting with a
    // slash) up to its last name. E_NOENT for an empty path or a name not
    // there on the way, E_NOTDIR for one that is not a directory,
    // E_NAMETOOLONG for one too long.
    pub fn walk_path(inout self, cwd: Word, path: [Tryte]) -> Result[Last, Word] {
        self.walk_path_with(cwd, path, Anyone {})
    }

    // walk_path, asking `search` of each directory it looks a name up in,
    // the last one included (not when the path has no last name, as `/`):
    // E_ACCES as soon as it says no. The file server's check for search
    // permission (x) on a directory.
    pub fn walk_path_with[P: Search](inout self, cwd: Word, path: [Tryte], search: P) -> Result[Last, Word] {
        if path.len() == 0 {
            return Err(E_NOENT);
        }
        let mut dir = if path[0] == SLASH { ROOT_INO } else { cwd };
        let mut i = 0;
        loop {
            while i < path.len() && path[i] == SLASH {
                i += 1;
            }
            let start = i;
            while i < path.len() && path[i] != SLASH {
                i += 1;
            }
            let end = i;
            while i < path.len() && path[i] == SLASH {
                i += 1;
            }
            if i == path.len() {
                if start < end {
                    let here = self.iget(dir)?;
                    if !search.may(here) {
                        return Err(E_ACCES);
                    }
                }
                return Ok(Last { dir: dir, start: start, end: end });
            }
            let here = self.iget(dir)?;
            if !search.may(here) {
                return Err(E_ACCES);
            }
            match self.lookup(here, path[start..end])? {
                Some(next) => dir = next,
                None => return Err(E_NOENT),
            }
            if !self.iget(dir)?.is_dir() {
                return Err(E_NOTDIR);
            }
        }
    }

    // What `path` names, from `cwd`: its inode. E_NOENT if it is not
    // there, and the failures of walk_path.
    pub fn resolve(inout self, cwd: Word, path: [Tryte]) -> Result[Word, Word] {
        let last = self.walk_path(cwd, path)?;
        if last.start == last.end {
            return Ok(last.dir); // the root, or a path of slashes
        }
        let dir = self.iget(last.dir)?;
        self.lookup(dir, path[last.start..last.end])?.ok_or(E_NOENT)
    }

    // Make `name` in directory `dir` a new file or directory (`typ`), with
    // permissions `mode`: E_EXIST if the name is taken, E_INVAL or
    // E_NAMETOOLONG for a name that may not be one, E_NOSPC.
    pub fn create(inout self, dir: Word, name: [Tryte], typ: Word, mode: Word) -> Result[Inode, Word] {
        let mut parent = self.iget(dir)?;
        if !parent.is_dir() {
            return Err(E_NOTDIR);
        }
        if self.lookup(parent, name)?.is_some() {
            return Err(E_EXIST);
        }
        name_ok(name)?;
        let node = self.new_inode(typ, mode, dir)?;
        self.link(inout parent, name, node)?;
        if node.is_dir() {
            parent.links += 1; // its ..
        }
        self.iput(parent)?;
        Ok(node)
    }

    // Enter `node` in directory `parent` as `name`; the caller stores the
    // directory's record.
    fn link(inout self, inout parent: Inode, name: [Tryte], node: Inode) -> Result[(), Word] {
        let v = [node.ino, node.typ];
        self.put(Key::dirent(parent.ino, name), v[..])?;
        parent.size += 1;
        parent.mtime = self.now;
        parent.ctime = self.now;
        Ok(())
    }

    // Take `name` out of directory `parent`; the caller stores the
    // directory's record.
    fn unlink_entry(inout self, inout parent: Inode, name: [Tryte]) -> Result[(), Word] {
        if !self.delete(Key::dirent(parent.ino, name))? {
            return Err(E_NOENT);
        }
        parent.size -= 1;
        parent.mtime = self.now;
        parent.ctime = self.now;
        Ok(())
    }

    // One name of `node` fewer: when it has none left, it goes, and its
    // blocks with it.
    fn drop_link(inout self, sink mut node: Inode) -> Result[(), Word] {
        node.links -= 1;
        if node.links > 0 && !node.is_dir() {
            node.ctime = self.now;
            return self.iput(node);
        }
        self.free_data(node.ino, 0)?;
        self.delete(Key::inode(node.ino))?;
        self.inodes -= 1;
        Ok(())
    }

    // Remove file `name` from directory `dir`: E_NOENT, E_ISDIR, E_INVAL
    // for `.` or `..`. It frees space, so it may use the reserve.
    pub fn unlink(inout self, dir: Word, name: [Tryte]) -> Result[(), Word] {
        let was = self.open_reserve();
        let r = self.unlink_open(dir, name);
        self.reserve_open = was;
        r
    }

    // unlink, the reserve open.
    fn unlink_open(inout self, dir: Word, name: [Tryte]) -> Result[(), Word] {
        let mut parent = self.iget(dir)?;
        if is_dots(name) {
            return Err(E_INVAL);
        }
        let ino = self.lookup(parent, name)?.ok_or(E_NOENT)?;
        let node = self.iget(ino)?;
        if node.is_dir() {
            return Err(E_ISDIR);
        }
        self.unlink_entry(inout parent, name)?;
        self.iput(parent)?;
        self.drop_link(node)
    }

    // Whether directory `dir` holds nothing but `.` and `..`.
    pub fn dir_empty(inout self, dir: Word) -> Result[bool, Word] {
        let mut it = Item::new();
        let none: [Tryte; 1] = [0];
        let found = self.seek(Key::dirent(dir, none[0..0]), false, inout it)?;
        Ok(!(found && it.key.ino() == dir && it.key.kind() == K_DIRENT))
    }

    // Remove empty directory `name` from directory `dir`: E_NOENT,
    // E_NOTDIR, E_NOTEMPTY, E_INVAL for `.` or `..`. It frees space, so it
    // may use the reserve.
    pub fn rmdir(inout self, dir: Word, name: [Tryte]) -> Result[(), Word] {
        let was = self.open_reserve();
        let r = self.rmdir_open(dir, name);
        self.reserve_open = was;
        r
    }

    // rmdir, the reserve open.
    fn rmdir_open(inout self, dir: Word, name: [Tryte]) -> Result[(), Word] {
        let mut parent = self.iget(dir)?;
        if is_dots(name) {
            return Err(E_INVAL);
        }
        let ino = self.lookup(parent, name)?.ok_or(E_NOENT)?;
        let node = self.iget(ino)?;
        if !node.is_dir() {
            return Err(E_NOTDIR);
        }
        if !self.dir_empty(ino)? {
            return Err(E_NOTEMPTY);
        }
        self.unlink_entry(inout parent, name)?;
        parent.links -= 1; // its ..
        self.iput(parent)?;
        self.delete(Key::inode(ino))?;
        self.inodes -= 1;
        Ok(())
    }

    // Whether directory `dir` is `ancestor` or inside it.
    fn within(inout self, dir: Word, ancestor: Word) -> Result[bool, Word] {
        let mut dir = dir;
        // A negative count, from a damaged superblock, makes no turn.
        let turns = if self.inodes < 0 { 0 } else { self.inodes + 1 };
        for _ in 0..turns {
            if dir == ancestor {
                return Ok(true);
            }
            if dir == ROOT_INO {
                return Ok(false);
            }
            dir = self.iget(dir)?.parent;
        }
        Err(E_IO) // a loop of parents
    }

    // Give what `src` names in directory `fdir` the name `to` in
    // directory `tdir`, replacing a file of that name. E_NOENT, E_ISDIR
    // (to is a directory), E_EXIST (src is a directory and to exists),
    // E_INVAL (. or .., or a directory into itself), and the failures of
    // create for the new name. One that replaces a file frees space, so
    // it may use the reserve. (`src` is the Rust's `from`, a keyword in
    // Tryst.)
    pub fn rename(inout self, fdir: Word, src: [Tryte], tdir: Word, to: [Tryte]) -> Result[(), Word] {
        if is_dots(src) || is_dots(to) {
            return Err(E_INVAL);
        }
        let sdir = self.iget(fdir)?;
        let ino = self.lookup(sdir, src)?.ok_or(E_NOENT)?;
        let node = self.iget(ino)?;
        let dst = self.iget(tdir)?;
        if !dst.is_dir() {
            return Err(E_NOTDIR);
        }
        let old = self.lookup(dst, to)?;
        if old == Some(ino) {
            return Ok(()); // the same file: nothing to do
        }
        if let Some(old) = old {
            if node.is_dir() {
                return Err(E_EXIST);
            }
            if self.iget(old)?.is_dir() {
                return Err(E_ISDIR);
            }
        }
        name_ok(to)?;
        if node.is_dir() && self.within(tdir, ino)? {
            return Err(E_INVAL);
        }
        // A replacing rename needs no split: rename_into writes the new
        // entry over the one it replaces, the same key and value size, and
        // every inode record is the same size, so each leaf it touches is
        // written in place once copied, and its deletes only take items
        // out. Only the copies come from the reserve.
        if old.is_some() {
            let was = self.open_reserve();
            let r = self.rename_into(sdir, src, tdir, to, node, old);
            self.reserve_open = was;
            r
        } else {
            self.rename_into(sdir, src, tdir, to, node, old)
        }
    }

    // The changing half of rename, once its checks have passed: move
    // `node`, named `src` in directory `sdir`, to `to` in directory
    // `tdir`, dropping file `old` that had that name.
    fn rename_into(
        inout self,
        sink mut sdir: Inode,
        src: [Tryte],
        tdir: Word,
        to: [Tryte],
        sink mut node: Inode,
        old: Option[Word],
    ) -> Result[(), Word] {
        let fdir = sdir.ino;
        // Out of the old directory.
        self.unlink_entry(inout sdir, src)?;
        if node.is_dir() && fdir != tdir {
            sdir.links -= 1;
        }
        self.iput(sdir)?;
        let mut dst = self.iget(tdir)?;
        if let Some(old) = old {
            // A file it replaces loses that name. The entry is written over
            // where it is, never taken out and put back, so its leaf cannot
            // empty and send it to a full neighbour that would split. The
            // directory keeps its size, as link and unlink_entry together
            // would leave it.
            let v = [node.ino, node.typ];
            self.put(Key::dirent(tdir, to), v[..])?;
            dst.mtime = self.now;
            dst.ctime = self.now;
            let gone = self.iget(old)?;
            self.drop_link(gone)?;
        } else {
            // Into the new one.
            self.link(inout dst, to, node)?;
        }
        if node.is_dir() && fdir != tdir {
            dst.links += 1;
            node.parent = tdir;
        }
        self.iput(dst)?;
        node.ctime = self.now;
        self.iput(node)
    }

    // The name directory `dir` has in its parent, into `out`: how many
    // code points. The root has none. (The Rust splits the name's words
    // with the store's `trytes`, through Key::name_with, which takes a
    // closure; key.tst's Key::name splits them itself.)
    pub fn name_in_parent(inout self, dir: Word, inout out: [Tryte; NAME_LEN]) -> Result[Word, Word] {
        let node = self.iget(dir)?;
        if dir == ROOT_INO {
            return Ok(0);
        }
        let mut it = Item::new();
        let none: [Tryte; 1] = [0];
        let mut k = Key::dirent(node.parent, none[0..0]);
        let mut strict = false;
        while self.seek(k, strict, inout it)? {
            if it.key.ino() != node.parent || it.key.kind() != K_DIRENT {
                break;
            }
            if it.value[DE_INO] == dir {
                return Ok(it.key.name(inout out));
            }
            k = it.key;
            strict = true;
        }
        Err(E_IO) // a directory its parent does not list
    }

    // The entry of directory `dir` after `after` (from the first with
    // None), `.` and `..` not counted, into `it`: whether there is one.
    pub fn next_entry(inout self, dir: Word, after: Option[Key], inout it: Item) -> Result[bool, Word] {
        let found = match after {
            Some(k) => self.seek(k, true, inout it)?,
            None => {
                let none: [Tryte; 1] = [0];
                self.seek(Key::dirent(dir, none[0..0]), false, inout it)?
            }
        };
        Ok(found && it.key.ino() == dir && it.key.kind() == K_DIRENT)
    }

    // Empty file `ino`: its blocks go, its size is 0. It frees space, so
    // it may use the reserve; what the caller writes after it may not.
    pub fn truncate(inout self, ino: Word) -> Result[(), Word] {
        let was = self.open_reserve();
        let r = self.truncate_open(ino);
        self.reserve_open = was;
        r
    }

    // truncate, the reserve open.
    fn truncate_open(inout self, ino: Word) -> Result[(), Word] {
        self.free_data(ino, 0)?;
        let mut node = self.iget(ino)?;
        node.size = 0;
        node.mtime = self.now;
        node.ctime = self.now;
        self.iput(node)
    }

    // Note that inode `ino` was read, if that is news: its access time
    // moves only while it is no later than its last change, as Linux's
    // relatime has it, so reading a file does not write the disk every
    // time. It moves only to a time past that change, too: with the clock
    // not past the file's times, the new access time would leave the file
    // still due, so every read would write one and record nothing a
    // reader can use. It may take the reserve, so that a full disk still
    // records reads.
    pub fn accessed(inout self, ino: Word) -> Result[(), Word] {
        let now = self.now;
        let k = self.with_inode(ino)?;
        let due = match self.icache[k] {
            Some(node) => !past_changes(node, node.atime) && past_changes(node, now),
            None => return Err(E_IO),
        };
        if !due {
            return Ok(());
        }
        let was = self.open_reserve();
        let r = self.touch(ino);
        self.reserve_open = was;
        r
    }

    // accessed's change, the reserve open.
    fn touch(inout self, ino: Word) -> Result[(), Word] {
        let mut node = self.iget(ino)?;
        node.atime = self.now;
        self.iput(node)
    }

    // Inode `ino` was read, by a call that changes nothing else: bring its
    // access time up if it is due (accessed), at the time `clock` gives,
    // asked only then, and commit that on its own. Best effort, so it
    // never fails: the read it notes has been served. Whatever stops it
    // (no block even in the reserve, a damaged node, a disk that refuses
    // the commit) drops the time, which aborts the call: safe because the
    // call changed nothing else, which is checked first rather than
    // trusted.
    pub fn note_read[C: Clock](inout self, ino: Word, inout clock: C) {
        if self.changed() {
            return;
        }
        if self.note_read_due(ino, inout clock).is_err() {
            self.abort();
        }
    }

    // note_read's work, its failures for note_read to drop.
    fn note_read_due[C: Clock](inout self, ino: Word, inout clock: C) -> Result[(), Word] {
        if self.atime_due(ino)? {
            self.now = clock.now();
            self.accessed(ino)?;
            self.commit()?;
        }
        Ok(())
    }

    // Whether a read should bring the access time up: whether it is no
    // later than the modification or change time.
    pub fn atime_due(inout self, ino: Word) -> Result[bool, Word] {
        let k = self.with_inode(ino)?;
        match self.icache[k] {
            Some(node) => Ok(!past_changes(node, node.atime)),
            None => Err(E_IO),
        }
    }
}

// Whether time `t` is later than both of `node`'s changes, its
// modification and its change time. The one predicate for relatime, so
// that whether a file is due and whether an access time ends that agree.
fn past_changes(node: Inode, t: Time) -> bool {
    later(t, node.mtime) && later(t, node.ctime)
}

fn later(a: Time, b: Time) -> bool {
    a.secs > b.secs || (a.secs == b.secs && a.nanos > b.nanos)
}
