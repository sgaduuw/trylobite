//! svctl: look at the services of /etc/svc.d, as OpenBSD's rcctl does.
//!
//!   svctl ls all|on|off|started|stopped|failed|rogue
//!   svctl check NAME
//!   svctl start|stop|restart|reload NAME
//!   svctl enable|disable NAME
//!   svctl set NAME KEY VALUE
//!   svctl get NAME [KEY]
//!
//! `ls` names the services one to a line, in name order: `all` those of
//! /etc/svc.d and /usr/share/svc, those svcd knows, and the programs of
//! /etc/init (marked `(init)`, since svcd does not run them); `on` those
//! enabled, `off` the rest of the services. `started` is running, `stopped`
//! is stopped or done, `failed` as svcd says (docs/kernel.md, Services),
//! and `rogue` is running or stopping while its file says it is not
//! enabled (or has none). What the process is doing and what the file says
//! are two words of svcd's status, so neither hides the other.
//! `check` exits 0 for a service that is running, else 1, and says which.
//! `start`, `stop`, `restart` and `reload` are for root: svcd answers
//! once the signal is sent, so `stop` and `restart` then ask its status
//! until the service is no longer stopping, and say so, exit 1, if it
//! still is by the time svcd's grace and a little more have passed. A
//! program of /etc/init is init's, not svcd's: refused, as is a name no
//! service can have, before svcd is asked. A start svcd answers with
//! its failure, or because the service is stopping (it will end stopped),
//! is said and exit 1: the call is not what ran.
//!
//! `enable`, `disable`, `set` and `get` are for the files of /etc/svc.d,
//! and root's, which the file system sees to: a service file is mode 640
//! and may hold a secret. svcd never writes one. `enable` takes the
//! service's file from /etc/svc.d, or its shipped copy from
//! /usr/share/svc, without its `svc.disabled` lines; `disable` and `set`
//! put `svc.disabled=1` or KEY=VALUE in the first line of that key, or
//! at the end, and drop later lines of it. A file is written as svcd takes
//! one (root's, in the group of the user it names, mode 640) to a name of
//! its own and renamed into place, so svcd never reads half a file, and
//! one svcd would leave out (no such user, a line it cannot read) is not
//! written. `disable` of a service with only its shipped copy says it is
//! off already and writes nothing. Each then asks svcd to read the files
//! again, which starts and stops nothing: `disable` leaves a running
//! service running, as a rogue.
//! Without svcd the files change all the same and the reread is said and
//! skipped.
//!
//! What runs is svcd's to say, asked over IPC (SVC_STATUS, which anyone
//! may ask), so those lists need svcd: exit 1 without it. What exists is
//! in the files, so `all`, `on` and `off` work without it. In Rust, over
//! trystd's sys.
#![no_std]

use trynum::{DWord, Word};
use trystd::prelude::*;
use trystd::sys::{self, Server, word};
use trystd::thread;
use trystd::users;

trystd::main!(run);

const USAGE: &str = "usage: svctl ls all|on|off|started|stopped|failed|rogue\n       svctl check NAME\n       svctl start|stop|restart|reload NAME\n       svctl enable|disable NAME\n       svctl set NAME KEY VALUE\n       svctl get NAME [KEY]";
const ENABLED: &str = "/etc/svc.d";
const SHIPPED: &str = "/usr/share/svc";
const INIT: &str = "/etc/init";
/// Where a file is written before it is renamed over its service's: a dot
/// name, so `valid_name` keeps it out of svcd's list, then this process's
/// number (`temp_name`), so that two svctl at once, editing different
/// services, never share one. Not the service's own name, which would
/// make a name at the limit too long.
const TEMP: &str = "/.svctl.";
/// Ticks between asks of the status while a service stops.
const POLL: Word = Word::new(500_000);
/// Ticks past svcd's grace for a stop to show before giving up.
const SLACK: DWord = DWord::new(2_000_000);
static SVC: Server = Server::new(b"svc\0", sys::SVC_PROTOCOL);

/// One line of SVC_STATUS: how the service's process is (`state`), and
/// what its file says (`listed`: on, off or gone).
struct Row {
    name: String,
    state: String,
    listed: String,
}

impl Row {
    /// Running or stopping, and not enabled (rcctl's sense).
    fn rogue(&self) -> bool {
        matches!(self.state.as_str(), "running" | "stopping") && self.listed != "on"
    }
}

fn run() -> Word {
    let args: Vec<&str> = env::args().skip(1).collect();
    match args.as_slice() {
        ["ls", which @ ("all" | "on" | "off" | "started" | "stopped" | "failed" | "rogue")] => ls(which),
        ["check", name] => check(name),
        [verb @ ("start" | "stop" | "restart" | "reload"), name] => change(verb, name),
        ["enable", name] => edit(name, true, "svc.disabled", None),
        ["disable", name] => edit(name, false, "svc.disabled", Some("1")),
        ["set", name, key, value] => set(name, key, value),
        ["get", name] => get(name, None),
        ["get", name, key] => get(name, Some(key)),
        _ => {
            Line::new().str(USAGE).eprint();
            Word::new(2)
        }
    }
}

/// `svctl: ` and the rest, on standard error.
fn complain(what: &str) {
    Line::new().str("svctl: ").str(what).eprint();
}

/// What svcd says each service is doing, in its order. The buffer starts
/// at 1,024 trytes and doubles until the reply, the whole text's length,
/// fits: a cut list must not pass for a whole one.
fn status() -> io::Result<Vec<Row>> {
    let mut buf = vec![0u8; 1024];
    let n = loop {
        let args = [sys::len_w(buf.as_mut_ptr() as usize), sys::len_w(buf.len())];
        let n = SVC.call_w(word::SVC_STATUS, &args)?.to_usize().unwrap_or(0);
        if n <= buf.len() {
            break n;
        }
        buf = vec![0u8; buf.len() * 2];
    };
    let text = core::str::from_utf8(&buf[..n]).unwrap_or("");
    let mut rows = Vec::new();
    for line in text.lines() {
        let mut words = line.split(' ');
        if let (Some(name), Some(state), Some(listed)) = (words.next(), words.next(), words.next()) {
            rows.push(Row { name: String::from(name), state: String::from(state), listed: String::from(listed) });
        }
    }
    Ok(rows)
}

/// Say why a call of svcd's failed: it is not there, or its answer.
fn svcd_failed(e: &io::Error) {
    complain(if e.raw_os_error() == Some(sys::E_NOPROC) { "svcd is not running" } else { e.description() });
}

/// The status, or None, with a word said, when svcd is not there to ask.
fn ask() -> Option<Vec<Row>> {
    status().map_err(|e| svcd_failed(&e)).ok()
}

fn check(name: &str) -> Word {
    let Some(rows) = ask() else { return Word::ONE };
    let up = rows.iter().any(|r| r.name == name && r.state == "running");
    let said = Line::new().str(name).str(if up { "(ok)" } else { "(failed)" }).print();
    Word::from(u8::from(!up || said.is_err()))
}

/// Whether `name` can be acted on, else said: a name a service can have
/// (so that none reaches a path outside /etc/svc.d) and, for a verb that
/// changes it, not one of init's programs, which svcd does not run.
fn usable(name: &str, changing: bool) -> bool {
    if !trysvc::valid_name(name.as_bytes()) {
        complain("bad service name");
        return false;
    }
    if changing && init_programs().iter().any(|p| p == name) {
        complain_of(name, "is init's");
        return false;
    }
    true
}

/// start, stop, restart or reload `name`, once it is a name for svcd.
fn change(verb: &str, name: &str) -> Word {
    if !usable(name, true) {
        return Word::ONE;
    }
    let op = match verb {
        "start" => word::SVC_START,
        "stop" => word::SVC_STOP,
        "restart" => word::SVC_RESTART,
        _ => word::SVC_RELOAD,
    };
    if let Err(e) = SVC.call_w(op, &[sys::len_w(name.as_ptr() as usize), sys::len_w(name.len())]) {
        match e.raw_os_error() {
            Some(sys::E_NOENT) => complain_of(name, "is not a service"),
            // Of the calls with a name valid here, only reload's can be E_INVAL.
            Some(sys::E_INVAL) => complain_of(name, "is not running"),
            // A stopping service will end stopped: not started, though not refused.
            Some(sys::E_BUSY) => complain_of(name, "is stopping"),
            // Why svcd's start did not, as its own answer's offset from SVC_NOSTART.
            Some(n) if n <= sys::SVC_NOSTART => {
                let mut line = Line::new();
                line.str("svctl: ").str(name).str(" did not start: ").str(io::Error::from_raw_w(Word::new(n.into()) - word::SVC_NOSTART).description());
                line.eprint();
            }
            _ => svcd_failed(&e),
        }
        return Word::ONE;
    }
    if verb == "stop" || verb == "restart" {
        return settle(name, verb == "restart");
    }
    Word::ZERO
}

/// Ask until `name` is no longer stopping: for a stop whatever it is,
/// for a restart running again. Said and 1 if it is stopping still when
/// svcd's grace and SLACK have gone by, or if it did not come back.
fn settle(name: &str, running: bool) -> Word {
    let until = sys::ticks_w() + trysvc::GRACE + SLACK;
    loop {
        let Some(rows) = ask() else { return Word::ONE };
        let state = rows.iter().find(|r| r.name == name).map(|r| r.state.as_str());
        if state != Some("stopping") {
            if running && state != Some("running") {
                complain_of(name, "did not start again");
                return Word::ONE;
            }
            return Word::ZERO;
        }
        if sys::ticks_w() >= until {
            complain_of(name, "did not stop");
            return Word::ONE;
        }
        thread::sleep_ticks_w(POLL);
    }
}

/// The words joined, for a path or a message: no core::fmt.
fn join(parts: &[&str]) -> String {
    let mut s = String::new();
    for p in parts {
        s.push_str(p);
    }
    s
}

/// `svctl: PATH: why`.
fn complain_path(path: &str, e: &io::Error) {
    complain(&join(&[path, ": ", e.description()]));
}

/// A key `set` and `get` take: one a line reads back as that key. Not empty,
/// no `=` (the key would end early) or newline, and no leading `#`, which
/// would make the line a comment.
fn key_ok(key: &str) -> bool {
    !key.is_empty() && !key.starts_with('#') && !key.contains(['=', '\n'])
}

/// Change the file of service `name` in /etc/svc.d: `key` set to `value`,
/// or dropped if there is none, where `share` lets the shipped copy stand
/// in for a missing file; then read it again (the verbs `enable`,
/// `disable` and `set`). One function for the three, not a closure each,
/// which would be built three times over.
fn edit(name: &str, share: bool, key: &str, value: Option<&str>) -> Word {
    if !usable(name, true) {
        return Word::ONE;
    }
    let path = join(&[ENABLED, "/", name]);
    let mut at = path.clone();
    let mut read = fs::read_to_string(&path);
    if share && read.as_ref().is_err_and(|e| e.raw_os_error() == Some(sys::E_NOENT)) {
        at = join(&[SHIPPED, "/", name]);
        read = fs::read_to_string(&at);
    }
    let text = match read {
        Ok(text) => match value {
            Some(v) => trysvc::set(&text, key, v),
            None => trysvc::unset(&text, key),
        },
        // A service that is only shipped has no file to say it is disabled:
        // it is off already (what `disable` and `set svc.disabled 1` ask),
        // and a file made just to say so would be one for svcd to read,
        // which `enable` is for. Checked here, where the file is missing, so
        // the usual path pays for no more calls than it did.
        Err(e)
            if e.raw_os_error() == Some(sys::E_NOENT)
                && value == Some("1")
                && key == "svc.disabled"
                && matches!(fs::exists(join(&[SHIPPED, "/", name])), Ok(true)) =>
        {
            return Word::from(u8::from(Line::new().str(name).str(" is already off").print().is_err()));
        }
        Err(e) if e.raw_os_error() == Some(sys::E_NOENT) => {
            complain(&join(&["no service ", name]));
            return Word::ONE;
        }
        Err(e) => {
            complain_path(&at, &e);
            return Word::ONE;
        }
    };
    if write_service(name, &path, &text) { reread() } else { Word::ONE }
}

/// The file this run writes before it renames it: TEMP and this process's
/// number, in decimal.
fn temp_name() -> String {
    let mut name = join(&[ENABLED, TEMP]);
    let mut line = Line::new();
    line.emit(process::id_w());
    name.push_str(core::str::from_utf8(line.as_bytes()).unwrap_or(""));
    name
}

/// Put `text` in `path`, service `name`'s file, as svcd takes a file, or
/// say why not. Written to a name of this run's own and renamed over, so
/// that svcd never reads half a file; made 600 first, so that what may be a
/// secret is never readable by the others, whatever the umask. The name is
/// created new: a file already there is another run's (or one left by an
/// earlier run that was killed, which the admin removes), so this run
/// fails on it rather than take it, and removes the file only if it made it.
fn write_service(name: &str, path: &str, text: &str) -> bool {
    let file = match trysvc::parse(text) {
        Ok(file) => file,
        Err(why) => {
            complain(&join(&[name, ": ", why]));
            return false;
        }
    };
    let user = file.user.map(String::from).unwrap_or_else(|| join(&["_", name]));
    let Some(user_ids) = users::user_by_name(&user) else {
        complain(&join(&["no such user ", &user]));
        return false;
    };
    let tmp = temp_name();
    let mut out = match fs::OpenOptions::new().write(true).create_new(true).mode_w(Word::new(0o600)).open(&tmp) {
        Ok(out) => out,
        Err(e) => {
            complain_path(&tmp, &e);
            return false;
        }
    };
    let written = out
        .write_all(text.as_bytes())
        .map(|()| drop(out))
        .and_then(|()| fs::chown_w(&tmp, Some(users::ROOT_W), Some(user_ids.gid)))
        .and_then(|()| fs::set_permissions(&tmp, fs::Permissions::from_mode_w(Word::new(0o640))))
        .and_then(|()| fs::rename(&tmp, path));
    if let Err(e) = written {
        let _ = fs::remove_file(&tmp);
        complain_path(&tmp, &e);
        return false;
    }
    true
}

/// Ask svcd to read /etc/svc.d again. If it is not there to ask, the
/// files are written all the same, and that is said.
fn reread() -> Word {
    match SVC.call_w(word::SVC_REREAD, &[Word::ZERO, Word::ZERO]) {
        Ok(_) => Word::ZERO,
        Err(e) if e.raw_os_error() == Some(sys::E_NOPROC) => {
            complain("svcd is not running, so nothing was read again");
            Word::ZERO
        }
        Err(e) => {
            svcd_failed(&e);
            Word::ONE
        }
    }
}

fn set(name: &str, key: &str, value: &str) -> Word {
    if !key_ok(key) {
        complain("bad key");
        return Word::ONE;
    }
    if value.contains('\n') {
        complain("bad value");
        return Word::ONE;
    }
    edit(name, false, key, Some(value))
}

/// Print the file of service `name`, or the value of `key` in it.
fn get(name: &str, key: Option<&str>) -> Word {
    if !usable(name, false) {
        return Word::ONE;
    }
    if key.is_some_and(|k| !key_ok(k)) {
        complain("bad key");
        return Word::ONE;
    }
    let path = join(&[ENABLED, "/", name]);
    let text = match fs::read_to_string(&path) {
        Ok(text) => text,
        Err(e) if e.raw_os_error() == Some(sys::E_NOENT) => {
            complain(&join(&["no service ", name]));
            return Word::ONE;
        }
        Err(e) => {
            complain_path(&path, &e);
            return Word::ONE;
        }
    };
    let out = match key {
        None => text.as_str(),
        Some(k) => match trysvc::value(&text, k) {
            Some(v) => v,
            None => {
                complain(&join(&[name, " has no ", k]));
                return Word::ONE;
            }
        },
    };
    let mut stdout = io::stdout();
    let said = stdout.write_all(out.as_bytes()).and_then(|()| match key {
        Some(_) => stdout.write_all(b"\n"),
        None => Ok(()),
    });
    Word::from(u8::from(said.and_then(|()| stdout.flush()).is_err()))
}

/// `svctl: NAME did not stop`, and so on.
fn complain_of(name: &str, what: &str) {
    let mut line = Line::new();
    line.str("svctl: ").str(name).byte(b' ').str(what);
    line.eprint();
}

fn ls(which: &str) -> Word {
    // The files alone say what exists, so these go on without svcd.
    if matches!(which, "all" | "on" | "off") {
        // Without svcd, the files alone; any other failure is no reason to
        // fall back to files a caller may not read.
        let rows = match status() {
            Ok(rows) => Some(rows),
            Err(e) if e.raw_os_error() == Some(sys::E_NOPROC) => None,
            Err(e) => {
                complain(e.description());
                return Word::ONE;
            }
        };
        let mut names: Vec<(String, bool)> = Vec::new();
        for dir in [ENABLED, SHIPPED] {
            for n in file_names(dir) {
                add(&mut names, n, false);
            }
        }
        for r in rows.iter().flatten() {
            add(&mut names, r.name.clone(), false);
        }
        if which == "all" {
            for n in init_programs() {
                add(&mut names, n, true);
            }
        }
        let mut failed = false;
        for (name, init) in &names {
            let want = if which == "all" {
                true
            } else if *init {
                false
            } else {
                match enabled(name, rows.as_deref()) {
                    Ok(on) => on == (which == "on"),
                    Err(e) => {
                        // Neither on nor off: not known, and said.
                        let mut line = Line::new();
                        line.str("svctl: cannot read ").str(ENABLED).byte(b'/').str(name).str(": ").str(e.description());
                        line.eprint();
                        failed = true;
                        false
                    }
                }
            };
            if want {
                let mut line = Line::new();
                line.str(name);
                if *init {
                    line.str(" (init)");
                }
                failed |= line.print().is_err();
            }
        }
        return Word::from(u8::from(failed));
    }
    let Some(rows) = ask() else { return Word::ONE };
    let mut names: Vec<(String, bool)> = Vec::new();
    for r in &rows {
        let is = match which {
            "started" => r.state == "running",
            "stopped" => matches!(r.state.as_str(), "stopped" | "done"),
            "rogue" => r.rogue(),
            _ => r.state == which,
        };
        if is {
            add(&mut names, r.name.clone(), false);
        }
    }
    let mut failed = false;
    for (name, _) in &names {
        failed |= Line::new().str(name).print().is_err();
    }
    Word::from(u8::from(failed))
}

/// Put `name` into `names` in order, once: a file in /etc/svc.d and its
/// shipped copy are one service, but a program of init's is another
/// entry. Insertion rather than a sort, which would cost the program
/// some 6,000 trytes of the library's, as it does svcd (CONTEXT.md).
fn add(names: &mut Vec<(String, bool)>, name: String, init: bool) {
    let at = names.iter().position(|(n, i)| (n, i) >= (&name, &init)).unwrap_or(names.len());
    if names.get(at).is_none_or(|(n, i)| (n, i) != (&name, &init)) {
        names.insert(at, (name, init));
    }
}

/// The names of the files of `dir` that can name a service.
fn file_names(dir: &str) -> Vec<String> {
    let Ok(entries) = fs::read_dir(dir) else { return Vec::new() };
    entries
        .flatten()
        .filter(|e| trysvc::valid_name(e.file_name().as_bytes()))
        .map(|e| String::from(e.file_name()))
        .collect()
}

/// Whether service `name` is enabled: as svcd says if it answered (its
/// word is what the files said when it last read them, so a rogue whose
/// file is gone is off, and so is a file it left out as unusable, which
/// the file alone would call on: it will not start it); else, with no
/// svcd, its file in /etc/svc.d reads and does not say `svc.disabled=1`.
/// No such file is off; a file that cannot be read is not known, which is
/// not off (a user without svcd would be told every enabled service is
/// disabled).
fn enabled(name: &str, rows: Option<&[Row]>) -> io::Result<bool> {
    if let Some(rows) = rows {
        return Ok(rows.iter().any(|r| r.name == name && r.listed == "on"));
    }
    let mut path = String::from(ENABLED);
    path.push('/');
    path.push_str(name);
    match fs::read_to_string(&path) {
        Ok(text) => Ok(trysvc::parse(&text).is_ok_and(|f| !f.disabled)),
        Err(e) if e.raw_os_error() == Some(sys::E_NOENT) => Ok(false),
        Err(e) => Err(e),
    }
}

/// The programs /etc/init starts itself, named by their files: a line
/// that starts with `/`, its first word, after the last `/`.
fn init_programs() -> Vec<String> {
    let Ok(text) = fs::read_to_string(INIT) else { return Vec::new() };
    text.lines()
        .filter(|l| l.starts_with('/'))
        .filter_map(|l| l.split(' ').next())
        .filter_map(|p| p.rsplit('/').next())
        .map(String::from)
        .collect()
}
