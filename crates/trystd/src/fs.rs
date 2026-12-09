//! Files and directories, from the file server (docs/kernel.md, Files),
//! as std::fs has them. A path is any `AsRef<[u8]>` (`&str`, `String`,
//! `&[u8]`): from the root with a leading /, else from the current
//! directory (`env::set_current_dir`).

use alloc::string::String;
use alloc::vec::Vec;

use trynum::Word;

use crate::io::{self, Read, Seek, SeekFrom, Write};
use crate::sys::{self, CPath, FS, Words, word};
use crate::time::SystemTime;

/// A descriptor this program owns: closed when it is dropped.
#[cfg_attr(test, derive(Debug))]
pub struct OwnedFd(i32);

impl OwnedFd {
    /// Take ownership of descriptor `fd`.
    pub fn from_raw(fd: i32) -> OwnedFd {
        OwnedFd(fd)
    }

    pub fn raw(&self) -> i32 {
        self.0
    }

    /// The descriptor, no longer closed on drop.
    pub fn into_raw(self) -> i32 {
        let fd = self.0;
        core::mem::forget(self);
        fd
    }

    /// `from_raw` in words. A number past an i32 names no descriptor, so
    /// it is kept as -1, which every call refuses (E_BADF), rather than
    /// cut to one that may be open.
    pub fn from_raw_w(fd: Word) -> OwnedFd {
        OwnedFd(fd.to_i32().unwrap_or(-1))
    }

    pub fn raw_w(&self) -> Word {
        sys::from_i32(self.0)
    }

    pub fn into_raw_w(self) -> Word {
        sys::from_i32(self.into_raw())
    }

    pub(crate) fn read(&self, buf: &mut [u8]) -> io::Result<usize> {
        io::read_fd(self.0, buf)
    }

    pub(crate) fn write(&self, buf: &[u8]) -> io::Result<usize> {
        io::write_fd(self.0, buf)
    }

    /// A descriptor call (SYS_IOCALL): operation `op` (an IO_ one).
    pub(crate) fn iocall(&self, op: i32, x: i32, y: i32) -> io::Result<i32> {
        sys::check(sys::call(sys::SYS_IOCALL, &[self.0, op, x, y]))
    }

    /// Keep it from children (FD_NOINHERIT), or let them have it.
    pub fn set_inherit(&self, inherit: bool) -> io::Result<()> {
        set_inherit(self.0, inherit)
    }

    /// Another descriptor for the same thing, the lowest free one past
    /// standard error, kept from children, as std's try_clone (dup).
    pub fn try_clone(&self) -> io::Result<OwnedFd> {
        for spare in (sys::STDERR + 1)..sys::NDESC {
            if !is_open(spare) {
                match dup2(self.0, spare) {
                    // A server has reserved it for a call another thread
                    // made (docs/kernel.md, Descriptors): not free.
                    Err(e) if e.raw_os_error() == Some(sys::E_BUSY) => continue,
                    r => r?,
                }
                let copy = OwnedFd(spare);
                copy.set_inherit(false)?;
                return Ok(copy);
            }
        }
        Err(io::Error::from_raw(sys::E_MFILE))
    }
}

// --- descriptors by number, as Unix's dup2, close and fcntl ---------------------
// For a program that arranges its own descriptors, as the shell does for
// redirections and pipelines; the rest take OwnedFd and File.

/// Make descriptor `to` a copy of `fd`, closing what `to` named.
pub fn dup2(fd: i32, to: i32) -> io::Result<()> {
    sys::check(sys::call(sys::SYS_DUP2, &[fd, to])).map(|_| ())
}

/// Close descriptor `fd`; one that is not open is let be.
pub fn close(fd: i32) {
    sys::call(sys::SYS_CLOSE, &[fd]);
}

/// Whether descriptor `fd` names something: dup2 onto itself changes
/// nothing (fdflags would clear its flags), and is E_BADF if it does not.
pub fn is_open(fd: i32) -> bool {
    sys::call(sys::SYS_DUP2, &[fd, fd]) >= 0
}

/// Keep descriptor `fd` from the children this program starts
/// (FD_NOINHERIT), or let them have it again.
pub fn set_inherit(fd: i32, inherit: bool) -> io::Result<()> {
    let flags = if inherit { 0 } else { sys::FD_NOINHERIT };
    sys::check(sys::call(sys::SYS_FDFLAGS, &[fd, flags])).map(|_| ())
}

// The same in words (#221): a number past an i32 is E_INVAL, without the
// call (sys::call_w), rather than the descriptor it would be cut to.

pub fn dup2_w(fd: Word, to: Word) -> io::Result<()> {
    sys::check_w(sys::call_w(word::SYS_DUP2, &[fd, to])).map(|_| ())
}

pub fn close_w(fd: Word) {
    sys::call_w(word::SYS_CLOSE, &[fd]);
}

pub fn is_open_w(fd: Word) -> bool {
    sys::call_w(word::SYS_DUP2, &[fd, fd]) >= Word::ZERO
}

pub fn set_inherit_w(fd: Word, inherit: bool) -> io::Result<()> {
    let flags = if inherit { Word::ZERO } else { word::FD_NOINHERIT };
    sys::check_w(sys::call_w(word::SYS_FDFLAGS, &[fd, flags])).map(|_| ())
}

impl Drop for OwnedFd {
    fn drop(&mut self) {
        sys::call(sys::SYS_CLOSE, &[self.0]);
    }
}

/// An open file (or directory, to list).
#[cfg_attr(test, derive(Debug))]
pub struct File {
    fd: OwnedFd,
}

/// How to open a file, as std's: `OpenOptions::new().append(true).open(p)`.
#[derive(Clone)]
#[cfg_attr(test, derive(Debug))]
pub struct OpenOptions {
    read: bool,
    write: bool,
    append: bool,
    truncate: bool,
    create: bool,
    create_new: bool,
    mode: u32,
}

impl Default for OpenOptions {
    fn default() -> Self {
        Self::new()
    }
}

impl OpenOptions {
    pub fn new() -> OpenOptions {
        OpenOptions {
            read: false,
            write: false,
            append: false,
            truncate: false,
            create: false,
            create_new: false,
            // std's default; the umask turns it into 0o644.
            mode: sys::MODE_OPEN as u32,
        }
    }

    pub fn read(&mut self, on: bool) -> &mut Self {
        self.read = on;
        self
    }

    pub fn write(&mut self, on: bool) -> &mut Self {
        self.write = on;
        self
    }

    pub fn append(&mut self, on: bool) -> &mut Self {
        self.append = on;
        self
    }

    pub fn truncate(&mut self, on: bool) -> &mut Self {
        self.truncate = on;
        self
    }

    pub fn create(&mut self, on: bool) -> &mut Self {
        self.create = on;
        self
    }

    /// Create the file, failing with AlreadyExists if it is there.
    pub fn create_new(&mut self, on: bool) -> &mut Self {
        self.create_new = on;
        self
    }

    /// The permission bits of a file this open makes, less the umask, as
    /// std's `OpenOptionsExt::mode`. The file server judges it: a value
    /// outside the permission bits (or one that wraps negative) is E_INVAL
    /// there.
    pub fn mode(&mut self, mode: u32) -> &mut Self {
        self.mode = mode;
        self
    }

    /// `mode` in words. One that no u32 holds is kept as all ones, which
    /// the server refuses as it does any mode past the permission bits,
    /// rather than cut to a small one it would take.
    pub fn mode_w(&mut self, mode: Word) -> &mut Self {
        self.mode = mode.to_u32().unwrap_or(!0);
        self
    }

    pub fn open<P: AsRef<[u8]>>(&self, path: P) -> io::Result<File> {
        let path = path.as_ref();
        let writing = self.write || self.append;
        let mut flags = match (self.read, writing) {
            (true, true) => sys::O_RDWR,
            (false, true) => sys::O_WRONLY,
            _ => sys::O_RDONLY,
        };
        if self.create_new {
            // The file server has no O_EXCL, so look first.
            if metadata(path).is_ok() {
                return Err(io::Error::from_raw(sys::E_EXIST));
            }
            flags += sys::O_CREAT;
        } else if self.create {
            flags += sys::O_CREAT;
        }
        if self.truncate {
            flags += sys::O_TRUNC;
        }
        if self.append {
            flags += sys::O_APPEND;
        }
        let path = CPath::new(path)?;
        let fd = FS.call(sys::FS_OPEN, &[path.ptr(), flags, self.mode as i32])?;
        Ok(File { fd: OwnedFd(fd) })
    }
}

impl File {
    /// Open a file to read.
    pub fn open<P: AsRef<[u8]>>(path: P) -> io::Result<File> {
        OpenOptions::new().read(true).open(path)
    }

    /// Open a file to write, made if missing and emptied if not.
    pub fn create<P: AsRef<[u8]>>(path: P) -> io::Result<File> {
        OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .open(path)
    }

    pub fn options() -> OpenOptions {
        OpenOptions::new()
    }

    pub fn as_fd(&self) -> &OwnedFd {
        &self.fd
    }

    pub fn into_fd(self) -> OwnedFd {
        self.fd
    }

    pub fn from_fd(fd: OwnedFd) -> File {
        File { fd }
    }

    /// The next name in a directory opened with `open`, into `name`,
    /// "." and ".." included; None at the end. `read_dir` gives the
    /// same as `DirEntry`s, on the heap; this needs none.
    pub fn read_name<'a>(
        &self,
        name: &'a mut [u8; sys::NAME_MAX as usize + 1],
    ) -> io::Result<Option<&'a [u8]>> {
        if self.fd.iocall(sys::IO_READDIR, name.as_mut_ptr() as i32, 0)? == 0 {
            return Ok(None);
        }
        let len = name.iter().position(|&c| c == 0).unwrap_or(name.len());
        Ok(Some(&name[..len]))
    }
}

impl Read for File {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.fd.read(buf)
    }
}

impl Write for File {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.fd.write(buf)
    }
}

impl Read for &File {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.fd.read(buf)
    }
}

impl Write for &File {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.fd.write(buf)
    }
}

impl Seek for File {
    fn seek(&mut self, pos: SeekFrom) -> io::Result<u64> {
        let (offset, whence) = match pos {
            SeekFrom::Start(n) => (n.try_into().ok(), word::SEEK_SET),
            SeekFrom::Current(n) => (Some(n), word::SEEK_CUR),
            SeekFrom::End(n) => (Some(n), word::SEEK_END),
        };
        // An offset past an i32 is E_INVAL, here or in call_w. The reply
        // is read whole, but fsd still cuts it to an i32 when it replies
        // (servers/fsd/src/sys.rs), so a position of 2^31 or more is
        // still an error until system-call arguments are whole words
        // (#241).
        let offset = offset.and_then(Word::from_i64);
        let offset = offset.ok_or(io::Error::from_raw_w(word::E_INVAL))?;
        let args = [self.fd.raw_w(), word::IO_LSEEK, offset, whence];
        let n = sys::check_w(sys::call_w(word::SYS_IOCALL, &args))?;
        // check_w made a negative answer an error, so this cannot fail.
        Ok(n.to_i64().try_into().unwrap_or(0))
    }
}

/// What a file is.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct FileType(i32);

impl FileType {
    pub fn is_dir(&self) -> bool {
        self.0 == sys::T_DIR
    }

    pub fn is_file(&self) -> bool {
        self.0 == sys::T_FILE
    }
}

/// What stat says of a file.
#[derive(Clone)]
#[cfg_attr(test, derive(Debug))]
pub struct Metadata {
    ino: i32,
    kind: FileType,
    links: i32,
    len: u64,
    mode: u32,
    uid: i32,
    gid: i32,
    blocks: i32,
    atime: SystemTime,
    mtime: SystemTime,
    ctime: SystemTime,
    btime: SystemTime,
}

impl Metadata {
    pub fn file_type(&self) -> FileType {
        self.kind
    }

    pub fn is_dir(&self) -> bool {
        self.kind.is_dir()
    }

    pub fn is_file(&self) -> bool {
        self.kind.is_file()
    }

    /// Its size in bytes.
    pub fn len(&self) -> u64 {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// Its inode number.
    pub fn ino(&self) -> i32 {
        self.ino
    }

    /// How many directory entries name it.
    pub fn nlink(&self) -> i32 {
        self.links
    }

    pub fn permissions(&self) -> Permissions {
        Permissions(self.mode)
    }

    /// Its permission bits, 0o777 at most (Unix's st_mode without the type).
    pub fn mode(&self) -> u32 {
        self.mode
    }

    /// Its owner.
    pub fn uid(&self) -> i32 {
        self.uid
    }

    /// Its group.
    pub fn gid(&self) -> i32 {
        self.gid
    }

    /// The disk blocks its data takes.
    pub fn blocks(&self) -> i32 {
        self.blocks
    }

    // The same in words (#221). A file is at most FS_MAX_BLOCKS pages,
    // well inside an i32, so `len` was read whole.

    pub fn len_w(&self) -> Word {
        Word::new(self.len.try_into().unwrap_or(0))
    }

    pub fn ino_w(&self) -> Word {
        sys::from_i32(self.ino)
    }

    pub fn nlink_w(&self) -> Word {
        sys::from_i32(self.links)
    }

    pub fn mode_w(&self) -> Word {
        Word::new(self.mode.into())
    }

    pub fn uid_w(&self) -> Word {
        sys::from_i32(self.uid)
    }

    pub fn gid_w(&self) -> Word {
        sys::from_i32(self.gid)
    }

    pub fn blocks_w(&self) -> Word {
        sys::from_i32(self.blocks)
    }

    /// When it was last written.
    pub fn modified(&self) -> io::Result<SystemTime> {
        Ok(self.mtime)
    }

    /// When it was last read, as relatime has it: moved by a read only
    /// while it is no later than the file's last change (there is no
    /// 24-hour rule), and not at all when the clock is not past that
    /// change or the disk has no block for it.
    pub fn accessed(&self) -> io::Result<SystemTime> {
        Ok(self.atime)
    }

    /// When it was made.
    pub fn created(&self) -> io::Result<SystemTime> {
        Ok(self.btime)
    }

    /// When it last changed in any way, its inode too.
    pub fn changed(&self) -> SystemTime {
        self.ctime
    }
}

/// A file's permission bits.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct Permissions(u32);

impl Permissions {
    /// The bits of `mode` there are: rwx for owner, group and others,
    /// and setuid, setgid and sticky (0o7777).
    pub fn from_mode(mode: u32) -> Permissions {
        Permissions(mode & sys::MODE_MAX as u32)
    }

    pub fn mode(&self) -> u32 {
        self.0
    }

    /// `from_mode` in words. One that no u32 holds is kept as all ones,
    /// unmasked, which `set_permissions` sends as -1 and the server
    /// refuses (E_INVAL), as `OpenOptions::mode_w`'s; rather than the bits
    /// it would be cut to, or masked to.
    pub fn from_mode_w(mode: Word) -> Permissions {
        mode.to_u32().map_or(Permissions(!0), Permissions::from_mode)
    }

    pub fn mode_w(&self) -> Word {
        Word::new(self.0.into())
    }

    /// Whether no one may write it.
    pub fn readonly(&self) -> bool {
        self.0 & 0o222 == 0
    }

    pub fn set_readonly(&mut self, readonly: bool) {
        if readonly {
            self.0 &= !0o222;
        } else {
            self.0 |= 0o200;
        }
    }
}

/// What the file at `path` is (FS_STAT).
pub fn metadata<P: AsRef<[u8]>>(path: P) -> io::Result<Metadata> {
    let path = CPath::new(path.as_ref())?;
    let words: Words<{ sys::STAT as usize + 4 }> = Words::new();
    FS.call(sys::FS_STAT, &[path.ptr(), words.ptr() as i32])?;
    let time = |at: i32| SystemTime::from_unix_parts(words.word_i64(at), words.word(at + 3) as u32);
    Ok(Metadata {
        ino: words.word(sys::ST_INO),
        kind: FileType(words.word(sys::ST_TYPE)),
        links: words.word(sys::ST_LINKS),
        len: words.word(sys::ST_SIZE) as u64,
        mode: words.word(sys::ST_MODE) as u32,
        uid: words.word(sys::ST_UID),
        gid: words.word(sys::ST_GID),
        blocks: words.word(sys::ST_BLOCKS),
        atime: time(sys::ST_ATIME),
        mtime: time(sys::ST_MTIME),
        ctime: time(sys::ST_CTIME),
        btime: time(sys::ST_BTIME),
    })
}

/// Give the file at `path` these permission bits (FS_CHMOD).
pub fn set_permissions<P: AsRef<[u8]>>(path: P, perm: Permissions) -> io::Result<()> {
    let path = CPath::new(path.as_ref())?;
    FS.call(sys::FS_CHMOD, &[path.ptr(), perm.0 as i32]).map(|_| ())
}

/// Give the file at `path` an owner and group (FS_CHOWN), as Unix's
/// std::os::unix::fs::chown; None leaves one as it is.
pub fn chown<P: AsRef<[u8]>>(path: P, uid: Option<i32>, gid: Option<i32>) -> io::Result<()> {
    let path = CPath::new(path.as_ref())?;
    let (uid, gid) = (uid.unwrap_or(-1), gid.unwrap_or(-1));
    FS.call(sys::FS_CHOWN, &[path.ptr(), uid, gid]).map(|_| ())
}

/// `chown` in words: an id past an i32 is E_INVAL, rather than the id it
/// would be cut to (2^32 - 1 to -1, KEEP_ID: no change).
pub fn chown_w<P: AsRef<[u8]>>(path: P, uid: Option<Word>, gid: Option<Word>) -> io::Result<()> {
    let path = CPath::new(path.as_ref())?;
    let id = |v: Option<Word>| v.unwrap_or(word::KEEP_ID);
    FS.call_w(word::FS_CHOWN, &[path.ptr_w(), id(uid), id(gid)]).map(|_| ())
}

/// The times `set_times` gives a file: each one left as it is unless set.
#[derive(Clone, Copy, Default)]
#[cfg_attr(test, derive(Debug))]
pub struct FileTimes {
    accessed: Option<SystemTime>,
    modified: Option<SystemTime>,
}

impl FileTimes {
    pub fn new() -> FileTimes {
        FileTimes::default()
    }

    pub fn set_accessed(mut self, t: SystemTime) -> FileTimes {
        self.accessed = Some(t);
        self
    }

    pub fn set_modified(mut self, t: SystemTime) -> FileTimes {
        self.modified = Some(t);
        self
    }
}

/// Set the access and modification times of the file at `path`
/// (FS_UTIMES); its change time becomes now.
pub fn set_times<P: AsRef<[u8]>>(path: P, times: FileTimes) -> io::Result<()> {
    let path = CPath::new(path.as_ref())?;
    let mut words: Words<{ 12 + 4 }> = Words::new();
    for (at, t) in [(0, times.accessed), (6, times.modified)] {
        let (secs, nanos) = match t {
            Some(t) => (t.unix_seconds(), t.subsec_nanos() as i64),
            None => (0, sys::UTIME_OMIT as i64),
        };
        words.set_word_i64(at, secs);
        words.set_word_i64(at + 3, nanos);
    }
    FS.call(sys::FS_UTIMES, &[path.ptr(), words.ptr() as i32]).map(|_| ())
}

/// Set both times of the file at `path` to now (touch).
pub fn touch_now<P: AsRef<[u8]>>(path: P) -> io::Result<()> {
    let path = CPath::new(path.as_ref())?;
    let mut words: Words<{ 12 + 4 }> = Words::new();
    for at in [0, 6] {
        words.set_word_i64(at, 0);
        words.set_word_i64(at + 3, sys::UTIME_NOW as i64);
    }
    FS.call(sys::FS_UTIMES, &[path.ptr(), words.ptr() as i32]).map(|_| ())
}

/// Whether `path` names anything.
pub fn exists<P: AsRef<[u8]>>(path: P) -> io::Result<bool> {
    match metadata(path) {
        Ok(_) => Ok(true),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(false),
        Err(e) => Err(e),
    }
}

/// The whole file.
pub fn read<P: AsRef<[u8]>>(path: P) -> io::Result<Vec<u8>> {
    let mut bytes = Vec::new();
    File::open(path)?.read_to_end(&mut bytes)?;
    Ok(bytes)
}

/// The whole file, as text: InvalidData if it is not UTF-8.
pub fn read_to_string<P: AsRef<[u8]>>(path: P) -> io::Result<String> {
    let mut s = String::new();
    File::open(path)?.read_to_string(&mut s)?;
    Ok(s)
}

/// Make the file hold `contents`, made if missing.
pub fn write<P: AsRef<[u8]>, C: AsRef<[u8]>>(path: P, contents: C) -> io::Result<()> {
    File::create(path)?.write_all(contents.as_ref())
}

fn path_call(op: i32, path: &[u8]) -> io::Result<()> {
    let path = CPath::new(path)?;
    FS.call(op, &[path.ptr()]).map(|_| ())
}

pub fn remove_file<P: AsRef<[u8]>>(path: P) -> io::Result<()> {
    path_call(sys::FS_UNLINK, path.as_ref())
}

/// Make a directory with the default mode: `DirBuilder::new().create`.
pub fn create_dir<P: AsRef<[u8]>>(path: P) -> io::Result<()> {
    DirBuilder::new().create(path)
}

/// How to make a directory, as std's: the mode is 0o777 less the umask
/// unless `mode` says otherwise.
#[derive(Clone)]
#[cfg_attr(test, derive(Debug))]
pub struct DirBuilder {
    mode: u32,
}

impl Default for DirBuilder {
    fn default() -> Self {
        Self::new()
    }
}

impl DirBuilder {
    pub fn new() -> DirBuilder {
        DirBuilder { mode: sys::MODE_MKDIR as u32 }
    }

    /// The permission bits of the directory, less the umask, as std's
    /// `DirBuilderExt::mode`. The file server judges it, as for a file.
    pub fn mode(&mut self, mode: u32) -> &mut Self {
        self.mode = mode;
        self
    }

    /// `mode` in words, as `OpenOptions::mode_w`.
    pub fn mode_w(&mut self, mode: Word) -> &mut Self {
        self.mode = mode.to_u32().unwrap_or(!0);
        self
    }

    pub fn create<P: AsRef<[u8]>>(&self, path: P) -> io::Result<()> {
        let path = CPath::new(path.as_ref())?;
        FS.call(sys::FS_MKDIR, &[path.ptr(), self.mode as i32]).map(|_| ())
    }
}

/// Set this process's umask (FS_UMASK) and return the old one: the
/// permission bits a file or directory it makes never gets.
pub fn umask(mask: u32) -> io::Result<u32> {
    // The client checks this one itself: u32::MAX as an i32 is KEEP_ID,
    // which the server reads as "do not set", so it would quietly be a
    // read. Anything else past UMASK_MAX the server refuses as well.
    if mask > sys::UMASK_MAX as u32 {
        return Err(io::Error::from_raw(sys::E_INVAL));
    }
    FS.call(sys::FS_UMASK, &[mask as i32]).map(|old| old as u32)
}

/// This process's umask, as it is (FS_UMASK with KEEP_ID).
pub fn get_umask() -> io::Result<u32> {
    FS.call(sys::FS_UMASK, &[sys::KEEP_ID]).map(|old| old as u32)
}

/// `umask` in words. A negative mask is refused here as one past
/// UMASK_MAX is: -1 is KEEP_ID, which the server would read as "do not
/// set".
pub fn umask_w(mask: Word) -> io::Result<Word> {
    if mask < Word::ZERO || mask > word::UMASK_MAX {
        return Err(io::Error::from_raw_w(word::E_INVAL));
    }
    FS.call_w(word::FS_UMASK, &[mask])
}

pub fn get_umask_w() -> io::Result<Word> {
    FS.call_w(word::FS_UMASK, &[word::KEEP_ID])
}

/// Remove an empty directory.
pub fn remove_dir<P: AsRef<[u8]>>(path: P) -> io::Result<()> {
    path_call(sys::FS_RMDIR, path.as_ref())
}

/// Give what `from` names the name `to`, replacing a file there.
pub fn rename<P: AsRef<[u8]>, Q: AsRef<[u8]>>(from: P, to: Q) -> io::Result<()> {
    let from = CPath::new(from.as_ref())?;
    let to = CPath::new(to.as_ref())?;
    FS.call(sys::FS_RENAME, &[from.ptr(), to.ptr()]).map(|_| ())
}

/// Copy a file's contents to another: how many bytes.
pub fn copy<P: AsRef<[u8]>, Q: AsRef<[u8]>>(from: P, to: Q) -> io::Result<u64> {
    let mut input = File::open(from)?;
    let mut output = File::create(to)?;
    io::copy(&mut input, &mut output)
}

/// `copy` in words: a file's length always fits one.
pub fn copy_w<P: AsRef<[u8]>, Q: AsRef<[u8]>>(from: P, to: Q) -> io::Result<Word> {
    copy(from, to).map(|n| Word::new(n.try_into().unwrap_or(0)))
}

/// The entries of a directory, "." and ".." left out.
pub fn read_dir<P: AsRef<[u8]>>(path: P) -> io::Result<ReadDir> {
    let dir = File::open(path.as_ref())?;
    let mut base = Vec::from(path.as_ref());
    if !base.is_empty() && base.last() != Some(&b'/') {
        base.push(b'/');
    }
    Ok(ReadDir { dir, base })
}

pub struct ReadDir {
    dir: File,
    base: Vec<u8>,
}

/// One entry of a directory.
#[derive(Clone)]
#[cfg_attr(test, derive(Debug))]
pub struct DirEntry {
    name: String,
    ino: i32,
    path: Vec<u8>,
}

impl DirEntry {
    pub fn file_name(&self) -> &str {
        &self.name
    }

    pub fn ino(&self) -> i32 {
        self.ino
    }

    pub fn ino_w(&self) -> Word {
        sys::from_i32(self.ino)
    }

    /// The directory's path joined with the name.
    pub fn path(&self) -> &[u8] {
        &self.path
    }

    pub fn metadata(&self) -> io::Result<Metadata> {
        metadata(&self.path)
    }

    pub fn file_type(&self) -> io::Result<FileType> {
        self.metadata().map(|m| m.file_type())
    }
}

impl Iterator for ReadDir {
    type Item = io::Result<DirEntry>;

    fn next(&mut self) -> Option<io::Result<DirEntry>> {
        loop {
            let mut name = [0u8; sys::NAME_MAX as usize + 1];
            let ino = match self
                .dir
                .fd
                .iocall(sys::IO_READDIR, name.as_mut_ptr() as i32, 0)
            {
                Ok(0) => return None,
                Ok(ino) => ino,
                Err(e) => return Some(Err(e)),
            };
            let len = name.iter().position(|&c| c == 0).unwrap_or(name.len());
            let name = &name[..len];
            if name == b"." || name == b".." {
                continue;
            }
            let mut path = self.base.clone();
            path.extend_from_slice(name);
            return Some(Ok(DirEntry {
                name: String::from_utf8_lossy(name).into_owned(),
                ino,
                path,
            }));
        }
    }
}

/// How full the disk is (FS_STATFS).
#[derive(Clone, Copy)]
#[cfg_attr(test, derive(Debug))]
pub struct FsStats {
    pub blocks: i32,
    pub blocks_free: i32,
    pub inodes: i32,
    pub inodes_free: i32,
}

// The fields in words (#221); programs read the fields, so they stay
// until #223.
impl FsStats {
    pub fn blocks_w(&self) -> Word {
        sys::from_i32(self.blocks)
    }

    pub fn blocks_free_w(&self) -> Word {
        sys::from_i32(self.blocks_free)
    }

    pub fn inodes_w(&self) -> Word {
        sys::from_i32(self.inodes)
    }

    pub fn inodes_free_w(&self) -> Word {
        sys::from_i32(self.inodes_free)
    }
}

pub fn statfs() -> io::Result<FsStats> {
    let words: Words<{ sys::STATFS as usize + 4 }> = Words::new();
    FS.call(sys::FS_STATFS, &[words.ptr() as i32])?;
    Ok(FsStats {
        blocks: words.word(sys::SF_BLOCKS),
        blocks_free: words.word(sys::SF_BFREE),
        inodes: words.word(sys::SF_INODES),
        inodes_free: words.word(sys::SF_IFREE),
    })
}
