//! Users (docs/kernel.md, Users): each process's user and group ids,
//! which it inherits from its parent and may change by the rules of
//! Unix's setresuid. The kernel attaches no meaning to a number but
//! ROOT_UID, which every check lets through; the file server asks for a
//! caller's ids (getcred) and checks a file's permissions itself.
//!
//! The ids are the process's own, in its first thread's record: a
//! thread reads and changes them through `Proc::space()`.

use crate::layout::*;
use crate::mem::uva;
use crate::proc::Proc;
use crate::syscall::RESUME;
use crate::word::{Word, store_at};

/// The ids, in the record's order: real, effective, saved user ids,
/// the same group ids, the supplementary groups' count and the groups.
const IDS: Word = (PCB_GROUPS - PCB_RUID) / 3 + NGROUPS;

/// A new process `c` of parent `par` (spawn): its parent's ids. Init
/// has none to copy, and its zeroed record makes it root.
pub fn inherit(c: Proc, par: Proc) {
    let par = par.space();
    for k in 0..IDS {
        c.set(PCB_RUID + 3 * k, par.get(PCB_RUID + 3 * k));
    }
}

/// A setuid or setgid program's child `c` (spawnw, spawnas): it runs as
/// `uid` and `gid`, effective and saved, each KEEP_ID to leave the ids
/// it inherited.
pub fn run_as(c: Proc, uid: Word, gid: Word) {
    if uid != KEEP_ID {
        c.set(PCB_EUID, uid);
        c.set(PCB_SUID, uid);
    }
    if gid != KEEP_ID {
        c.set(PCB_EGID, gid);
        c.set(PCB_SGID, gid);
    }
}

/// Whether process `p` acts as root: its effective user id.
pub fn is_root(p: Proc) -> bool {
    p.space().get(PCB_EUID) == ROOT_UID
}

/// Whether process `p` may signal process `q` with kill(KILL_ANY), as
/// Unix's rule: root may signal any, anyone else a process whose real
/// or saved user id is its real or effective one.
pub fn may_signal(p: Proc, q: Proc) -> bool {
    let (p, q) = (p.space(), q.space());
    if p.get(PCB_EUID) == ROOT_UID {
        return true;
    }
    let mine = [p.get(PCB_RUID), p.get(PCB_EUID)];
    mine.contains(&q.get(PCB_RUID)) || mine.contains(&q.get(PCB_SUID))
}

/// getcred(pid, buffer).
pub fn sys_getcred(p: Proc) -> i32 {
    let r = getcred(p);
    p.set(PCB_A0, r);
    RESUME
}

fn getcred(p: Proc) -> Word {
    let pid = p.get(PCB_A1);
    let q = if pid == FOR_SELF {
        p.space()
    } else {
        match Proc::alive(pid) {
            Some(q) => q.space(),
            None => return E_NOPROC,
        }
    };
    let at = p.get(PCB_A2);
    if at % 3 != 0 {
        return E_FAULT; // words must be aligned
    }
    let Some((first, left)) = uva(p, at + CR_RUID - 1) else {
        return E_FAULT;
    };
    if left < CRED {
        return E_FAULT; // not all in one page
    }
    // The buffer, as its words see it: CR_ order is the record's.
    let b = first.wrapping_offset((1 - CR_RUID) as isize);
    for k in 0..IDS {
        store_at(b, CR_RUID + 3 * k, q.get(PCB_RUID + 3 * k));
    }
    0
}

/// setuid(ruid, euid, suid).
pub fn sys_setuid(p: Proc) -> i32 {
    let r = set_ids(p, PCB_RUID);
    p.set(PCB_A0, r);
    RESUME
}

/// setgid(rgid, egid, sgid).
pub fn sys_setgid(p: Proc) -> i32 {
    let r = set_ids(p, PCB_RGID);
    p.set(PCB_A0, r);
    RESUME
}

/// Set the three ids from `first` (PCB_RUID or PCB_RGID) to the
/// caller's a1 to a3, each KEEP_ID to leave it. Root may name any id;
/// anyone else only one of the three it has. All change or none does.
fn set_ids(p: Proc, first: Word) -> Word {
    let me = p.space();
    let root = is_root(me);
    let now = [me.get(first), me.get(first + 3), me.get(first + 6)];
    let want = [p.get(PCB_A1), p.get(PCB_A2), p.get(PCB_A3)];
    for &id in &want {
        if id == KEEP_ID {
            continue;
        }
        if id < 0 {
            return E_INVAL;
        }
        if !root && !now.contains(&id) {
            return E_PERM;
        }
    }
    for (k, &id) in want.iter().enumerate() {
        if id != KEEP_ID {
            me.set(first + 3 * k as Word, id);
        }
    }
    0
}

/// setgroups(buffer, n).
pub fn sys_setgroups(p: Proc) -> i32 {
    let r = setgroups(p);
    p.set(PCB_A0, r);
    RESUME
}

fn setgroups(p: Proc) -> Word {
    let me = p.space();
    if !is_root(me) {
        return E_PERM;
    }
    let (at, n) = (p.get(PCB_A1), p.get(PCB_A2));
    if !(0..=NGROUPS).contains(&n) {
        return E_INVAL;
    }
    if at % 3 != 0 {
        return E_FAULT;
    }
    let mut groups = [0; NGROUPS as usize];
    if n > 0 {
        let Some((first, left)) = uva(p, at - 1) else {
            return E_FAULT;
        };
        if left < 3 * n {
            return E_FAULT;
        }
        let b = first.wrapping_offset(1); // its first word
        for k in 0..n as usize {
            let g = crate::word::load_at(b, 3 * k as Word);
            if g < 0 {
                return E_INVAL;
            }
            groups[k] = g;
        }
    }
    me.set(PCB_NGROUPS, n);
    for (k, &g) in groups.iter().enumerate() {
        me.set(PCB_GROUPS + 3 * k as Word, g);
    }
    0
}
