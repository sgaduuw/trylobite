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
pub const ROOT: u32 = sys::ROOT_UID as u32;

/// Where the users are listed.
pub const PASSWD: &str = "/etc/passwd";
/// Where the groups are listed.
pub const GROUP: &str = "/etc/group";

/// The ids a process runs as (SYS_GETCRED).
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct Cred {
    pub ruid: u32,
    pub euid: u32,
    pub suid: u32,
    pub rgid: u32,
    pub egid: u32,
    pub sgid: u32,
    ngroups: usize,
    groups: [u32; sys::NGROUPS as usize],
}

impl Cred {
    /// Its supplementary groups.
    pub fn groups(&self) -> &[u32] {
        &self.groups[..self.ngroups]
    }
}

/// The ids of process `pid`, or this one's for None: E_NOPROC if there
/// is no such process.
pub fn cred(pid: Option<u32>) -> io::Result<Cred> {
    let w: Words<{ sys::CRED as usize + 4 }> = Words::new();
    let who = pid.map_or(sys::FOR_SELF, |p| p as i32);
    sys::check(sys::call(sys::SYS_GETCRED, &[who, w.ptr() as i32]))?;
    let id = |at: i32| w.word(at) as u32;
    let mut groups = [0; sys::NGROUPS as usize];
    let ngroups = (w.word(sys::CR_NGROUPS) as usize).min(groups.len());
    for (k, g) in groups.iter_mut().enumerate().take(ngroups) {
        *g = id(sys::CR_GROUPS + 3 * k as i32);
    }
    Ok(Cred {
        ruid: id(sys::CR_RUID),
        euid: id(sys::CR_EUID),
        suid: id(sys::CR_SUID),
        rgid: id(sys::CR_RGID),
        egid: id(sys::CR_EGID),
        sgid: id(sys::CR_SGID),
        ngroups,
        groups,
    })
}

fn own() -> Cred {
    // getcred on itself fails only for a bad buffer, and cred's is good.
    cred(None).unwrap_or(Cred { ruid: 0, euid: 0, suid: 0, rgid: 0, egid: 0, sgid: 0, ngroups: 0, groups: [0; sys::NGROUPS as usize] })
}

/// This process's real user id.
pub fn getuid() -> u32 {
    own().ruid
}

/// This process's effective user id: the one that counts.
pub fn geteuid() -> u32 {
    own().euid
}

/// This process's real group id.
pub fn getgid() -> u32 {
    own().rgid
}

/// This process's effective group id.
pub fn getegid() -> u32 {
    own().egid
}

fn id(x: Option<u32>) -> i32 {
    x.map_or(sys::KEEP_ID, |v| v as i32)
}

/// Change this process's real, effective and saved user ids, None to
/// leave one (Unix's setresuid): root may name any, anyone else only
/// ids among its three (E_PERM).
pub fn setresuid(ruid: Option<u32>, euid: Option<u32>, suid: Option<u32>) -> io::Result<()> {
    sys::check(sys::call(sys::SYS_SETUID, &[id(ruid), id(euid), id(suid)])).map(|_| ())
}

/// The same for the group ids, as Unix's setresgid.
pub fn setresgid(rgid: Option<u32>, egid: Option<u32>, sgid: Option<u32>) -> io::Result<()> {
    sys::check(sys::call(sys::SYS_SETGID, &[id(rgid), id(egid), id(sgid)])).map(|_| ())
}

/// Become user `uid` for good, as Unix's setuid does for root: all
/// three ids.
pub fn setuid(uid: u32) -> io::Result<()> {
    setresuid(Some(uid), Some(uid), Some(uid))
}

/// Join group `gid` for good: all three group ids.
pub fn setgid(gid: u32) -> io::Result<()> {
    setresgid(Some(gid), Some(gid), Some(gid))
}

/// Set this process's supplementary groups, at most NGROUPS: root only
/// (E_PERM), E_INVAL for too many.
pub fn setgroups(groups: &[u32]) -> io::Result<()> {
    let mut w: Words<{ 3 * sys::NGROUPS as usize + 4 }> = Words::new();
    if groups.len() > sys::NGROUPS as usize {
        return Err(io::Error::from_raw(sys::E_INVAL));
    }
    for (k, &g) in groups.iter().enumerate() {
        w.set_word_i64(3 * k as i32, g as i64);
    }
    sys::check(sys::call(sys::SYS_SETGROUPS, &[w.ptr() as i32, groups.len() as i32])).map(|_| ())
}

/// A user, a line of /etc/passwd.
#[derive(Clone)]
#[cfg_attr(test, derive(Debug))]
pub struct User {
    pub name: String,
    pub uid: u32,
    pub gid: u32,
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
    pub gid: u32,
    /// The users in it besides those whose own group it is.
    pub members: Vec<String>,
}

/// The fields of each line of the file at `path` with at least `n` of
/// them, comments and blank lines left out. A missing file has none.
fn lines(path: &str, n: usize, mut each: impl FnMut(&[&str]) -> bool) {
    let Ok(text) = crate::fs::read_to_string(path) else {
        return;
    };
    for line in text.lines() {
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut f = [""; 7];
        let mut k = 0;
        for field in line.split(':') {
            if k == f.len() {
                break;
            }
            f[k] = field;
            k += 1;
        }
        if k >= n && each(&f[..k]) {
            return;
        }
    }
}

fn user_from(f: &[&str]) -> Option<User> {
    let field = |k: usize| String::from(f.get(k).copied().unwrap_or(""));
    Some(User {
        name: field(0),
        uid: f[2].parse().ok()?,
        gid: f[3].parse().ok()?,
        gecos: field(4),
        home: field(5),
        shell: field(6),
    })
}

fn group_from(f: &[&str]) -> Option<Group> {
    let members = f.get(3).copied().unwrap_or("");
    Some(Group {
        name: String::from(f[0]),
        gid: f[2].parse().ok()?,
        members: members.split(',').filter(|m| !m.is_empty()).map(String::from).collect(),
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
pub fn user_by_uid(uid: u32) -> Option<User> {
    find_user(|u| u.uid == uid)
}

/// The user named `name`, as getpwnam.
pub fn user_by_name(name: &str) -> Option<User> {
    find_user(|u| u.name == name)
}

/// The group with id `gid`, as getgrgid.
pub fn group_by_gid(gid: u32) -> Option<Group> {
    find_group(|g| g.gid == gid)
}

/// The group named `name`, as getgrnam.
pub fn group_by_name(name: &str) -> Option<Group> {
    find_group(|g| g.name == name)
}

/// The groups that list user `name` as a member, as getgrouplist leaves
/// them (its own group, which /etc/passwd gives, not included).
pub fn groups_of(name: &str) -> Vec<u32> {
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

/// User `name`'s password hash from /etc/shadow: None if the file has
/// no line for it, or cannot be read (not root).
pub fn shadow_hash(name: &str) -> Option<String> {
    let mut found = None;
    lines(SHADOW, 2, |f| {
        if f[0] == name {
            found = Some(String::from(f[1]));
        }
        found.is_some()
    });
    found
}

/// Set user `name`'s password hash in /etc/shadow, adding a line for it
/// if there is none: the file is written anew beside the old one, mode
/// 600 and root's (a setuid program makes it, whose group is still its
/// user's), and renamed over it, so that a reader sees one or the other.
pub fn set_shadow_hash(name: &str, hash: &str) -> io::Result<()> {
    let old = match crate::fs::read_to_string(SHADOW) {
        Ok(text) => text,
        Err(e) if e.kind() == io::ErrorKind::NotFound => String::new(),
        Err(e) => return Err(e),
    };
    let mut text = String::new();
    let mut done = false;
    for line in old.lines() {
        if line.split(':').next() == Some(name) && !done {
            let rest = line.splitn(3, ':').nth(2);
            text.push_str(name);
            text.push(':');
            text.push_str(hash);
            if let Some(rest) = rest {
                text.push(':');
                text.push_str(rest);
            }
            done = true;
        } else {
            text.push_str(line);
        }
        text.push('\n');
    }
    if !done {
        text.push_str(name);
        text.push(':');
        text.push_str(hash);
        text.push('\n');
    }
    let new = "/etc/shadow.new";
    let _ = crate::fs::remove_file(new);
    // Made 600 from the start: a setuid caller's umask is its user's, so
    // the default 0o666 would leave it open to them until the chmod, and
    // a descriptor taken in that moment outlives the chmod. The chmod
    // stays, to make it exactly 600 whatever the mask.
    let mut f =
        crate::fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(new)?;
    crate::fs::set_permissions(new, crate::fs::Permissions::from_mode(0o600))?;
    crate::fs::chown(new, Some(ROOT as i32), Some(sys::ROOT_GID))?;
    io::Write::write_all(&mut f, text.as_bytes())?;
    drop(f);
    crate::fs::rename(new, SHADOW)
}

/// Print `prompt` on standard output and read a line from standard
/// input, as typed at the console or over telnet: echoed if `echo` (a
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
    groups.truncate(sys::NGROUPS as usize);
    setgroups(&groups)?;
    setgid(user.gid)?;
    setuid(user.uid)
}

// --- words (#221) -------------------------------------------------------------
//
// The `_w` forms take and give trynum's types. They sit beside the forms
// above, whose bodies stay as they are until #223, so a program that
// uses none of them carries none of them. An id is a word; one the start
// code cannot take (past an i32) is E_INVAL, and one no user or group
// has finds none, rather than the id it would be cut to.

/// `ROOT` as a word.
pub const ROOT_W: Word = word::ROOT_UID;

impl Cred {
    pub fn ruid_w(&self) -> Word {
        Word::new(self.ruid.into())
    }

    pub fn euid_w(&self) -> Word {
        Word::new(self.euid.into())
    }

    pub fn suid_w(&self) -> Word {
        Word::new(self.suid.into())
    }

    pub fn rgid_w(&self) -> Word {
        Word::new(self.rgid.into())
    }

    pub fn egid_w(&self) -> Word {
        Word::new(self.egid.into())
    }

    pub fn sgid_w(&self) -> Word {
        Word::new(self.sgid.into())
    }

    /// `groups` as words.
    pub fn groups_w(&self) -> impl Iterator<Item = Word> + '_ {
        self.groups().iter().map(|&g| Word::new(g.into()))
    }
}

/// `cred` with a word: E_NOPROC for a number no process has.
pub fn cred_w(pid: Option<Word>) -> io::Result<Cred> {
    // `cred` passes its number on as an i32: one past an i32, or negative,
    // is no process, not the caller (2^32 - 1 cut is FOR_SELF).
    let no = || io::Error::from_raw_w(word::E_NOPROC);
    let pid = pid.map(|p| p.to_i32().and_then(|p| p.try_into().ok()).ok_or_else(no));
    cred(pid.transpose()?)
}

pub fn getuid_w() -> Word {
    own().ruid_w()
}

pub fn geteuid_w() -> Word {
    own().euid_w()
}

pub fn getgid_w() -> Word {
    own().rgid_w()
}

pub fn getegid_w() -> Word {
    own().egid_w()
}

/// An id a twin passes on: KEEP_ID, or 0 to i32::MAX; else E_INVAL. Ids
/// stay at i32 until #223 widens them with the readers, which cut a word
/// to 32 bits: an id of 2^32 would read back as root's 0.
pub(crate) fn check_id(id: Word) -> io::Result<()> {
    match id.to_i32() {
        Some(v) if v >= sys::KEEP_ID => Ok(()),
        _ => Err(io::Error::from_raw_w(word::E_INVAL)),
    }
}

/// `setresuid` with words.
pub fn setresuid_w(ruid: Option<Word>, euid: Option<Word>, suid: Option<Word>) -> io::Result<()> {
    // None is KEEP_ID, -1, the kernel's encoding: an id of -1 keeps the old one too.
    let ids = [ruid, euid, suid].map(|x| x.unwrap_or(word::KEEP_ID));
    ids.iter().try_for_each(|&id| check_id(id))?;
    sys::check_w(sys::call_w(word::SYS_SETUID, &ids)).map(|_| ())
}

/// `setresgid` with words.
pub fn setresgid_w(rgid: Option<Word>, egid: Option<Word>, sgid: Option<Word>) -> io::Result<()> {
    // None is KEEP_ID, -1, as in `setresuid_w`.
    let ids = [rgid, egid, sgid].map(|x| x.unwrap_or(word::KEEP_ID));
    ids.iter().try_for_each(|&id| check_id(id))?;
    sys::check_w(sys::call_w(word::SYS_SETGID, &ids)).map(|_| ())
}

pub fn setuid_w(uid: Word) -> io::Result<()> {
    setresuid_w(Some(uid), Some(uid), Some(uid))
}

pub fn setgid_w(gid: Word) -> io::Result<()> {
    setresgid_w(Some(gid), Some(gid), Some(gid))
}

/// `setgroups` with words: a group outside 0 to i32::MAX is E_INVAL,
/// as `check_id`, before any reaches the kernel.
pub fn setgroups_w(groups: &[Word]) -> io::Result<()> {
    let mut w: Words<{ 3 * index::NGROUPS + 4 }> = Words::new();
    if groups.len() > index::NGROUPS {
        return Err(io::Error::from_raw_w(word::E_INVAL));
    }
    for (k, &g) in groups.iter().enumerate() {
        if g < Word::ZERO {
            return Err(io::Error::from_raw_w(word::E_INVAL));
        }
        check_id(g)?;
        w.set_word_w(3 * k, g);
    }
    let args = [w.ptr_w(), sys::len_w(groups.len())];
    sys::check_w(sys::call_w(word::SYS_SETGROUPS, &args)).map(|_| ())
}

impl User {
    pub fn uid_w(&self) -> Word {
        Word::new(self.uid.into())
    }

    pub fn gid_w(&self) -> Word {
        Word::new(self.gid.into())
    }
}

impl Group {
    pub fn gid_w(&self) -> Word {
        Word::new(self.gid.into())
    }
}

/// `user_by_uid` with a word.
pub fn user_by_uid_w(uid: Word) -> Option<User> {
    find_user(|u| u.uid_w() == uid)
}

/// `group_by_gid` with a word.
pub fn group_by_gid_w(gid: Word) -> Option<Group> {
    find_group(|g| g.gid_w() == gid)
}

/// `groups_of` as words.
pub fn groups_of_w(name: &str) -> impl Iterator<Item = Word> {
    groups_of(name).into_iter().map(|g| Word::new(g.into()))
}
