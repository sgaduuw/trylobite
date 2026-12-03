//! svctl: look at the services of /etc/svc.d, as OpenBSD's rcctl does.
//!
//!   svctl ls all|on|off|started|stopped|failed|rogue
//!   svctl check NAME
//!   svctl start|stop|restart|reload NAME
//!
//! `ls` names the services one to a line, in name order: `all` those of
//! /etc/svc.d and /usr/share/svc, those svcd knows, and the programs of
//! /etc/init (marked `(init)`, since svcd does not run them); `on` those
//! enabled, `off` the rest of the services. `started` is running, `stopped`
//! done, `failed` and `rogue` as svcd says (docs/kernel.md, Services).
//! `check` exits 0 for a service that is running, else 1, and says which.
//! `start`, `stop`, `restart` and `reload` are for root: svcd answers
//! once the signal is sent, so `stop` and `restart` then ask its status
//! until the service is no longer stopping, and say so, exit 1, if it
//! still is by the time svcd's grace and a little more have passed. A
//! program of /etc/init is init's, not svcd's: refused, as is a name no
//! service can have, before svcd is asked.
//!
//! What runs is svcd's to say, asked over IPC (SVC_STATUS, which anyone
//! may ask), so those lists need svcd: exit 1 without it. What exists is
//! in the files, so `all`, `on` and `off` work without it. In Rust, over
//! trystd's sys.
#![no_std]

use trystd::prelude::*;
use trystd::sys::{self, Server};
use trystd::thread;

trystd::main!(run);

const USAGE: &str = "usage: svctl ls all|on|off|started|stopped|failed|rogue\n       svctl check NAME\n       svctl start|stop|restart|reload NAME";
const ENABLED: &str = "/etc/svc.d";
const SHIPPED: &str = "/usr/share/svc";
const INIT: &str = "/etc/init";
/// Ticks between asks of the status while a service stops.
const POLL: u32 = 500_000;
/// Ticks past svcd's grace for a stop to show before giving up.
const SLACK: i64 = 2_000_000;
static SVC: Server = Server::new(b"svc\0", sys::SVC_PROTOCOL);

/// One line of SVC_STATUS.
struct Row {
    name: String,
    state: String,
}

fn run() -> i32 {
    let args: Vec<&str> = env::args().skip(1).collect();
    match args.as_slice() {
        ["ls", which @ ("all" | "on" | "off" | "started" | "stopped" | "failed" | "rogue")] => ls(which),
        ["check", name] => check(name),
        [verb @ ("start" | "stop" | "restart" | "reload"), name] => change(verb, name),
        _ => {
            Line::new().str(USAGE).eprint();
            2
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
        let n = SVC.call(sys::SVC_STATUS, &[buf.as_mut_ptr() as i32, buf.len() as i32])? as usize;
        if n <= buf.len() {
            break n;
        }
        buf = vec![0u8; buf.len() * 2];
    };
    let text = core::str::from_utf8(&buf[..n]).unwrap_or("");
    let mut rows = Vec::new();
    for line in text.lines() {
        let mut words = line.split(' ');
        if let (Some(name), Some(state)) = (words.next(), words.next()) {
            rows.push(Row { name: String::from(name), state: String::from(state) });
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

fn check(name: &str) -> i32 {
    let Some(rows) = ask() else { return 1 };
    let up = rows.iter().any(|r| r.name == name && matches!(r.state.as_str(), "running" | "rogue"));
    let said = Line::new().str(name).str(if up { "(ok)" } else { "(failed)" }).print();
    (!up || said.is_err()) as i32
}

/// start, stop, restart or reload `name`, once it is a name for svcd.
fn change(verb: &str, name: &str) -> i32 {
    if !trysvc::valid_name(name.as_bytes()) {
        complain("bad service name");
        return 1;
    }
    // svcd does not run these and would say no such service.
    if init_programs().iter().any(|p| p == name) {
        complain_of(name, "is init's");
        return 1;
    }
    let op = match verb {
        "start" => sys::SVC_START,
        "stop" => sys::SVC_STOP,
        "restart" => sys::SVC_RESTART,
        _ => sys::SVC_RELOAD,
    };
    if let Err(e) = SVC.call(op, &[name.as_ptr() as i32, name.len() as i32]) {
        match e.raw_os_error() {
            Some(sys::E_NOENT) => complain_of(name, "is not a service"),
            // Of the calls with a name valid here, only reload's can be E_INVAL.
            Some(sys::E_INVAL) => complain_of(name, "is not running"),
            _ => svcd_failed(&e),
        }
        return 1;
    }
    if verb == "stop" || verb == "restart" {
        return settle(name, verb == "restart");
    }
    0
}

/// Ask until `name` is no longer stopping: for a stop whatever it is,
/// for a restart running again. Said and 1 if it is stopping still when
/// svcd's grace and SLACK have gone by, or if it did not come back.
fn settle(name: &str, running: bool) -> i32 {
    let until = sys::ticks() + trysvc::GRACE + SLACK;
    loop {
        let Some(rows) = ask() else { return 1 };
        let state = rows.iter().find(|r| r.name == name).map(|r| r.state.as_str());
        if state != Some("stopping") {
            if running && !matches!(state, Some("running" | "rogue")) {
                complain_of(name, "did not start again");
                return 1;
            }
            return 0;
        }
        if sys::ticks() >= until {
            complain_of(name, "did not stop");
            return 1;
        }
        thread::sleep_ticks(POLL);
    }
}

/// `svctl: NAME did not stop`, and so on.
fn complain_of(name: &str, what: &str) {
    let mut line = Line::new();
    line.str("svctl: ").str(name).byte(b' ').str(what);
    line.eprint();
}

fn ls(which: &str) -> i32 {
    // The files alone say what exists, so these go on without svcd.
    if matches!(which, "all" | "on" | "off") {
        // Without svcd, the files alone; any other failure is no reason to
        // fall back to files a caller may not read.
        let rows = match status() {
            Ok(rows) => Some(rows),
            Err(e) if e.raw_os_error() == Some(sys::E_NOPROC) => None,
            Err(e) => {
                complain(e.description());
                return 1;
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
        return failed as i32;
    }
    let Some(rows) = ask() else { return 1 };
    let mut names: Vec<(String, bool)> = Vec::new();
    for r in &rows {
        let is = match which {
            "started" => matches!(r.state.as_str(), "running" | "rogue"),
            "stopped" => matches!(r.state.as_str(), "stopped" | "done"),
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
    failed as i32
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

/// Whether service `name` is enabled: as svcd says if it knows it (its
/// files are for root's eyes alone, and a service it holds back as rogue
/// is not enabled whatever the file says); else its file in /etc/svc.d
/// reads and does not say `svc.disabled=1`. No such file is off; a file
/// that cannot be read is not known, which is not off (a user without
/// svcd would be told every enabled service is disabled).
fn enabled(name: &str, rows: Option<&[Row]>) -> io::Result<bool> {
    if let Some(r) = rows.into_iter().flatten().find(|r| r.name == name) {
        return Ok(!matches!(r.state.as_str(), "disabled" | "rogue"));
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
