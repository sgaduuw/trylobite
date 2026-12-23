//! Users and groups (docs/kernel.md, Users): the ids a process runs as,
//! which the kernel keeps (`cred`, `setresuid`), and the names for
//! them, which /etc/passwd and /etc/group give and the kernel never
//! reads (`User`, `Group`). What libc's getuid, getpwnam and getgrgid
//! are to a Unix program; std has no such module, so the names follow
//! Unix's.
//!
//! /etc/passwd has a line per user, `name:x:uid:gid:gecos:home:shell`,
//! and /etc/group one per group, `name:x:gid:member,member`, as on Unix.
//! The password field is `x` in both: the hashes are in /etc/shadow,
//! which only root may read.

use alloc::string::String;
use alloc::vec::Vec;

use trynum::Word;

use crate::io;
use crate::sys::{self, Words, index, word};

/// The user every check lets through.
pub const ROOT: Word = word::ROOT_UID;

/// Where the users are listed.
pub const PASSWD: &str = "/etc/passwd";
/// Where the groups are listed. Either, if it cannot be read, lists none.
pub const GROUP: &str = "/etc/group";

/// The ids a process runs as (SYS_GETCRED), each read whole: an id past
/// an i32 is itself, never cut to a small one such as root's 0.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct Cred {
    pub ruid: Word,
    pub euid: Word,
    pub suid: Word,
    pub rgid: Word,
    pub egid: Word,
    pub sgid: Word,
    ngroups: usize,
    groups: [Word; index::NGROUPS],
}

impl Cred {
    /// Its supplementary groups.
    pub fn groups(&self) -> &[Word] {
        &self.groups[..self.ngroups]
    }
}

/// The ids of process `pid`, or this one's for None (FOR_SELF, -1, the
/// caller's own ids): E_NOPROC if there is no such process.
pub fn cred(pid: Option<Word>) -> io::Result<Cred> {
    let w: Words<{ index::CRED + 4 }> = Words::new();
    sys::check(sys::call(word::SYS_GETCRED, &[pid.unwrap_or(word::FOR_SELF), w.ptr()]))?;
    let mut groups = [Word::ZERO; index::NGROUPS];
    let ngroups = w.word(index::CR_NGROUPS).to_usize().unwrap_or(0).min(groups.len());
    for (k, g) in groups.iter_mut().enumerate().take(ngroups) {
        *g = w.word(index::CR_GROUPS + 3 * k);
    }
    Ok(Cred {
        ruid: w.word(index::CR_RUID),
        euid: w.word(index::CR_EUID),
        suid: w.word(index::CR_SUID),
        rgid: w.word(index::CR_RGID),
        egid: w.word(index::CR_EGID),
        sgid: w.word(index::CR_SGID),
        ngroups,
        groups,
    })
}

/// One of this process's ids, at `at` in getcred's record. The call
/// fails only for a bad buffer, which this one is not; should it fail,
/// the program ends rather than guess an id, since a guess of 0 is root.
fn own(at: usize) -> Word {
    let w: Words<{ index::CRED + 4 }> = Words::new();
    match sys::check(sys::call(word::SYS_GETCRED, &[word::FOR_SELF, w.ptr()])) {
        Ok(_) => w.word(at),
        Err(_) => crate::process::abort(),
    }
}

/// This process's real user id.
pub fn getuid() -> Word {
    own(index::CR_RUID)
}

/// This process's effective user id: the one that counts.
pub fn geteuid() -> Word {
    own(index::CR_EUID)
}

/// This process's real group id.
pub fn getgid() -> Word {
    own(index::CR_RGID)
}

/// This process's effective group id.
pub fn getegid() -> Word {
    own(index::CR_EGID)
}

/// Change this process's real, effective and saved user ids, None to
/// leave one (Unix's setresuid): root may name any, anyone else only
/// ids among its three (E_PERM). A negative id is E_INVAL.
pub fn setresuid(ruid: Option<Word>, euid: Option<Word>, suid: Option<Word>) -> io::Result<()> {
    set_ids(word::SYS_SETUID, [ruid, euid, suid])
}

/// The same for the group ids, as Unix's setresgid.
pub fn setresgid(rgid: Option<Word>, egid: Option<Word>, sgid: Option<Word>) -> io::Result<()> {
    set_ids(word::SYS_SETGID, [rgid, egid, sgid])
}

/// SYS_SETUID or SYS_SETGID with `ids`. None is KEEP_ID, -1, the
/// kernel's encoding: an id of -1 keeps the old one too.
fn set_ids(call: Word, ids: [Option<Word>; 3]) -> io::Result<()> {
    let id = |k: usize| ids[k].unwrap_or(word::KEEP_ID);
    sys::check(sys::call(call, &[id(0), id(1), id(2)])).map(|_| ())
}

/// Become user `uid` for good, as Unix's setuid does for root: all
/// three ids.
pub fn setuid(uid: Word) -> io::Result<()> {
    setresuid(Some(uid), Some(uid), Some(uid))
}

/// Join group `gid` for good: all three group ids.
pub fn setgid(gid: Word) -> io::Result<()> {
    setresgid(Some(gid), Some(gid), Some(gid))
}

/// Set this process's supplementary groups, at most NGROUPS: root only
/// (E_PERM), E_INVAL for too many or a negative one.
pub fn setgroups(groups: &[Word]) -> io::Result<()> {
    let mut w: Words<{ 3 * index::NGROUPS + 4 }> = Words::new();
    if groups.len() > index::NGROUPS {
        return Err(io::Error::from_raw(word::E_INVAL));
    }
    for (k, &g) in groups.iter().enumerate() {
        w.set_word(3 * k, g);
    }
    let args = [w.ptr(), sys::len(groups.len())];
    sys::check(sys::call(word::SYS_SETGROUPS, &args)).map(|_| ())
}

/// A user, a line of /etc/passwd.
#[derive(Clone)]
#[cfg_attr(test, derive(Debug))]
pub struct User {
    pub name: String,
    pub uid: Word,
    pub gid: Word,
    /// Who it is, in words.
    pub gecos: String,
    pub home: String,
    pub shell: String,
}

/// A group, a line of /etc/group.
#[derive(Clone)]
#[cfg_attr(test, derive(Debug))]
pub struct Group {
    pub name: String,
    pub gid: Word,
    /// The users in it besides those whose own group it is.
    pub members: Vec<String>,
}

/// ASCII's character for one that cannot be read.
const SUBSTITUTE: u8 = 0x1a;

/// The fields of each line of the file at `path` with at least `n` of
/// them, comments and blank lines left out: none if it cannot be read.
///
/// One character from U+0080 to U+00FF is not UTF-8, as the disk has it. In
/// a field with one, each of them reads as SUBSTITUTE, so that it costs
/// nothing else. Two names may then read the same, so a line
/// whose name is such a field is no one's. `String::from_utf8_lossy` would
/// do it too, for some 1,800 trytes more: a page more for su.
///
/// The fields are cut a byte at a time, not by `str::split(':')`: that
/// looks at four trytes as one number, where a character past U+00FF
/// reaches into the next, and a colon after it goes unseen.
fn lines(path: &str, n: usize, mut each: impl FnMut(&[&str]) -> bool) {
    let Ok(mut bytes) = crate::fs::read(path) else {
        return;
    };
    for line in bytes.split_mut(|&b| b == b'\n') {
        let end = line.len() - usize::from(line.last() == Some(&b'\r'));
        let line = &mut line[..end];
        if line.is_empty() || line[0] == b'#' {
            continue;
        }
        let mut f = [""; 7];
        let mut k = 0;
        let mut named = true;
        for field in line.split_mut(|&b| b == b':').take(f.len()) {
            if core::str::from_utf8(field).is_err() {
                named &= k > 0;
                for b in field.iter_mut().filter(|b| !b.is_ascii()) {
                    *b = SUBSTITUTE;
                }
            }
            f[k] = core::str::from_utf8(field).unwrap_or("?");
            k += 1;
        }
        if named && k >= n && each(&f[..k]) {
            return;
        }
    }
}

/// An id as /etc/passwd and /etc/group give it, or a command line: a
/// number from 0 to u32::MAX, since it parses as a usize, which is 32
/// bits on trylobite. Anything else is None, so a line with a larger id
/// drops out rather than pass as another.
pub fn id(f: &str) -> Option<Word> {
    f.parse().ok().and_then(Word::from_usize)
}

fn user_from(f: &[&str]) -> Option<User> {
    let field = |k: usize| String::from(f.get(k).copied().unwrap_or(""));
    Some(User {
        name: field(0),
        uid: id(f[2])?,
        gid: id(f[3])?,
        gecos: field(4),
        home: field(5),
        shell: field(6),
    })
}

fn group_from(f: &[&str]) -> Option<Group> {
    let members = f.get(3).copied().unwrap_or("");
    Some(Group {
        name: String::from(f[0]),
        gid: id(f[2])?,
        // [','] goes by characters, ',' four trytes at a time (`lines`).
        members: members.split([',']).filter(|m| !m.is_empty()).map(String::from).collect(),
    })
}

/// The first user of /etc/passwd that `matches`.
fn find_user(matches: impl Fn(&User) -> bool) -> Option<User> {
    let mut found = None;
    lines(PASSWD, 4, |f| {
        found = user_from(f).filter(&matches);
        found.is_some()
    });
    found
}

/// The first group of /etc/group that `matches`.
fn find_group(matches: impl Fn(&Group) -> bool) -> Option<Group> {
    let mut found = None;
    lines(GROUP, 3, |f| {
        found = group_from(f).filter(&matches);
        found.is_some()
    });
    found
}

/// The user with id `uid`, as getpwuid.
pub fn user_by_uid(uid: Word) -> Option<User> {
    find_user(|u| u.uid == uid)
}

/// The user named `name`, as getpwnam.
pub fn user_by_name(name: &str) -> Option<User> {
    find_user(|u| u.name == name)
}

/// The group with id `gid`, as getgrgid.
pub fn group_by_gid(gid: Word) -> Option<Group> {
    find_group(|g| g.gid == gid)
}

/// The group named `name`, as getgrnam.
pub fn group_by_name(name: &str) -> Option<Group> {
    find_group(|g| g.name == name)
}

/// The groups that list user `name` as a member, as getgrouplist leaves
/// them (its own group, which /etc/passwd gives, not included).
pub fn groups_of(name: &str) -> Vec<Word> {
    let mut gids = Vec::new();
    lines(GROUP, 3, |f| {
        if let Some(g) = group_from(f) {
            if g.members.iter().any(|m| m == name) {
                gids.push(g.gid);
            }
        }
        false
    });
    gids
}

/// Every group of /etc/group, in its order: for a program that would
/// otherwise read the file once for each name it looks up (svcd).
pub fn groups() -> Vec<Group> {
    let mut all = Vec::new();
    lines(GROUP, 3, |f| {
        all.extend(group_from(f));
        false
    });
    all
}

/// Every user of /etc/passwd, in its order.
pub fn users() -> Vec<User> {
    let mut all = Vec::new();
    lines(PASSWD, 4, |f| {
        all.extend(user_from(f));
        false
    });
    all
}

/// Where the password hashes are: a line per user, `name:hash`, which
/// only root may read or write (mode 600). An empty hash is no password;
/// one that is not a hash (`*`, `!`) is an account no password opens.
pub const SHADOW: &str = "/etc/shadow";

/// User `name`'s password hash from /etc/shadow: None if there is no line
/// for it, or no file. A file that cannot be read is an error, never None,
/// which is no password and lets anyone in at the console.
///
/// So that no line is missed, it is found by the name's very trytes, as
/// `set_shadow_hash` finds it, and not by `lines`, which skips a name that
/// is not text. A hash that is not text is one no password matches.
pub fn shadow_hash(name: &str) -> io::Result<Option<String>> {
    let bytes = match crate::fs::read(SHADOW) {
        Ok(bytes) => bytes,
        Err(e) if e.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(e),
    };
    for line in bytes.split(|&b| b == b'\n') {
        let line = line.strip_suffix(b"\r").unwrap_or(line);
        let mut fields = line.splitn(3, |&b| b == b':');
        if fields.next() == Some(name.as_bytes()) {
            if let Some(hash) = fields.next() {
                return Ok(Some(String::from(core::str::from_utf8(hash).unwrap_or("*"))));
            }
        }
    }
    Ok(None)
}

/// Set user `name`'s password hash in /etc/shadow, adding a line for it
/// if there is none: the file is written anew beside the old one, mode
/// 600 and root's (a setuid program makes it, whose group is still its
/// user's), and renamed over it, so that a reader sees one or the other.
/// The other lines are kept as they are, UTF-8 or not.
pub fn set_shadow_hash(name: &str, hash: &str) -> io::Result<()> {
    let old = match crate::fs::read(SHADOW) {
        Ok(bytes) => bytes,
        Err(e) if e.kind() == io::ErrorKind::NotFound => Vec::new(),
        Err(e) => return Err(e),
    };
    let mut text: Vec<u8> = Vec::new();
    let mut done = false;
    for line in old.split_inclusive(|&b| b == b'\n') {
        let line = line.strip_suffix(b"\n").unwrap_or(line);
        let mut fields = line.splitn(3, |&b| b == b':');
        if !done && fields.next() == Some(name.as_bytes()) {
            text.extend_from_slice(name.as_bytes());
            text.push(b':');
            text.extend_from_slice(hash.as_bytes());
            if let Some(rest) = fields.nth(1) {
                text.push(b':');
                text.extend_from_slice(rest);
            }
            done = true;
        } else {
            text.extend_from_slice(line);
        }
        text.push(b'\n');
    }
    if !done {
        text.extend_from_slice(name.as_bytes());
        text.push(b':');
        text.extend_from_slice(hash.as_bytes());
        text.push(b'\n');
    }
    let new = "/etc/shadow.new";
    let _ = crate::fs::remove_file(new);
    // Made 600 from the start: a setuid caller's umask is its user's, so
    // the default 0o666 would leave it open to them until the chmod, and
    // a descriptor taken in that moment outlives the chmod. The chmod
    // stays, to make it exactly 600 whatever the mask.
    let mut f =
        crate::fs::OpenOptions::new().write(true).create_new(true).mode(Word::new(0o600)).open(new)?;
    crate::fs::set_permissions(new, crate::fs::Permissions::from_mode(Word::new(0o600)))?;
    crate::fs::chown(new, Some(ROOT), Some(word::ROOT_GID))?;
    io::Write::write_all(&mut f, &text)?;
    drop(f);
    crate::fs::rename(new, SHADOW)
}

/// Print `prompt` on standard output and read a line from standard
/// input, as typed at the console or over a connection: echoed if `echo` (a
/// name), not if not (a password, as Unix's getpass). Backspace erases,
/// Ctrl-U the whole line, Ctrl-C drops it (an empty line). None at the
/// end of the input, or Ctrl-D on an empty line.
pub fn ask(prompt: &str, echo: bool) -> Option<String> {
    const BS: u8 = 8;
    const DEL: u8 = 127;
    const CTRL_D: u8 = 4;
    const CTRL_U: u8 = 21;
    const CR: u8 = 13;
    let out = |b: &[u8]| {
        let _ = io::write_fd(sys::STDOUT, b);
    };
    out(prompt.as_bytes());
    let mut line: Vec<u8> = Vec::new();
    let mut key = [0u8; 1];
    loop {
        match io::read_fd(sys::STDIN, &mut key) {
            Ok(1) => {}
            _ => {
                out(b"\n");
                return None;
            }
        }
        match key[0] {
            CR | b'\n' => break,
            CTRL_D if line.is_empty() => {
                out(b"\n");
                return None;
            }
            k if k == sys::CTRL_C as u8 => {
                line.clear();
                break;
            }
            BS | DEL => {
                if line.pop().is_some() && echo {
                    out(b"\x08 \x08");
                }
            }
            CTRL_U => {
                if echo {
                    for _ in 0..line.len() {
                        out(b"\x08 \x08");
                    }
                }
                line.clear();
            }
            k if k >= b' ' => {
                line.push(k);
                if echo {
                    out(&key);
                }
            }
            _ => {}
        }
    }
    out(b"\n");
    Some(String::from_utf8_lossy(&line).into_owned())
}

/// Become `user` for good, as login and su do (root only, E_PERM): its
/// groups (its own and those /etc/group lists it in) as the
/// supplementary ones, its group and then its user id, all three each.
pub fn become_user(user: &User) -> io::Result<()> {
    let mut groups = groups_of(&user.name);
    if !groups.contains(&user.gid) {
        groups.insert(0, user.gid);
    }
    groups.truncate(index::NGROUPS);
    setgroups(&groups)?;
    setgid(user.gid)?;
    setuid(user.uid)
}
