// `svctl ls`: the services, one to a line, in name order: `all` those of
// /etc/svc.d and /usr/share/svc, those svcd knows, and the programs of
// /etc/init (marked `(init)`, since svcd does not run them); `on` those
// enabled, `off` the rest of the services. `started` is running, `stopped`
// is stopped or done, `failed` as svcd says (docs/kernel.md, Services), and
// `rogue` is running or stopping while its file says it is not enabled (or
// has none).
//
// What runs needs svcd: exit 1 without it. What exists is in the files, so
// `all`, `on` and `off` work without it.

use complain;
use layout::E_NOENT;
use layout::E_NOPROC;
use status::Row;
use status::Status;
use svcd_failed;
use trystd::error;
use trystd::fs;
use trystd::fs::Dir;
use trystd::io;
use trystd::io::Out;
use trystd::service;
use trystd::text;

// A service, or a program of init's, which is another entry even with the
// same name.
struct Entry { name: Vec[Tryte], init: bool }

// List those `which` names: the exit code, or None for no such list.
pub fn list(which: [Tryte]) -> Option[Word] {
    if which.same("all") || which.same("on") || which.same("off") {
        return Some(existing(which));
    }
    let known = which.same("started")
        || which.same("stopped")
        || which.same("failed")
        || which.same("rogue");
    if !known {
        return None;
    }
    let status = match Status::ask() {
        Ok(status) => status,
        Err(e) => return Some(svcd_failed(e)),
    };
    let mut out = Out::to(io::STDOUT);
    let mut at = 0;
    // In name order, as svcd keeps them.
    while let Some(row) = status.next(inout at) {
        if is_in(status, row, which) {
            write(inout out, "{}\n", status.of(row.name));
        }
    }
    Some(if out.flush().is_ok() { 0 } else { 1 })
}

fn is_in(status: Status, row: Row, which: [Tryte]) -> bool {
    let state = status.of(row.state);
    if which.same("started") {
        return state.same("running");
    }
    if which.same("stopped") {
        return state.same("stopped") || state.same("done");
    }
    if which.same("failed") {
        return state.same("failed");
    }
    // A rogue.
    (state.same("running") || state.same("stopping")) && !status.of(row.listed).same("on")
}

// all, on and off: what the files say exists, and svcd if it is there. Any
// other failure of its is no reason to fall back to files a caller may not
// read.
fn existing(which: [Tryte]) -> Word {
    let status = match Status::ask() {
        Ok(status) => Some(status),
        Err(E_NOPROC) => None,
        Err(e) => return svcd_failed(e),
    };
    let mut names: Vec[Entry] = Vec::new();
    add_files("/etc/svc.d", inout names);
    add_files("/usr/share/svc", inout names);
    add_known(status, inout names);
    if which.same("all") {
        for name in init_programs()[..] {
            names.push(Entry { name: Vec::of(name[..]), init: true });
        }
    }
    // Those of one name keep their order: init's program after the service.
    names[..].sort_by(fn(a, b) compare_text(a.name[..], b.name[..]));
    let mut out = Out::to(io::STDOUT);
    let mut code = 0;
    for i in names[..].indices() {
        let name = names[i].name[..];
        let init = names[i].init;
        // A file in /etc/svc.d and its shipped copy are one service.
        if i > 0 && names[i - 1].init == init && names[i - 1].name[..].same(name) {
            continue;
        }
        let wanted = which.same("all") || match enabled(name, status) {
            Ok(on) => on == which.same("on"),
            Err(e) => {
                // Neither on nor off: not known, and said, after the names so far.
                let _ = out.flush();
                error::complain("svctl", format("cannot read /etc/svc.d/{}", name)[..], e);
                code = 1;
                false
            }
        };
        if wanted {
            write(inout out, "{}{}\n", name, if init { " (init)" } else { "" });
        }
    }
    if out.flush().is_ok() { code } else { 1 }
}

// The files of `dir` that can name a service: none if it cannot be read.
fn add_files(dir: [Tryte], inout names: Vec[Entry]) {
    if let Ok(dir) = Dir::open(dir) {
        let mut dir = dir;
        let mut name = String::new();
        while dir.next(inout name).unwrap_or(false) {
            if service::valid_name(name[..]) {
                names.push(Entry { name: Vec::of(name[..]), init: false });
            }
        }
    }
}

// Those svcd knows, if it answered.
fn add_known(status: Option[Status], inout names: Vec[Entry]) {
    if let Some(s) = status {
        let mut at = 0;
        while let Some(row) = s.next(inout at) {
            names.push(Entry { name: Vec::of(s.of(row.name)), init: false });
        }
    }
}

// Whether service `name` is enabled: as svcd says if it answered (its word is
// what the files said when it last read them, so a rogue whose file is gone
// is off, and so is a file it left out as unusable, which the file alone
// would call on: it will not start it); else, with no svcd, its file in
// /etc/svc.d reads and does not say svc.disabled=1. No such file is off; a
// file that cannot be read is not known, which is not off (a user without
// svcd would be told every enabled service is disabled).
fn enabled(name: [Tryte], status: Option[Status]) -> Result[bool, Word] {
    if let Some(s) = status {
        return Ok(s.is_on(name));
    }
    match fs::read(format("/etc/svc.d/{}", name)[..]) {
        Ok(text) => {
            Ok(service::check(text[..]).is_ok() && !service::is_set(text[..], "svc.disabled"))
        }
        Err(E_NOENT) => Ok(false),
        Err(e) => Err(e),
    }
}

// The programs /etc/init starts itself, named by their files: a line that
// starts with `/`, its first word, after the last `/`.
pub fn init_programs() -> Vec[Vec[Tryte]] {
    let mut names: Vec[Vec[Tryte]] = Vec::new();
    let text = fs::read("/etc/init").unwrap_or_else(fn(_) Vec::new());
    let mut at = 0;
    while let Some(line) = text::next_line(text[..], inout at) {
        let line = line.of(text[..]);
        if line.len() > 0 && line[0] == '/' {
            let path = line[..line.position(fn(t) t == ' ').unwrap_or(line.len())];
            let slash = path.rposition(fn(t) t == '/').unwrap_or(0);
            names.push(Vec::of(path[slash + 1..]));
        }
    }
    names
}
