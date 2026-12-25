// Starting other programs and waiting for them, as crates/trystd's process
// has it, as much as the programs need.

use env;
use fs;
use layout::E_NAMETOOLONG;
use layout::E_NOENT;
use layout::E_NOTDIR;
use layout::FOR_SELF;
use layout::PATH_MAX;
use layout::PGRP_CHILDREN;
use layout::PGRP_NEW;
use layout::PGRP_RELEASE;
use layout::SYS_EXIT;
use layout::SYS_GETPID;
use layout::SYS_SETPGRP;
use layout::SYS_SPAWN;
use layout::SYS_WAIT;
use layout::SYS_WAITPID;
use layout::WAIT_EXITED;
use layout::WAIT_FAULTED;
use layout::WAIT_STOPPED;
use layout::WAIT_UNTRACED;
use sys::tst_sys;
use sys::tst_sys2;

// This process's number.
pub fn id() -> Word {
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_GETPID, 0, 0, 0, 0, 0) }
}

// End this program now with `code`, dropping nothing. It does not come
// back: the Word is for a caller that has to give one.
pub fn exit(code: Word) -> Word {
    // SAFETY: the call names no memory.
    unsafe { tst_sys(SYS_EXIT, code, 0, 0, 0, 0) }
}

// How a child ended, or that it stopped: its exit code, the trap cause of
// its fault, or the signal.
#[derive(Copy, Clone)]
pub enum End { Exited(Word), Faulted(Word), Killed(Word), Stopped(Word) }

// Wait for child `pid` to end or, with `stops`, to stop.
pub fn wait(pid: Word, stops: bool) -> Result[End, Word] {
    let mut more: [Word; 3] = [0; 3];
    let call = if stops { SYS_WAITPID } else { SYS_WAIT };
    // SAFETY: the call names no memory, and the rest of its answer goes to
    // all words of more, which is this call's alone.
    let how = unsafe {
        tst_sys2(call, pid, WAIT_UNTRACED, 0, builtin::addr_mut(more[0]) as Word)
    };
    if how < 0 {
        return Err(how);
    }
    Ok(match how {
        WAIT_EXITED => End::Exited(more[0]),
        WAIT_FAULTED => End::Faulted(more[0]),
        WAIT_STOPPED => End::Stopped(more[0]),
        _ => End::Killed(more[0]),
    })
}

// Start program `number` of the kernel image: its process number.
pub fn spawn_image(number: Word) -> Result[Word, Word] {
    // SAFETY: the call names no memory.
    let got = unsafe { tst_sys(SYS_SPAWN, number, 0, 0, 0, 0) };
    if got < 0 { Err(got) } else { Ok(got) }
}

// Put this process in a new group, which it leads.
pub fn lead_group() -> Result[(), Word] {
    group(FOR_SELF, PGRP_NEW, 0)
}

// The group the children this program starts from now on join, from their
// first instruction: PGRP_NEW, each leading its own, PGRP_SAME, this
// program's, or that of a child. With `held` they start stopped, until
// `release_group`.
pub fn set_children_group(g: Word, held: bool) -> Result[(), Word] {
    group(PGRP_CHILDREN, g, if held { 1 } else { 0 })
}

// Let the held children of group `g` go.
pub fn release_group(g: Word) -> Result[(), Word] {
    group(PGRP_RELEASE, g, 0)
}

fn group(who: Word, g: Word, held: Word) -> Result[(), Word] {
    // SAFETY: the call names no memory.
    let got = unsafe { tst_sys(SYS_SETPGRP, who, g, held, 0, 0) };
    if got < 0 { Err(got) } else { Ok(()) }
}

// Run a program and wait for it to end: whether it gave 0. Err if it could
// not be started.
pub fn run(args: [Tryte]) -> Result[bool, Word] {
    match wait(start(args)?, false)? {
        End::Exited(code) => Ok(code == 0),
        _ => Ok(false),
    }
}

// Start a program with this one's descriptors and environment: its process
// number. `args` is its arguments, each ended by a 0. The first is the
// program: a path if it has a slash, else the first file of that name in
// the directories $PATH lists (/bin:/sbin if it is not set).
pub fn start(args: [Tryte]) -> Result[Word, Word] {
    let vars = env::vars();
    match vars.find("PATH") {
        Some(i) => start_by(args, env::value(vars.at(i)), fn(path) fs::spawn(path, args)),
        None => start_by(args, "/bin:/sbin", fn(path) fs::spawn(path, args)),
    }
}

// The same by `spawn` of a path, with the directories `dirs`, which have a :
// between them.
pub fn start_by[F: FnMut([Tryte]) -> Result[Word, Word]](
    args: [Tryte],
    dirs: [Tryte],
    inout spawn: F,
) -> Result[Word, Word] {
    let name = args[..args.position(fn(t) t as Word == 0).unwrap_or(args.len())];
    if name.position(fn(t) t == '/').is_some() { spawn(name) } else { search(dirs, name, inout spawn) }
}

// Start `name`, by `spawn` of a path, from the first of `dirs`, which have a
// : between them, that has it. An empty one is the current directory.
pub fn search[F: FnMut([Tryte]) -> Result[Word, Word]](
    dirs: [Tryte],
    name: [Tryte],
    inout spawn: F,
) -> Result[Word, Word] {
    let mut path: [Tryte; PATH_MAX] = [0; PATH_MAX];
    let mut last = E_NOENT;
    let mut at = 0;
    while at <= dirs.len() {
        let end = at + dirs[at..].position(fn(t) t == ':').unwrap_or(dirs.len() - at);
        let made = if end == at {
            fs::into(inout path[..], ".", name)
        } else {
            fs::into(inout path[..], dirs[at..end], name)
        };
        let got = match made {
            Some(n) => spawn(path[..n]),
            None => Err(E_NAMETOOLONG),
        };
        match got {
            Ok(pid) => return Ok(pid),
            Err(e) => {
                if e != E_NOENT && e != E_NOTDIR && e != E_NAMETOOLONG {
                    return Err(e);
                }
                last = e;
            }
        }
        at = end + 1;
    }
    Err(last)
}
