// `svctl enable`, `disable`, `set` and `get`: the files of /etc/svc.d, which
// are root's, as the file system sees to: a service file is mode 640 and may
// hold a secret. svcd never writes one.
//
// `enable` takes the service's file from /etc/svc.d, or its shipped copy from
// /usr/share/svc, without its svc.disabled lines; `disable` and `set` put
// svc.disabled=1 or KEY=VALUE in the first line of that key, or at the end,
// and drop later lines of it. Each then asks svcd to read the files again,
// which starts and stops nothing: `disable` leaves a running service running,
// as a rogue. Without svcd the files change all the same, and that nothing
// was read again is said.

use complain;
use layout::E_EXIST;
use layout::E_NOENT;
use layout::E_NOPROC;
use layout::ROOT_UID;
use svcd_failed;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::io::Out;
use trystd::ipc;
use trystd::process;
use trystd::service;
use trystd::users;
use usable;

fn path_of(name: [Tryte]) -> String { format("/etc/svc.d/{}", name) }
fn shipped(name: [Tryte]) -> String { format("/usr/share/svc/{}", name) }

pub fn enable(name: [Tryte]) -> Word {
    if !usable(name, true) {
        return 1;
    }
    let mut path = path_of(name);
    let mut text = fs::read(path[..]);
    if is_missing(text) {
        path = shipped(name);
        text = fs::read(path[..]);
    }
    match text {
        Ok(text) => put(name, service::change(text[..], "svc.disabled", "", false)[..]),
        Err(e) => unread(name, path[..], e),
    }
}

pub fn disable(name: [Tryte]) -> Word { edit(name, "svc.disabled", "1") }

pub fn set(name: [Tryte], key: [Tryte], to: [Tryte]) -> Word {
    if !key_ok(key) {
        return complain("bad key");
    }
    if to.any(fn(t) t == '\n') {
        return complain("bad value");
    }
    edit(name, key, to)
}

// Print the file of service `name` or, with `one`, the value of `key` in it.
pub fn get(name: [Tryte], key: [Tryte], one: bool) -> Word {
    if !usable(name, false) {
        return 1;
    }
    if one && !key_ok(key) {
        return complain("bad key");
    }
    let path = path_of(name);
    let text = match fs::read(path[..]) {
        Ok(text) => text,
        Err(e) => return unread(name, path[..], e),
    };
    let mut out = Out::to(io::STDOUT);
    if one {
        match service::value(text[..], key) {
            Some(v) => write(inout out, "{}\n", v.of(text[..])),
            None => return complain(format("{} has no {}", name, key)[..]),
        }
    } else {
        out.str(text[..]);
    }
    if out.flush().is_ok() { 0 } else { 1 }
}

// A key `set` and `get` take: one a line reads back as that key. Not empty,
// no `=` (the key would end early) or newline, and no leading `#`, which
// would make the line a comment.
fn key_ok(key: [Tryte]) -> bool {
    key.len() > 0 && key[0] != '#' && !key.any(fn(t) t == '=' || t == '\n')
}

fn edit(name: [Tryte], key: [Tryte], to: [Tryte]) -> Word {
    if !usable(name, true) {
        return 1;
    }
    let path = path_of(name);
    let text = match fs::read(path[..]) {
        Ok(text) => text,
        Err(e) => {
            // A service that is only shipped has no file to say it is
            // disabled: it is off already, and a file made just to say so
            // would be one for svcd to read, which `enable` is for.
            let off = key.same("svc.disabled") && to.same("1");
            if e == E_NOENT && off && fs::stat(shipped(name)[..]).is_ok() {
                let mut out = Out::to(io::STDOUT);
                write(inout out, "{} is already off", name);
                return if out.line().is_ok() { 0 } else { 1 };
            }
            return unread(name, path[..], e);
        }
    };
    put(name, service::change(text[..], key, to, true)[..])
}

fn is_missing(got: Result[Vec[Tryte], Word]) -> bool {
    match got {
        Err(E_NOENT) => true,
        _ => false,
    }
}

fn unread(name: [Tryte], path: [Tryte], code: Word) -> Word {
    if code == E_NOENT { complain(format("no service {}", name)[..]) } else { failed(path, code) }
}

fn failed(path: [Tryte], code: Word) -> Word {
    error::complain("svctl", path, code);
    1
}

// Make `text` the file of service `name`, as svcd takes a file, and have it
// read them again; or say why not: one svcd would leave out is not written.
fn put(name: [Tryte], text: [Tryte]) -> Word {
    if let Err(why) = service::check(text) {
        return complain(format("{}: {}", name, why)[..]);
    }
    let user = service::user(text, name);
    let known = users::users();
    let gid = match known.named(user[..]) {
        Some(row) => known.number(row, users::USER_GID),
        None => return complain(format("no such user {}", user[..])[..]),
    };
    // A dot name, so valid_name keeps it out of svcd's list, then this
    // process's number, so that two svctl at once, editing different
    // services, never share one. Not the service's own name, which would make
    // a name at the limit too long. A file already there is another run's (or
    // one left by an earlier run that was killed, which the admin removes),
    // so this run fails on it rather than take it. The file server has no
    // open for a new file only, so look first.
    let new = format("/etc/svc.d/.svctl.{}", process::id());
    if fs::stat(new[..]).is_ok() {
        return failed(new[..], E_EXIST);
    }
    if let Err(e) = write_as(new[..], text, gid, path_of(name)[..]) {
        let _ = fs::remove(new[..]);
        return failed(new[..], e);
    }
    match ipc::svc_reread() {
        Ok(_) => 0,
        Err(E_NOPROC) => {
            complain("svcd is not running, so nothing was read again");
            0
        }
        Err(e) => svcd_failed(e),
    }
}

// Write `text` to `new` and rename it to `path`, so that svcd never reads
// half a file; made 0600 first, so that what may be a secret is never
// readable by the others, whatever the umask.
fn write_as(new: [Tryte], text: [Tryte], gid: Word, path: [Tryte]) -> Result[(), Word] {
    let file = fs::create_as(new, 384)?;
    io::write_all(file.fd(), text)?;
    drop(file);
    fs::chown(new, ROOT_UID, gid)?;
    fs::chmod(new, 416)?; // 0o640
    fs::rename(new, path)
}
