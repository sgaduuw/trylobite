// Who a call is for, and what it may do: servers/fsd/src/lib.rs's `Who`,
// its permission checks by mode.tst's arithmetic rather than B32's binary
// operators.

use tryfs::fs::Inode;
use tryfs::fs::Time;
use tryfs::layout::E_ACCES;
use tryfs::layout::MAY_EXEC;
use tryfs::layout::MAY_READ;
use tryfs::layout::MAY_WRITE;
use tryfs::layout::NGROUPS;
use tryfs::layout::ROOT_UID;
use tryfs::layout::T_DIR;
use tryfs::layout::T_FILE;
use mode;
use mode::TWO_3;
use mode::TWO_6;

// Anyone's execute bit: the others' MAY_EXEC, and the group's and the
// owner's, shifted up to theirs (three different bits, so a sum).
const ANY_EXEC: Word = MAY_EXEC + MAY_EXEC * TWO_3 + MAY_EXEC * TWO_6;

// Its process's effective ids and supplementary groups (getcred), which
// the permissions are checked against.
#[derive(Copy, Clone)]
pub struct Who {
    pub uid: Word,
    pub gid: Word,
    // 0 to NGROUPS.
    pub ngroups: Word,
    pub groups: [Word; NGROUPS],
}

impl Who {
    // All zeros, as the Rust server's zeroed record holds before its first
    // call: uid and gid 0, which are root's ids, and no groups. A call
    // that checks them sets the caller's first (Server::whom).
    pub fn zeroed() -> Who {
        Who { uid: 0, gid: 0, ngroups: 0, groups: [0; NGROUPS] }
    }

    pub fn root(self) -> bool {
        self.uid == ROOT_UID
    }

    pub fn in_group(self, g: Word) -> bool {
        self.gid == g || self.groups[0..self.ngroups].any(fn(x) x == g)
    }

    // Whether it may do `want` (MAY_ bits) to `node`, as Unix decides: the
    // owner's bits if it owns it, else the group's if it is in the group,
    // else the others'. Root may do anything but run a file no class may
    // run.
    pub fn may(self, node: Inode, want: Word) -> bool {
        self.may_as(node.mode, node.uid, node.gid, node.is_dir(), want)
    }

    // `may` for what has mode `m`, `uid` and `gid`, and is a directory or
    // not.
    pub fn may_as(self, m: Word, uid: Word, gid: Word, is_dir: bool, want: Word) -> bool {
        if self.root() {
            return !mode::any(want, MAY_EXEC) || is_dir || mode::any(m, ANY_EXEC);
        }
        let class = if uid == self.uid {
            mode::shr(m, 6)
        } else if self.in_group(gid) {
            mode::shr(m, 3)
        } else {
            mode::bits(m)
        };
        mode::all(class, want)
    }

    // E_ACCES unless it may do `want` to `node`.
    pub fn check(self, node: Inode, want: Word) -> Result[(), Word] {
        if self.may(node, want) { Ok(()) } else { Err(E_ACCES) }
    }

    // Whether a new name of group `gid` may keep a setgid bit it asked
    // for: root may, a directory does (the design clears the bit on a
    // file only), and so does a caller in `gid`. Without that, someone
    // could make a file in another group's setgid directory, with the bit
    // and any program in it, and run it in a group it is not in.
    pub fn keeps_setgid(self, gid: Word, is_dir: bool) -> bool {
        self.root() || is_dir || self.in_group(gid)
    }

    // Whether it may change `node`'s permissions and times: its owner or
    // root.
    pub fn owns(self, node: Inode) -> bool {
        self.root() || node.uid == self.uid
    }
}

// A file of `uid` and `gid` with `mode`, a directory if `dir`.
fn node(mode: Word, uid: Word, gid: Word, dir: bool) -> Inode {
    let t = Time { secs: 0, nanos: 0 };
    let typ = if dir { T_DIR } else { T_FILE };
    Inode {
        ino: 2, typ: typ, mode: mode, uid: uid, gid: gid, links: 1, size: 0,
        atime: t, mtime: t, ctime: t, btime: t, parent: 1,
    }
}

// uid 5, in group 7 and, beside it, 9.
fn user() -> Who {
    let mut w = Who::zeroed();
    w.uid = 5;
    w.gid = 7;
    w.ngroups = 2;
    w.groups[0] = 3;
    w.groups[1] = 9;
    w
}

#[test]
fn a_caller_is_in_its_group_and_its_supplementary_ones() {
    let u = user();
    assert(u.in_group(7));
    assert(u.in_group(3));
    assert(u.in_group(9));
    assert(!u.in_group(8));
    // Only the first ngroups count: the rest of the array is 0.
    assert(!u.in_group(0));
    assert(!u.root());
    assert(Who::zeroed().root());
}

#[test]
fn the_owner_then_the_group_then_others_decide() {
    let u = user();
    // 0o641: the owner reads and writes, the group reads,
    // others may only run it.
    let m = 417;
    assert(u.may(node(m, 5, 8, false), MAY_READ + MAY_WRITE));
    assert(!u.may(node(m, 5, 8, false), MAY_EXEC));
    assert(u.may(node(m, 6, 9, false), MAY_READ));
    assert(!u.may(node(m, 6, 9, false), MAY_WRITE));
    assert(!u.may(node(m, 6, 9, false), MAY_EXEC));
    assert(u.may(node(m, 6, 8, false), MAY_EXEC));
    assert(!u.may(node(m, 6, 8, false), MAY_READ));
    // The owner's class decides even where others' would allow more.
    assert(!u.may(node(7, 5, 8, false), MAY_READ));
    assert(u.check(node(m, 5, 8, false), MAY_READ).is_ok());
    assert(u.check(node(m, 6, 8, false), MAY_WRITE) == Err(E_ACCES));
}

#[test]
fn root_runs_only_what_some_class_may_run() {
    let r = Who::zeroed();
    assert(r.may(node(0, 5, 8, false), MAY_READ + MAY_WRITE));
    assert(!r.may(node(438, 5, 8, false), MAY_EXEC)); // 0o666
    assert(r.may(node(8, 5, 8, false), MAY_EXEC)); // the group's
    assert(r.may(node(0, 5, 8, true), MAY_EXEC)); // a directory
    // A mode no word of 32 bits can be has no execute bit.
    assert(!r.may(node(-1, 5, 8, false), MAY_EXEC));
}

#[test]
fn setgid_is_kept_by_root_directories_and_the_group() {
    let u = user();
    assert(u.keeps_setgid(9, false));
    assert(!u.keeps_setgid(8, false));
    assert(u.keeps_setgid(8, true));
    assert(Who::zeroed().keeps_setgid(8, false));
    assert(u.owns(node(0, 5, 8, false)));
    assert(!u.owns(node(0, 6, 7, false)));
    assert(Who::zeroed().owns(node(0, 6, 7, false)));
}
