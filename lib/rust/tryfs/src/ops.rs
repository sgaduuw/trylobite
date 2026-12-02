//! Inodes, directories, paths and files, on the tree.
//!
//! Each operation changes the tree within the caller's transaction: the
//! caller commits once the whole call has worked, or aborts.
//!
//! A directory's entries are its items [dir, K_DIRENT, name...], in name
//! order; `.` and `..` are not stored, but answered from the directory
//! itself and its IN_PARENT. A directory's size is its entry count, `.`
//! and `..` included, and its links are 2 and one for each
//! subdirectory's `..`. A file's data is its extents, [ino, K_EXTENT,
//! end] = [first block, length, birth, sums...] (see [`crate::extent`]):
//! file blocks end - length to end - 1, in disk blocks first to first +
//! length - 1. A file block no extent covers is a hole, and reads as
//! zeros.

use crate::extent::Extent;
use crate::fs::{Fs, Inode, Time};
use crate::key::{Key, NAME_LEN};
use crate::layout::*;
use crate::store::Store;
use crate::tree::{Item, VALUE_MAX};
use crate::Result;

const DOT: i32 = '.' as i32;
const SLASH: i32 = '/' as i32;

/// Whether `name` is `.` or `..`.
pub fn is_dots(name: &[i32]) -> bool {
    matches!(name, [DOT] | [DOT, DOT])
}

/// Whether `name` may be a new entry's: 1 to NAME_MAX code points, none
/// a space, a slash or a control character, and not `.` or `..`.
pub fn name_ok(name: &[i32]) -> Result<()> {
    if name.len() > NAME_LEN {
        return Err(E_NAMETOOLONG);
    }
    if name.is_empty() || is_dots(name) || name.iter().any(|&c| c <= ' ' as i32 || c == SLASH || c == 127) {
        return Err(E_INVAL);
    }
    Ok(())
}

/// Where a path's last name is, after the rest has been followed.
pub struct Last {
    /// The directory it is in.
    pub dir: i64,
    /// Its first code point's index in the path, and one past its last;
    /// equal for a path with no last name (the root, or empty).
    pub start: usize,
    pub end: usize,
}

impl<S: Store> Fs<S> {
    /// Inode `ino`'s record: E_IO if there is none.
    pub fn iget(&mut self, ino: i64) -> Result<Inode> {
        for node in self.icache.iter().flatten() {
            if node.ino == ino {
                return Ok(*node);
            }
        }
        let mut it = Item::new();
        if !self.get(&Key::inode(ino), &mut it)? || it.len != INODE_WORDS as usize {
            return Err(E_IO);
        }
        let node = Inode::from_words(ino, it.value());
        self.cache_inode(&node);
        Ok(node)
    }

    /// Store an inode's record.
    pub fn iput(&mut self, node: &Inode) -> Result<()> {
        self.put(&Key::inode(node.ino), &node.to_words())?;
        self.cache_inode(node);
        Ok(())
    }

    /// A new inode, stored: a directory with `parent` as its parent and
    /// 2 links, or a file with 1; its times all now.
    pub fn new_inode(&mut self, typ: i64, mode: i64, parent: i64) -> Result<Inode> {
        let ino = self.next_ino;
        let dir = typ == T_DIR;
        let node = Inode {
            ino,
            typ,
            mode,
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
        self.iput(&node)?;
        self.next_ino += 1;
        self.inodes += 1;
        Ok(node)
    }

    /// What `name` names in directory `dir`: its inode, or None.
    pub fn lookup(&mut self, dir: &Inode, name: &[i32]) -> Result<Option<i64>> {
        if !dir.is_dir() {
            return Err(E_NOTDIR);
        }
        match name {
            [DOT] => return Ok(Some(dir.ino)),
            [DOT, DOT] => return Ok(Some(dir.parent)),
            _ => {}
        }
        if name.len() > NAME_LEN {
            return Err(E_NAMETOOLONG);
        }
        let mut it = Item::new();
        if self.get(&Key::dirent(dir.ino, name), &mut it)? {
            Ok(Some(it.value[DE_INO as usize]))
        } else {
            Ok(None)
        }
    }

    /// Follow `path` from `cwd` (or the root, for a path starting with a
    /// slash) up to its last name. E_NOENT for an empty path or a name
    /// not there on the way, E_NOTDIR for one that is not a directory,
    /// E_NAMETOOLONG for one too long.
    pub fn walk_path(&mut self, cwd: i64, path: &[i32]) -> Result<Last> {
        self.walk_path_with(cwd, path, |_| true)
    }

    /// [`Fs::walk_path`], asking `search` of each directory it looks a
    /// name up in, the last one included (not when the path has no last
    /// name, as `/`): E_ACCES as soon as it says no. The file server's
    /// check for search permission (x) on a directory.
    pub fn walk_path_with(&mut self, cwd: i64, path: &[i32], search: impl Fn(&Inode) -> bool) -> Result<Last> {
        if path.is_empty() {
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
                if start < end && !search(&self.iget(dir)?) {
                    return Err(E_ACCES);
                }
                return Ok(Last { dir, start, end });
            }
            let here = self.iget(dir)?;
            if !search(&here) {
                return Err(E_ACCES);
            }
            match self.lookup(&here, &path[start..end])? {
                Some(next) => dir = next,
                None => return Err(E_NOENT),
            }
            if !self.iget(dir)?.is_dir() {
                return Err(E_NOTDIR);
            }
        }
    }

    /// What `path` names, from `cwd`: its inode. E_NOENT if it is not
    /// there, and the failures of [`Fs::walk_path`].
    pub fn resolve(&mut self, cwd: i64, path: &[i32]) -> Result<i64> {
        let last = self.walk_path(cwd, path)?;
        if last.start == last.end {
            return Ok(last.dir); // the root, or a path of slashes
        }
        let dir = self.iget(last.dir)?;
        self.lookup(&dir, &path[last.start..last.end])?.ok_or(E_NOENT)
    }

    /// Make `name` in directory `dir` a new file or directory (`typ`),
    /// with permissions `mode`: E_EXIST if the name is taken, E_INVAL or
    /// E_NAMETOOLONG for a name that may not be one, E_NOSPC.
    pub fn create(&mut self, dir: i64, name: &[i32], typ: i64, mode: i64) -> Result<Inode> {
        let mut parent = self.iget(dir)?;
        if !parent.is_dir() {
            return Err(E_NOTDIR);
        }
        if self.lookup(&parent, name)?.is_some() {
            return Err(E_EXIST);
        }
        name_ok(name)?;
        let node = self.new_inode(typ, mode, dir)?;
        self.link(&mut parent, name, &node)?;
        if node.is_dir() {
            parent.links += 1; // its ..
        }
        self.iput(&parent)?;
        Ok(node)
    }

    /// Enter `node` in directory `parent` as `name`; the caller stores
    /// the directory's record.
    fn link(&mut self, parent: &mut Inode, name: &[i32], node: &Inode) -> Result<()> {
        self.put(&Key::dirent(parent.ino, name), &[node.ino, node.typ])?;
        parent.size += 1;
        parent.mtime = self.now;
        parent.ctime = self.now;
        Ok(())
    }

    /// Take `name` out of directory `parent`; the caller stores the
    /// directory's record.
    fn unlink_entry(&mut self, parent: &mut Inode, name: &[i32]) -> Result<()> {
        if !self.delete(&Key::dirent(parent.ino, name))? {
            return Err(E_NOENT);
        }
        parent.size -= 1;
        parent.mtime = self.now;
        parent.ctime = self.now;
        Ok(())
    }

    /// One name of `node` fewer: when it has none left, it goes, and its
    /// blocks with it.
    fn drop_link(&mut self, mut node: Inode) -> Result<()> {
        node.links -= 1;
        if node.links > 0 && !node.is_dir() {
            node.ctime = self.now;
            return self.iput(&node);
        }
        self.free_data(node.ino, 0)?;
        self.delete(&Key::inode(node.ino))?;
        self.inodes -= 1;
        Ok(())
    }

    /// Remove file `name` from directory `dir`: E_NOENT, E_ISDIR, E_INVAL
    /// for `.` or `..`. It frees space, so it may use the reserve.
    pub fn unlink(&mut self, dir: i64, name: &[i32]) -> Result<()> {
        self.with_reserve(|fs| {
            let mut parent = fs.iget(dir)?;
            if is_dots(name) {
                return Err(E_INVAL);
            }
            let ino = fs.lookup(&parent, name)?.ok_or(E_NOENT)?;
            let node = fs.iget(ino)?;
            if node.is_dir() {
                return Err(E_ISDIR);
            }
            fs.unlink_entry(&mut parent, name)?;
            fs.iput(&parent)?;
            fs.drop_link(node)
        })
    }

    /// Whether directory `dir` holds nothing but `.` and `..`.
    pub fn dir_empty(&mut self, dir: i64) -> Result<bool> {
        let mut it = Item::new();
        let found = self.seek(&Key::dirent(dir, &[]), false, &mut it)?;
        Ok(!(found && it.key.ino() == dir && it.key.kind() == K_DIRENT))
    }

    /// Remove empty directory `name` from directory `dir`: E_NOENT,
    /// E_NOTDIR, E_NOTEMPTY, E_INVAL for `.` or `..`. It frees space, so
    /// it may use the reserve.
    pub fn rmdir(&mut self, dir: i64, name: &[i32]) -> Result<()> {
        self.with_reserve(|fs| {
            let mut parent = fs.iget(dir)?;
            if is_dots(name) {
                return Err(E_INVAL);
            }
            let ino = fs.lookup(&parent, name)?.ok_or(E_NOENT)?;
            let node = fs.iget(ino)?;
            if !node.is_dir() {
                return Err(E_NOTDIR);
            }
            if !fs.dir_empty(ino)? {
                return Err(E_NOTEMPTY);
            }
            fs.unlink_entry(&mut parent, name)?;
            parent.links -= 1; // its ..
            fs.iput(&parent)?;
            fs.delete(&Key::inode(ino))?;
            fs.inodes -= 1;
            Ok(())
        })
    }

    /// Whether directory `dir` is `ancestor` or inside it.
    fn within(&mut self, mut dir: i64, ancestor: i64) -> Result<bool> {
        for _ in 0..self.inodes + 1 {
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

    /// Give what `from` names in directory `fdir` the name `to` in
    /// directory `tdir`, replacing a file of that name. E_NOENT, E_ISDIR
    /// (to is a directory), E_EXIST (from is a directory and to exists),
    /// E_INVAL (. or .., or a directory into itself), and the failures of
    /// [`Fs::create`] for the new name. One that replaces a file frees
    /// space, so it may use the reserve.
    pub fn rename(&mut self, fdir: i64, from: &[i32], tdir: i64, to: &[i32]) -> Result<()> {
        if is_dots(from) || is_dots(to) {
            return Err(E_INVAL);
        }
        let src = self.iget(fdir)?;
        let ino = self.lookup(&src, from)?.ok_or(E_NOENT)?;
        let node = self.iget(ino)?;
        let dst = self.iget(tdir)?;
        if !dst.is_dir() {
            return Err(E_NOTDIR);
        }
        let old = self.lookup(&dst, to)?;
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
        // entry over the one it replaces, the same key and value size,
        // and every inode record is the same size, so each leaf it
        // touches is written in place once copied, and its deletes only
        // take items out. Only the copies come from the reserve.
        if old.is_some() {
            self.with_reserve(|fs| fs.rename_into(src, from, tdir, to, node, old))
        } else {
            self.rename_into(src, from, tdir, to, node, old)
        }
    }

    /// The changing half of [`Fs::rename`], once its checks have passed:
    /// move `node`, named `from` in directory `src`, to `to` in directory
    /// `tdir`, dropping file `old` that had that name.
    fn rename_into(
        &mut self,
        mut src: Inode,
        from: &[i32],
        tdir: i64,
        to: &[i32],
        mut node: Inode,
        old: Option<i64>,
    ) -> Result<()> {
        let fdir = src.ino;
        // Out of the old directory.
        self.unlink_entry(&mut src, from)?;
        if node.is_dir() && fdir != tdir {
            src.links -= 1;
        }
        self.iput(&src)?;
        let mut dst = self.iget(tdir)?;
        if let Some(old) = old {
            // A file it replaces loses that name. The entry is written
            // over where it is, never taken out and put back, so its leaf
            // cannot empty and send it to a full neighbour that would
            // split. The directory keeps its size, as link and
            // unlink_entry together would leave it.
            self.put(&Key::dirent(tdir, to), &[node.ino, node.typ])?;
            dst.mtime = self.now;
            dst.ctime = self.now;
            let gone = self.iget(old)?;
            self.drop_link(gone)?;
        } else {
            // Into the new one.
            self.link(&mut dst, to, &node)?;
        }
        if node.is_dir() && fdir != tdir {
            dst.links += 1;
            node.parent = tdir;
        }
        self.iput(&dst)?;
        node.ctime = self.now;
        self.iput(&node)
    }

    /// The name directory `dir` has in its parent, into `out`: how many
    /// code points. The root has none.
    pub fn name_in_parent(&mut self, dir: i64, out: &mut [i32; NAME_LEN]) -> Result<usize> {
        let node = self.iget(dir)?;
        if dir == ROOT_INO {
            return Ok(0);
        }
        let mut it = Item::new();
        let mut k = Key::dirent(node.parent, &[]);
        let mut strict = false;
        while self.seek(&k, strict, &mut it)? {
            if it.key.ino() != node.parent || it.key.kind() != K_DIRENT {
                break;
            }
            if it.value[DE_INO as usize] == dir {
                return Ok(it.key.name_with(out, |w| self.store.trytes(w)));
            }
            k = it.key;
            strict = true;
        }
        Err(E_IO) // a directory its parent does not list
    }

    /// The entry of directory `dir` after `after` (from the first with
    /// None), `.` and `..` not counted: its key and inode, or None at the
    /// end.
    pub fn next_entry(&mut self, dir: i64, after: Option<&Key>, it: &mut Item) -> Result<bool> {
        let found = match after {
            Some(k) => self.seek(k, true, it)?,
            None => self.seek(&Key::dirent(dir, &[]), false, it)?,
        };
        Ok(found && it.key.ino() == dir && it.key.kind() == K_DIRENT)
    }

    /// The disk block holding file block `fb` of inode `ino`, or NO_BLOCK
    /// for a hole.
    pub fn bmap(&mut self, ino: i64, fb: i64) -> Result<i64> {
        for &(i, first, len, start) in self.ecache.iter().flatten() {
            if i == ino && first <= fb && fb < first + len {
                return Ok(start + fb - first);
            }
        }
        let mut it = Item::new();
        if !self.seek(&Key::extent(ino, fb), true, &mut it)? {
            return Ok(NO_BLOCK);
        }
        let k = it.key;
        if k.ino() != ino || k.kind() != K_EXTENT {
            return Ok(NO_BLOCK);
        }
        let end = k.w[2];
        let e = Extent::from_value(it.value()).ok_or(E_IO)?;
        let first = e.first(end);
        if fb < first {
            return Ok(NO_BLOCK);
        }
        self.cache_extent((ino, first, e.len, e.start));
        Ok(e.start + fb - first)
    }

    /// The disk block holding file block `fb` of inode `ino`, allocating a
    /// zeroed one for a hole, next to the block before it if that is free
    /// (which grows its extent), else near it: the block, and whether it
    /// is new. E_NOSPC, E_FBIG past the largest file.
    pub fn bmap_alloc(&mut self, ino: i64, fb: i64) -> Result<(i64, bool)> {
        if !(0..FS_MAX_BLOCKS).contains(&fb) {
            return Err(E_FBIG);
        }
        let b = self.bmap(ino, fb)?;
        if b != NO_BLOCK {
            return Ok((b, false));
        }
        let mut it = Item::new();
        let before = Key::extent(ino, fb);
        if fb > 0 && self.get(&before, &mut it)? {
            // An extent ends right here: grow it if it has room and the
            // next disk block is free. It keeps its birth, and the new
            // block's sum starts at 0 (from_value leaves those past len so).
            let mut e = Extent::from_value(it.value()).ok_or(E_IO)?;
            let next = e.start + e.len;
            if e.len < EXT_MAX && self.alloc_at(next) {
                self.delete(&before)?;
                e.len += 1;
                self.put_extent(ino, fb + 1, &e, &mut it.value)?;
                self.store.zero(next)?;
                return Ok((next, true));
            }
            let b = self.alloc(next)?;
            return self.new_extent(ino, fb, b, &mut it.value);
        }
        let b = self.alloc(0)?;
        self.new_extent(ino, fb, b, &mut it.value)
    }

    /// A new extent of one block `b` for file block `fb`, born in the
    /// commit this call goes out in. `buf` is the caller's value buffer.
    fn new_extent(&mut self, ino: i64, fb: i64, b: i64, buf: &mut [i64; VALUE_MAX]) -> Result<(i64, bool)> {
        let e = Extent { start: b, len: 1, birth: self.this_commit(), sums: [0; EXT_MAX as usize] };
        self.put_extent(ino, fb + 1, &e, buf)?;
        self.store.zero(b)?;
        Ok((b, true))
    }

    /// Put extent `e` of inode `ino`, ending before file block `end`,
    /// through the caller's value buffer `buf`: a buffer of its own would
    /// be a second one on the file server's stack, which is tight, in the
    /// deepest chain of calls (a rename's free_data).
    fn put_extent(&mut self, ino: i64, end: i64, e: &Extent, buf: &mut [i64; VALUE_MAX]) -> Result<()> {
        let n = e.value(buf);
        self.put(&Key::extent(ino, end), &buf[..n])
    }

    /// Give back inode `ino`'s data blocks from file block `from` on.
    pub fn free_data(&mut self, ino: i64, from: i64) -> Result<()> {
        let mut it = Item::new();
        loop {
            if !self.seek(&Key::extent(ino, from), true, &mut it)? {
                return Ok(());
            }
            let k = it.key;
            if k.ino() != ino || k.kind() != K_EXTENT {
                return Ok(());
            }
            let end = k.w[2];
            let Some(e) = Extent::from_value(it.value()) else {
                return Err(E_IO);
            };
            let (start, len, first) = (e.start, e.len, e.first(end));
            self.delete(&k)?;
            let keep = (from - first).max(0); // blocks of it below from
            for b in start + keep..start + len {
                self.release(b);
            }
            if keep > 0 {
                // What stays keeps its birth and its sums, in the value
                // `it` still holds; those of the blocks given back go.
                let n = Extent::shorten(&mut it.value, keep);
                self.put(&Key::extent(ino, first + keep), &it.value[..n])?;
            }
        }
    }

    /// Empty file `ino`: its blocks go, its size is 0. It frees space, so
    /// it may use the reserve; what the caller writes after it may not.
    pub fn truncate(&mut self, ino: i64) -> Result<()> {
        self.with_reserve(|fs| {
            fs.free_data(ino, 0)?;
            let mut node = fs.iget(ino)?;
            node.size = 0;
            node.mtime = fs.now;
            node.ctime = fs.now;
            fs.iput(&node)
        })
    }

    /// Note that inode `ino` was read, if that is news: its access time
    /// moves only while it is no later than its last change, as Linux's
    /// relatime has it, so reading a file does not write the disk every
    /// time. It moves only to a time past that change, too: with the
    /// clock not past the file's times, the new access time would leave
    /// the file still due, so every read would write one and record
    /// nothing a reader can use.
    ///
    /// It may take the reserve, so that a full disk still records reads;
    /// whether a read is served whatever happens here is
    /// [`Fs::note_read`]'s to decide.
    pub fn accessed(&mut self, ino: i64) -> Result<()> {
        let node = self.iget(ino)?;
        if past_changes(&node, node.atime) || !past_changes(&node, self.now) {
            return Ok(());
        }
        self.with_reserve(|fs| {
            let mut node = fs.iget(ino)?;
            node.atime = fs.now;
            fs.iput(&node)
        })
    }

    /// Inode `ino` was read, by a call that changes nothing else: bring
    /// its access time up if it is due ([`Fs::accessed`]), at the time
    /// `clock` gives, asked only then, and commit that on its own. Best
    /// effort, so it never fails: the read it notes has been served, and
    /// a read that reported an error after delivering its data would say
    /// the read did not happen. Whatever stops it (no block even in the
    /// reserve, as Linux skips the time on a full disk, a damaged node, a
    /// disk that refuses the commit) drops the time, which aborts the
    /// call: safe because the call changed nothing else, which is checked
    /// first rather than trusted. A refused commit leaves the filesystem
    /// to be mounted again, so the next call meets the disk's trouble.
    pub fn note_read(&mut self, ino: i64, clock: impl FnOnce() -> Time) {
        if self.changed() {
            return;
        }
        let r = self.atime_due(ino).and_then(|due| {
            if due {
                self.now = clock();
                self.accessed(ino)?;
                self.commit()?;
            }
            Ok(())
        });
        if r.is_err() {
            self.abort();
        }
    }

    /// Whether a read should bring the access time up: whether it is no
    /// later than the modification or change time.
    pub fn atime_due(&mut self, ino: i64) -> Result<bool> {
        let node = self.iget(ino)?;
        Ok(!past_changes(&node, node.atime))
    }
}

/// Whether time `t` is later than both of `node`'s changes, its
/// modification and its change time. The one predicate for relatime, so
/// that whether a file is due and whether an access time ends that agree.
fn past_changes(node: &Inode, t: Time) -> bool {
    let later = |a: Time, b: Time| (a.secs, a.nanos) > (b.secs, b.nanos);
    later(t, node.mtime) && later(t, node.ctime)
}
