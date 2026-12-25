// The services there are: what svcd keeps of each, and reading /etc/svc.d,
// at the start and again.
//
// A file must be root's, in the service user's group, and neither writable
// by that group nor open to others, since it says what root starts: one that
// is not, or that names no user there is, is said and left out.

use layout::ROOT_UID;
use log;
use trystd::error;
use trystd::fs;
use trystd::fs::Dir;
use trystd::io;
use trystd::log::Rules;
use trystd::process::End;
use trystd::service;
use trystd::text;
use trystd::users;
use trystd::users::Table;

fn path_of(name: [Tryte]) -> String { format("/etc/svc.d/{}", name) }

// How a service's process is: the first word of its status, which svctl
// reads back. One that is Stopping was told to end and has not yet; one that
// is Stopped has, and is not started again.
#[derive(Copy, Clone, Eq)]
pub enum State { Disabled, Waiting, Running, Stopping, Stopped, Done, Failed }

impl Show for State {
    fn show[W: Writer](self, inout w: W) {
        match self {
            State::Disabled => w.write("disabled"),
            State::Waiting => w.write("waiting"),
            State::Running => w.write("running"),
            State::Stopping => w.write("stopping"),
            State::Stopped => w.write("stopped"),
            State::Done => w.write("done"),
            State::Failed => w.write("failed"),
        }
    }
}

// What /etc/svc.d says of a service now, the second word: Off for a file with
// svc.disabled=1, and Gone for no file (any more). One of those is dropped
// when it ends, unless a restart is pending.
#[derive(Copy, Clone, Eq)]
pub enum Listed { On, Off, Gone }

impl Show for Listed {
    fn show[W: Writer](self, inout w: W) {
        match self {
            Listed::On => w.write("on"),
            Listed::Off => w.write("off"),
            Listed::Gone => w.write("gone"),
        }
    }
}

pub struct Service {
    pub name: String,
    // What its file says, which `service::check` has passed, and its user's
    // home.
    pub text: Vec[Tryte],
    pub home: Vec[Tryte],
    pub uid: Word,
    pub gid: Word,
    pub groups: Vec[Word],
    pub log: Option[Rules], // None to write to the console
    pub state: State,
    pub listed: Listed,
    pub child: Option[Word], // its process
    pub restarts: Word, // starts again since the first, or since one by hand
    pub last: Option[End],
    // While Stopping, when to send SIGKILL, in time::ticks: None once it has
    // been sent, so that the alarm is never set for it twice.
    pub deadline: Option[DWord],
    pub again: bool, // while Stopping, that it is to start when it has ended
}

// Every service of /etc/svc.d that is good, by name.
pub fn load() -> Vec[Service] {
    let mut names: Vec[String] = Vec::new();
    if let Ok(dir) = Dir::open("/etc/svc.d") {
        let mut dir = dir;
        let mut name = String::new();
        while dir.next(inout name).unwrap_or(false) {
            if service::valid_name(name[..]) {
                names.push(String::of(name[..]));
            } else {
                bad(name[..], "not a name for a service, left out");
            }
        }
    }
    names[..].sort_by(fn(a, b) compare_text(a[..], b[..]));
    // Once for all of them, as a file read costs far more than a look at it.
    let known = users::users();
    let groups = users::groups();
    let mut all: Vec[Service] = Vec::new();
    for name in names[..] {
        if let Some(s) = service(name[..], known, groups) {
            all.push(s);
        }
    }
    all
}

// Say what is wrong with the file `name`.
fn bad(name: [Tryte], why: [Tryte]) {
    io::eprint(format("svcd: {}: {}", path_of(name), why)[..]);
}

// The service of file `name`, or None, said, if it is no good: its user from
// `known`, /etc/passwd, and the groups that list it from `groups`.
fn service(name: [Tryte], known: Table, groups: Table) -> Option[Service] {
    let path = path_of(name);
    let meta = match fs::stat(path[..]) {
        Ok(m) => m,
        Err(e) => return failed(name, e),
    };
    if !meta.is_file() {
        bad(name, "not a file");
        return None;
    }
    // Its owner and mode first, before anything of it is read or said, and
    // its group once its user is known: 0o027 is the group's write, and all
    // that others may do.
    if meta.uid != ROOT_UID || meta.mode / 16 % 2 != 0 || meta.mode % 8 != 0 {
        return unsafe_file(name);
    }
    let text = match fs::read(path[..]) {
        Ok(text) => service::said(text[..]),
        Err(e) => return failed(name, e),
    };
    if let Err(why) = service::check(text[..]) {
        bad(name, format("{}", why)[..]);
        return None;
    }
    let user = service::user(text[..], name);
    let row = match known.named(user[..]) {
        Some(row) => row,
        None => {
            bad(name, "no such user");
            return None;
        }
    };
    let gid = known.number(row, users::USER_GID);
    if meta.gid != gid {
        return unsafe_file(name);
    }
    let mut at = 0;
    while let Some(p) = service::next(text[..], inout at) {
        let key = p.key.of(text[..]);
        if !service::is_own(key) && !service::is_known(key) {
            bad(name, format("{}: not svcd's, left out", key)[..]);
        }
    }
    let log = log::rules(name, text[..], fn(why) bad(name, why));
    let off = service::is_set(text[..], "svc.disabled");
    Some(Service {
        name: String::of(name),
        home: Vec::of(known.field(row, users::HOME)),
        uid: known.number(row, users::ID),
        gid: gid,
        groups: groups.groups_of(user[..], gid),
        log: log,
        state: if off { State::Disabled } else { State::Waiting },
        listed: if off { Listed::Off } else { Listed::On },
        child: None,
        restarts: 0,
        last: None,
        deadline: None,
        again: false,
        text: text,
    })
}

fn failed(name: [Tryte], code: Word) -> Option[Service] {
    error::complain("svcd", path_of(name)[..], code);
    None
}

// Why a file is left out that someone else could have written, or that
// others could read.
fn unsafe_file(name: [Tryte]) -> Option[Service] {
    bad(name, "not root's, in the service user's group, with mode 640 or less");
    None
}

// The services to start, in order: each after those its svc.after names, else
// by name. One in a cycle is said and has failed; a name with no service, or
// a disabled one, orders nothing.
pub fn order(inout all: [Service]) -> Vec[Word] {
    // Which each is to start after, found once: a name costs a look at all.
    let mut after: Vec[Vec[Word]] = Vec::new();
    for s in all {
        after.push(those_before(all, s));
    }
    let mut done: Vec[Word] = Vec::new();
    while let Some(i) = next(all, after[..], done[..]) {
        done.push(i);
    }
    for i in all.indices() {
        if left(all, done[..], i) {
            io::eprint(format("svcd: {}: svc.after makes a cycle, not started", all[i].name)[..]);
            all[i].state = State::Failed;
        }
    }
    done
}

// The first that waits for none.
fn next(all: [Service], after: [Vec[Word]], done: [Word]) -> Option[Word] {
    for i in all.indices() {
        if left(all, done, i) && !after[i][..].any(fn(k) left(all, done, k)) {
            return Some(i);
        }
    }
    None
}

// Whether service `i` is to start and is not in `done` yet.
fn left(all: [Service], done: [Word], i: Word) -> bool {
    all[i].state == State::Waiting && !done.any(fn(d) d == i)
}

// The services that the svc.after of `s` names.
fn those_before(all: [Service], s: Service) -> Vec[Word] {
    let mut before: Vec[Word] = Vec::new();
    if let Some(v) = service::value(s.text[..], "svc.after") {
        let names = v.of(s.text[..]);
        let mut at = 0;
        while let Some(w) = text::next_word(names, inout at) {
            if let Some(k) = all.position(fn(o) o.name[..].same(w.of(names))) {
                before.push(k);
            }
        }
    }
    before
}

// Read /etc/svc.d again (SVC_REREAD). A service of the same name that is
// running or stopping keeps its process, state, starts again, last end and
// deadline, so a reread changes nothing about a stop in progress; it takes
// the new settings and what its file says (`listed`) for its next start. Any
// other keeps its state (done, failed, stopped) but for one never started
// since the files were read, which is waiting or disabled as its file now
// says: never started here, only by SVC_START or at the next boot. A service
// with no file now is dropped, unless it is running: kept, as a rogue, until
// it ends.
pub fn reread(inout all: Vec[Service]) {
    let mut old = replace(inout all, load());
    for inout n in all[..] {
        if let Some(k) = old[..].position(fn(o) o.name[..].same(n.name[..])) {
            let o = old.remove(k);
            if o.state != State::Waiting && o.state != State::Disabled {
                n.state = o.state;
            }
            n.child = o.child;
            n.restarts = o.restarts;
            n.last = o.last;
            n.deadline = o.deadline;
            n.again = o.again;
        }
    }
    while let Some(o) = old.pop() {
        if o.child.is_some() {
            let mut o = o;
            o.listed = Listed::Gone;
            all.push(o);
        }
    }
    all[..].sort_by(fn(a, b) compare_text(a.name[..], b.name[..]));
}
