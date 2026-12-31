// Becoming a user and running their shell, as login, su and sshd do.

use env::Environ;
use fs;
use io;
use io::Out;
use layout::SYS_SETGID;
use layout::SYS_SETUID;
use process;
use process::End;
use sys::tst_sys;
use users;
use users::Row;
use users::Table;

// Become the user of line `user` of `known` for good, which only root may,
// and run their shell with `args` (each ended by a 0) after its name: in
// their home if `home`, else where this program is. What it exits with, or
// 1 if a signal or a fault ended it, or if it could not be done, which is
// said for the program `me`.
pub fn shell(me: [Tryte], known: Table, user: Row, args: [Tryte], home: bool) -> Word {
    let name = known.field(user, users::NAME);
    if become(known, user).is_err() {
        return cannot(me, "become", name);
    }
    let dir = or(known.field(user, users::HOME), "/");
    if home && fs::change_dir(dir[..]).is_err() {
        let _ = fs::change_dir("/");
    }
    let shell = or(known.field(user, users::SHELL), "/bin/sh");
    match start(Environ::new(), name, dir[..], shell[..], args).and_then(fn(pid) process::wait(pid, false)) {
        Ok(End::Exited(code)) => code,
        Ok(_) => 1,
        Err(_) => cannot(me, "start", shell[..]),
    }
}

// Start `shell` with `args` (each ended by a 0) after its name and, in
// `environ`, what user `name` at `home` has there: its process number.
pub fn start(
    sink environ: Environ,
    name: [Tryte],
    home: [Tryte],
    shell: [Tryte],
    args: [Tryte],
) -> Result[Word, Word] {
    let mut environ = environ;
    environ.set("USER", name)?;
    environ.set("LOGNAME", name)?;
    environ.set("HOME", home)?;
    environ.set("SHELL", shell)?;
    let mut block = Vec::of(shell);
    block.push(0);
    block.append(args);
    process::start(block[..])
}

// Become that user for good. All three of the user's ids and of the group's, as a child gets the saved
// ones too, and the groups that list the user. The user id last, as it is
// root that may do this.
pub fn become(known: Table, user: Row) -> Result[(), Word] {
    let uid = known.number(user, users::ID);
    let gid = known.number(user, users::USER_GID);
    users::set_groups(users::groups().groups_of(known.field(user, users::NAME), gid)[..])?;
    // SAFETY: neither call names memory.
    call(unsafe { tst_sys(SYS_SETGID, gid, gid, gid, 0, 0) })?;
    // SAFETY: as above.
    call(unsafe { tst_sys(SYS_SETUID, uid, uid, uid, 0, 0) })
}

fn call(got: Word) -> Result[(), Word] {
    if got < 0 { Err(got) } else { Ok(()) }
}

// `s`, or `other` where a line of the user's has nothing.
pub fn or(s: [Tryte], other: [Tryte]) -> Vec[Tryte] {
    Vec::of(if s.len() == 0 { other } else { s })
}

fn cannot(me: [Tryte], what: [Tryte], name: [Tryte]) -> Word {
    let mut o = Out::to(io::STDERR);
    write(inout o, "{}: cannot {} {}", me, what, name);
    let _ = o.line();
    1
}
