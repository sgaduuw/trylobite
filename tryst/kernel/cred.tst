// Users (docs/kernel.md, Users): each process's user and group ids, which it
// inherits from its parent and may change by the rules of Unix's setresuid. The
// kernel attaches no meaning to a number but ROOT_UID, which every check lets
// through; the file server asks for a caller's ids (getcred) and checks a file's
// permissions itself.
//
// The ids are the process's own, in its first thread's record: a thread reads and
// changes them through `Proc::space()`. They are PROC's (design 3.3): the calls
// here take it, and spawn holds it to inherit or give them.

use layout::CRED;
use layout::CR_RUID;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_NOPROC;
use layout::E_PERM;
use layout::FOR_SELF;
use layout::KEEP_ID;
use layout::NGROUPS;
use layout::PCB_A1;
use layout::PCB_A2;
use layout::PCB_A3;
use layout::PCB_EGID;
use layout::PCB_EUID;
use layout::PCB_GROUPS;
use layout::PCB_NGROUPS;
use layout::PCB_RGID;
use layout::PCB_RUID;
use layout::PCB_SGID;
use layout::PCB_SUID;
use layout::ROOT_UID;
use mem::record;
use proc::Proc;
use proc::lock_proc;
use proc::proc_held;
use proc::unlock_proc;
use word::copy;
use word::load;

// A new process `c` of process `par`: its parent's ids, CRED trytes as getcred
// gives them (include/layout.s). Init has none to copy, and its zeroed record
// makes it root.
pub fn inherit(c: Proc, par: Proc) {
    debug_assert(proc_held());
    copy(c.addr() + PCB_RUID - 1, par.addr() + PCB_RUID - 1, CRED)
}

// The ids a new child runs as (spawnw, spawnas), each KEEP_ID to leave the one it
// inherited, in the order of spawnas's RA_ record: the user and group, effective
// and saved, and the real user and group.
#[derive(Copy, Clone)]
pub struct RunAs {
    pub uid: Word,
    pub gid: Word,
    pub ruid: Word,
    pub rgid: Word,
}

impl RunAs {
    // Whether process or thread `p` may start a child as these: 0, or the first
    // one's failure. Only root may name an id.
    pub fn check(self, p: Proc) -> Word {
        let ids = [self.uid, self.gid, self.ruid, self.rgid];
        for id in ids[..] {
            if id != KEEP_ID {
                if id < 0 {
                    return E_INVAL;
                }
                if !is_root(p) {
                    return E_PERM;
                }
            }
        }
        0
    }

    // A setuid or setgid program's child `c`, or a supervisor's daemon, runs as
    // these. Real ids too, so that a child root starts as another user has no 0
    // left among its ids to setuid back to.
    pub fn give(self, c: Proc) {
        debug_assert(proc_held());
        set(c, PCB_EUID, self.uid);
        set(c, PCB_SUID, self.uid);
        set(c, PCB_EGID, self.gid);
        set(c, PCB_SGID, self.gid);
        set(c, PCB_RUID, self.ruid);
        set(c, PCB_RGID, self.rgid);
    }
}

// Set the id at `field` of `c`'s record, but for KEEP_ID.
fn set(c: Proc, field: Word, id: Word) {
    if id != KEEP_ID {
        c.set(field, id);
    }
}

// Whether process or thread `p` acts as root: its effective user id.
fn is_root(p: Proc) -> bool {
    p.space().get(PCB_EUID) == ROOT_UID
}

// Whether process `p` may signal process `q` with kill(KILL_ANY), as Unix's rule:
// root may signal any, anyone else a process whose real or saved user id is its
// real or effective one.
pub fn may_signal(p: Proc, q: Proc) -> bool {
    let me = p.space();
    let real = me.get(PCB_RUID);
    let acts = me.get(PCB_EUID);
    let to = q.space();
    let r = to.get(PCB_RUID);
    let s = to.get(PCB_SUID);
    acts == ROOT_UID || r == real || r == acts || s == real || s == acts
}

// getcred(pid, buffer): the CR_ words of process pid, or of the caller for
// FOR_SELF, at buffer.
pub fn getcred(p: Proc) -> Word {
    lock_proc();
    let r = gets(p);
    unlock_proc();
    r
}

fn gets(p: Proc) -> Word {
    debug_assert(proc_held());
    let pid = p.get(PCB_A1);
    if pid != FOR_SELF && !Proc::lives(pid) {
        return E_NOPROC;
    }
    let q = if pid == FOR_SELF { p } else { Proc::of(pid) };
    match record(p, p.get(PCB_A2), CRED) {
        Some(b) => {
            // The record is the PCB's ids as they are (layout.s asserts it).
            b.put(CR_RUID - 1, q.space().addr() + PCB_RUID - 1, CRED);
            0
        }
        None => E_FAULT,
    }
}

// setuid(ruid, euid, suid) and setgid(rgid, egid, sgid): set the three ids from
// `first`, PCB_RUID or PCB_RGID, on to a1, a2 and a3, each KEEP_ID to leave it.
// Root may name any id; anyone else only one of the three it has. All change or
// none does.
pub fn set_ids(p: Proc, first: Word) -> Word {
    lock_proc();
    let r = sets(p, first);
    unlock_proc();
    r
}

fn sets(p: Proc, first: Word) -> Word {
    debug_assert(proc_held());
    let me = p.space();
    let root = is_root(me);
    let r = me.get(first);
    let e = me.get(first + 3);
    let s = me.get(first + 6);
    let want = [p.get(PCB_A1), p.get(PCB_A2), p.get(PCB_A3)];
    for id in want[..] {
        if id != KEEP_ID {
            if id < 0 {
                return E_INVAL;
            }
            if !root && id != r && id != e && id != s {
                return E_PERM;
            }
        }
    }
    for k in 0..3 {
        set(me, first + 3 * k, want[k]);
    }
    0
}

// setgroups(buffer, n): the caller's supplementary groups are the n words at
// buffer. Only root may.
pub fn setgroups(p: Proc) -> Word {
    lock_proc();
    let r = groups(p);
    unlock_proc();
    r
}

fn groups(p: Proc) -> Word {
    debug_assert(proc_held());
    let me = p.space();
    if !is_root(me) {
        return E_PERM;
    }
    let at = p.get(PCB_A1);
    let n = p.get(PCB_A2);
    if n < 0 || n > NGROUPS {
        return E_INVAL;
    }
    if at % 3 != 0 {
        return E_FAULT;
    }
    let mut groups: [Word; NGROUPS] = [0; NGROUPS];
    if n > 0 {
        let b = match record(p, at, 3 * n) {
            Some(b) => b,
            None => return E_FAULT,
        };
        for k in 0..n {
            groups[k] = load(b.at(3 * k));
            if groups[k] < 0 {
                return E_INVAL;
            }
        }
    }
    me.set(PCB_NGROUPS, n);
    for k in 0..NGROUPS {
        me.set(PCB_GROUPS + 3 * k, groups[k]);
    }
    0
}
