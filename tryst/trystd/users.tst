// Users and groups, as crates/trystd's users has them: the ids a process
// runs as, which the kernel keeps, and the names for them, which
// /etc/passwd and /etc/group give and the kernel never reads.

use fs;
use layout::CRED;
use layout::CR_EGID;
use layout::CR_EUID;
use layout::CR_GROUPS;
use layout::CR_NGROUPS;
use layout::CR_RGID;
use layout::CR_RUID;
use layout::CR_SGID;
use layout::CR_SUID;
use layout::FOR_SELF;
use layout::NGROUPS;
use layout::SYS_GETCRED;
use layout::SYS_SETGROUPS;
use sys::tst_sys;

// The ids a process runs as.
pub struct Cred { words: [Word; CRED / 3] }

// This process's.
pub fn own() -> Cred {
    // It fails only for a bad address or a process that is not there. An id
    // of 0 would be root's, so there is no guessing one.
    cred(FOR_SELF).unwrap()
}

// Process `pid`'s: Err if there is none.
pub fn cred(pid: Word) -> Result[Cred, Word] {
    let mut w: [Word; CRED / 3] = [0; CRED / 3];
    // SAFETY: the kernel writes CRED trytes, from the first of the word at
    // this address: all of w, which is this call's alone.
    let got = unsafe { tst_sys(SYS_GETCRED, pid, builtin::addr_mut(w[0]) as Word, 0, 0, 0) };
    if got < 0 { Err(got) } else { Ok(Cred { words: w }) }
}

impl Cred {
    // The real user and group, the effective ones, which count, and the
    // saved ones.
    pub fn ruid(self) -> Word { self.words[CR_RUID / 3] }
    pub fn euid(self) -> Word { self.words[CR_EUID / 3] }
    pub fn rgid(self) -> Word { self.words[CR_RGID / 3] }
    pub fn egid(self) -> Word { self.words[CR_EGID / 3] }
    pub fn suid(self) -> Word { self.words[CR_SUID / 3] }
    pub fn sgid(self) -> Word { self.words[CR_SGID / 3] }

    // The groups it is in besides.
    pub fn groups(self) -> [Word] from self {
        let first = CR_GROUPS / 3;
        self.words[first..first + self.words[CR_NGROUPS / 3]]
    }
}

// Put this process in `groups` besides its own, at most NGROUPS of them, and
// in no other, which only root may. The children it starts are in them too.
pub fn set_groups(groups: [Word]) -> Result[(), Word] {
    let mut w: [Word; NGROUPS] = [0; NGROUPS]; // none has no address
    for i in groups.indices() {
        w[i] = groups[i];
    }
    // SAFETY: the kernel reads that many words from the first of w, which has
    // them.
    let got = unsafe {
        tst_sys(SYS_SETGROUPS, builtin::addr(w[0]) as Word, groups.len(), 0, 0, 0)
    };
    if got < 0 { Err(got) } else { Ok(()) }
}

// The fields of a line, by number: name:x:uid:gid:gecos:home:shell of a
// user, name:x:gid:member,member of a group.
pub const NAME: Word = 0;
pub const ID: Word = 2;
pub const USER_GID: Word = 3;
pub const HOME: Word = 5;
pub const SHELL: Word = 6;
pub const MEMBERS: Word = 3;

const RETURN: Tryte = 13;

// The text of /etc/passwd or /etc/group. A line counts if it is no comment
// and its fields from 2 to `last` are ids.
pub struct Table { text: Vec[Tryte], last: Word }

pub fn users() -> Table { table("/etc/passwd", USER_GID) }
pub fn groups() -> Table { table("/etc/group", ID) }

// The id `s` gives, a number or a user's name; the file is read only for a
// name.
pub fn user_id(s: [Tryte]) -> Option[Word] {
    match id(s) {
        Some(n) => Some(n),
        None => users().id_of(s),
    }
}

// The same with a group's name.
pub fn group_id(s: [Tryte]) -> Option[Word] {
    match id(s) {
        Some(n) => Some(n),
        None => groups().id_of(s),
    }
}

// One that cannot be read has no lines.
fn table(path: [Tryte], last: Word) -> Table {
    Table { text: fs::read(path).unwrap_or_else(fn(_) Vec::new()), last: last }
}

// A line of a Table that counts, as the Table's own `next` and the like
// give it.
#[derive(Copy, Clone)]
pub struct Row { start: Word, end: Word }

impl Table {
    // The first line that counts from `at` on, a line's start, and `at`
    // moved past it.
    pub fn next(self, inout at: Word) -> Option[Row] {
        while at < self.text.len() {
            let rest = self.text[at..];
            let end = at + rest.position(fn(t) t == '\n').unwrap_or(rest.len());
            // A return before it is no part of the last field, the shell.
            let cut = if end > at && self.text[end - 1] == RETURN { 1 } else { 0 };
            let row = Row { start: at, end: end - cut };
            at = end + 1;
            if self.counts(row) {
                return Some(row);
            }
        }
        None
    }

    fn counts(self, row: Row) -> bool {
        if row.start == row.end || self.text[row.start] == '#' {
            return false;
        }
        for k in 2..self.last + 1 {
            if id(self.field(row, k)).is_none() {
                return false;
            }
        }
        true
    }

    // Field `k` of `row`: empty for one it does not have.
    pub fn field(self, row: Row, k: Word) -> [Tryte] from self {
        let mut start = row.start;
        let mut left = k;
        for i in row.start..row.end {
            if self.text[i] == ':' {
                if left == 0 {
                    return self.text[start..i];
                }
                left -= 1;
                start = i + 1;
            }
        }
        if left == 0 { self.text[start..row.end] } else { self.text[..0] }
    }

    // Field `k` of `row`, one of its ids.
    pub fn number(self, row: Row, k: Word) -> Word {
        id(self.field(row, k)).unwrap()
    }

    // The first line with the name `name`.
    pub fn named(self, name: [Tryte]) -> Option[Row] {
        let mut at = 0;
        while let Some(row) = self.next(inout at) {
            if self.field(row, NAME).same(name) {
                return Some(row);
            }
        }
        None
    }

    // The first line with the id `n`.
    pub fn with(self, n: Word) -> Option[Row] {
        let mut at = 0;
        while let Some(row) = self.next(inout at) {
            if self.number(row, ID) == n {
                return Some(row);
            }
        }
        None
    }

    fn id_of(self, name: [Tryte]) -> Option[Word] {
        let row = self.named(name)?;
        Some(self.number(row, ID))
    }

    // The groups to put user `name` of group `gid` in, of a table of groups:
    // that one, then those that list it, as many as a process may have.
    pub fn groups_of(self, name: [Tryte], gid: Word) -> Vec[Word] {
        let mut groups = Vec::of([gid][..]);
        let mut at = 0;
        while let Some(row) = self.next(inout at) {
            let g = self.number(row, ID);
            if groups.len() < NGROUPS && g != gid && self.lists(row, name) {
                groups.push(g);
            }
        }
        groups
    }

    // Whether the group of `row` lists user `name` as a member.
    pub fn lists(self, row: Row, name: [Tryte]) -> bool {
        let members = self.field(row, MEMBERS);
        let mut start = 0;
        for i in 0..members.len() + 1 {
            if i == members.len() || members[i] == ',' {
                if i > start && members[start..i].same(name) {
                    return true;
                }
                start = i + 1;
            }
        }
        false
    }
}

// The most an id read from text may be, as Rust's trystd has it (a u32).
const ID_MAX: Word = 4294967295;

// An id as the files and a command line give it: digits, with a + before
// them or not.
fn id(s: [Tryte]) -> Option[Word] {
    let sign = if s.len() > 0 && s[0] == '+' { 1 } else { 0 };
    let digits = s[sign..];
    if digits.len() == 0 || digits[0] == '-' {
        return None;
    }
    let n = parse_word(digits)?;
    if n > ID_MAX { None } else { Some(n) }
}
