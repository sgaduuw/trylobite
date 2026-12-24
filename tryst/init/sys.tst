// Init's way to the kernel and to its host, servers/init/init.s.
//
// The calls that a server makes just as init does are in tryst/trysrv. A
// call that answers in a0 alone is builtin::sys, in place; one that answers
// in more goes through init_sys. Init catches no signals, so no call comes
// back with E_INTR.

use servers::COUNT;
use layout::FD_NOINHERIT;
use layout::E_NOPROC;
use layout::FOR_SELF;
use layout::FS_OPEN;
use layout::FS_SPAWN;
use layout::IO_GRANT;
use layout::KILL_ANY;
use layout::LOOKUP_WHILE;
use layout::O_RDONLY;
use layout::PGRP_CHILDREN;
use layout::PGRP_NEW;
use layout::PGRP_SAME;
use layout::SIGKILL;
use layout::SIGTERM;
use layout::SYS_CALL;
use layout::SYS_CLOSE;
use layout::SYS_DUP2;
use layout::SYS_FDFLAGS;
use layout::SYS_IOCALL;
use layout::SYS_KILL;
use layout::SYS_KILLPG;
use layout::SYS_LOOKUP;
use layout::SYS_PUTS;
use layout::SYS_READ;
use layout::SYS_RECEIVE;
use layout::SYS_SETPGRP;
use layout::SYS_SPAWN;
use layout::SYS_WAIT;

// System call `n` with its a1 to a3: its a0, and its a1 and a2 in the two
// words at `out`.
extern fn init_sys(n: Word, a: Word, b: Word, c: Word, out: *mut Word) -> Word;

// Sleep for `ticks` of the clock, microseconds.
extern fn init_nap(ticks: Word);

// How long a program that catches SIGTERM has to end, as naps: 3 seconds,
// what svcd gives a service.
const NAP: Word = 10000;
const NAPS: Word = 300;

// The program of the image that each server is, in the order of
// servers.tst, and last the shell's, or 0 for the one on the disk. Numbers
// of the build (shell.s), which tests change.
extern static init_programs: [Word; COUNT + 1];

pub fn program(k: Word) -> Word {
    // SAFETY: the host's data, which nothing writes.
    unsafe { init_programs[k] }
}

// The next message: who sent it, and its first two words.
pub fn receive() -> (Word, Word, Word) {
    let mut out: [Word; 2] = [0; 2];
    // SAFETY: init_sys stores two words from the first of out's two.
    let sender = unsafe { init_sys(SYS_RECEIVE, 0, 0, 0, builtin::addr_mut(out[0])) };
    (sender, out[0], out[1])
}

// Wait for child `pid` to end: how it did (WAIT_), and its exit code.
pub fn wait(pid: Word) -> (Word, Word) {
    let mut out: [Word; 2] = [0; 2];
    // SAFETY: as receive's.
    let how = unsafe { init_sys(SYS_WAIT, pid, 0, 0, builtin::addr_mut(out[0])) };
    (how, out[0])
}

// Wait until a server registers `name`, a string that ends with 0, or child
// `pid` ends: the server, or a failure, and its protocol version.
pub fn lookup_while(name: [Tryte], pid: Word) -> (Word, Word) {
    let mut out: [Word; 2] = [0; 2];
    // SAFETY: the kernel reads up to the 0; else as receive's.
    let server = unsafe {
        let at = builtin::addr(name[0]) as Word;
        init_sys(SYS_LOOKUP, at, LOOKUP_WHILE, pid, builtin::addr_mut(out[0]))
    };
    (server, out[0])
}

// Start program `n` of the image: its process, or a failure.
pub fn spawn(n: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_SPAWN, n) }
}

// Have file server `fs` start the program at `path`, a string that ends
// with 0, with `args`, strings that do: its process, or a failure.
pub fn spawn_file(fs: Word, path: [Tryte], args: [Tryte]) -> Word {
    // SAFETY: the server reads the path up to its 0, and as many trytes of
    // args as there are.
    unsafe {
        let at = builtin::addr(path[0]) as Word;
        builtin::sys(SYS_CALL, fs, FS_SPAWN, at, builtin::addr(args[0]) as Word, args.len())
    }
}

// Have file server `fs` open the file at `path`, a string that ends with 0,
// to read: a descriptor, or a failure.
pub fn open_file(fs: Word, path: [Tryte]) -> Word {
    // SAFETY: the server reads up to the 0.
    unsafe { builtin::sys(SYS_CALL, fs, FS_OPEN, builtin::addr(path[0]) as Word, O_RDONLY) }
}

// The descriptor that process `server` gives for its call `op`, which has
// no arguments, or a failure.
pub fn open(server: Word, op: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_CALL, server, op) }
}

// The grant for the device `name`, a string that ends with 0, from the
// devices descriptor `fd`: a descriptor, or a failure.
pub fn grant(fd: Word, name: [Tryte]) -> Word {
    // SAFETY: the file server reads up to the 0.
    unsafe { builtin::sys(SYS_IOCALL, fd, IO_GRANT, builtin::addr(name[0]) as Word) }
}

// Read into `buf` from descriptor `fd`: how many trytes, 0 at the end, or a
// failure.
pub fn read(fd: Word, inout buf: [Tryte]) -> Word {
    let most = buf.len();
    // SAFETY: at most that many trytes are written from buf's first.
    unsafe { builtin::sys(SYS_READ, fd, builtin::addr_mut(buf[0]) as Word, most) }
}

pub fn close(fd: Word) {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_CLOSE, fd) };
}

// Make `to` name what descriptor `fd` does.
pub fn copy_to(fd: Word, to: Word) {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_DUP2, fd, to) };
}

// The same, and `fd` names nothing any more. It is never `to`: a new
// descriptor is the lowest free one, and init keeps STDIN free.
pub fn move_to(fd: Word, to: Word) {
    copy_to(fd, to);
    close(fd);
}

// Whether a child inherits descriptor `fd`.
pub fn inherited(fd: Word, yes: bool) {
    let flags = if yes { 0 } else { FD_NOINHERIT };
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_FDFLAGS, fd, flags) };
}

// Whether each child from now on leads a process group of its own, or
// joins init's.
pub fn children_lead(yes: bool) {
    let group = if yes { PGRP_NEW } else { PGRP_SAME };
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_SETPGRP, PGRP_CHILDREN, group, 0) };
}

// End child `pid` and wait for it.
pub fn stop(pid: Word) {
    // SAFETY: names no memory.
    unsafe { builtin::sys(SYS_KILL, pid, FOR_SELF, SIGKILL) };
    wait(pid);
}

// End every process of the group child `pid` leads.
pub fn kill_group(pid: Word) {
    signal(SYS_KILLPG, pid, SIGKILL);
}

// Send signal `sig`, 0 for none, to process (SYS_KILL) or group
// (SYS_KILLPG) `pid`: E_NOPROC when it has ended, or all of it has.
// KILL_ANY, since those whose parent has ended are no descendants of init's
// any more.
fn signal(call: Word, pid: Word, sig: Word) -> Word {
    // SAFETY: names no memory.
    unsafe { builtin::sys(call, pid, KILL_ANY, sig) }
}

// Ask child `pid` and its group to end, which one that catches SIGTERM does
// once it has saved what it holds (sbin/logd), and end what is left after a
// while. Waited for with naps and not receive, which would take the notice
// of another child's end.
pub fn end_program(pid: Word) {
    signal(SYS_KILLPG, pid, SIGTERM);
    signal(SYS_KILL, pid, SIGTERM); // should it have left its group
    for _ in 0..NAPS {
        if signal(SYS_KILLPG, pid, 0) == E_NOPROC && signal(SYS_KILL, pid, 0) == E_NOPROC {
            break;
        }
        // SAFETY: names no memory.
        unsafe { init_nap(NAP) };
    }
    kill_group(pid);
    stop(pid);
}

// Print `s`, a string that ends with 0, on the kernel's log.
pub fn puts(s: [Tryte]) {
    // SAFETY: the kernel reads up to the 0.
    unsafe { builtin::sys(SYS_PUTS, builtin::addr(s[0]) as Word) };
}
