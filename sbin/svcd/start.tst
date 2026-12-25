// Starting a service, telling it to end, and what its end means.
//
// A service starts with its user's real, effective and saved user and group
// ids and supplementary groups, so it cannot become root again, and with only
// its own environment. The ids go to the file server with the program's name
// (FS_SPAWNAS) and svcd's own never change: while its real id was the service
// user's, that user could have killed it. The supplementary groups are lent,
// which opens no such moment, since the signal rule looks at user ids alone.

use layout::E_2BIG;
use layout::SIGKILL;
use layout::SIGTERM;
use layout::SVC_NOSTART;
use load::Listed;
use load::Service;
use load::State;
use log;
use trystd::env::Environ;
use trystd::error;
use trystd::fs;
use trystd::fs::File;
use trystd::io;
use trystd::process;
use trystd::process::End;
use trystd::service;
use trystd::signal;
use trystd::text;
use trystd::time;
use trystd::users;
use trystd::users::Cred;

// Starts again a service may have after its first, as init's programs.
const RETRIES: Word = 3;

fn say(s: Service, what: [Tryte]) { io::eprint(format("svcd: {}{}", s.name, what)[..]); }

// Start `s` as a new service: its starts again begin at none. As `start`.
pub fn fresh(inout s: Service, me: Cred) -> Word {
    s.restarts = 0;
    start(inout s, me)
}

// Start service `s`. 0 if it is running, else it has failed, which is said,
// and the answer is SVC_NOSTART plus the error that stopped it: the call's
// own, so that svctl can say why, kept apart from the answers svcd gives for
// a call it refuses, which a bare error (E_NOENT for a missing program, say)
// would be taken for. Only a start asked for by a call is answered.
pub fn start(inout s: Service, me: Cred) -> Word {
    let log = open_log(s);
    let got = match environment(s) {
        Ok(environ) => {
            // Its children's while it is there, so dropped after.
            let got = begin(s, me, log);
            drop(environ);
            got
        }
        Err(_) => {
            say(s, ": its environment is too big");
            s.state = State::Failed;
            return SVC_NOSTART + E_2BIG;
        }
    };
    match got {
        Ok(pid) => {
            io::eprint(format("svcd: started {}, process {}", s.name, pid)[..]);
            s.child = Some(pid);
            s.state = State::Running;
            0
        }
        Err(e) => {
            error::complain("svcd", format("{}: cannot start", s.name)[..], e);
            s.state = State::Failed;
            SVC_NOSTART + e
        }
    }
}

// The environment of `s`: PATH, unless its file gives one, HOME, and the
// file's own keys.
fn environment(s: Service) -> Result[Environ, Word] {
    let mut environ = Environ::empty();
    environ.set("PATH", "/bin:/sbin")?;
    environ.set("HOME", s.home[..])?;
    let mut at = 0;
    while let Some(p) = service::next(s.text[..], inout at) {
        let key = p.key.of(s.text[..]);
        if service::is_own(key) {
            environ.set(key, p.value.of(s.text[..]))?;
        }
    }
    Ok(environ)
}

// Start its program in its groups and with its log, then take back svcd's
// own: the process's number.
fn begin(s: Service, me: Cred, sink log: Option[File]) -> Result[Word, Word] {
    let started = match users::set_groups(s.groups[..]) {
        Ok(_) => log::lend(log, fn() spawn(s)),
        Err(e) => Err(e),
    };
    // Its effective id never left root's, so it may.
    if users::set_groups(me.groups()).is_err() {
        // Going on in the service's groups would leave svcd holding them: be
        // killed instead, which init answers with a new svcd (and the end of
        // this one's group).
        io::eprint("svcd: cannot take back its own groups");
        let _ = signal::kill(process::id(), SIGKILL);
    }
    started
}

// No log is no reason not to run: None, said, is the console.
fn open_log(s: Service) -> Option[File] {
    match s.log {
        Some(rules) => match log::open(s.name[..], rules) {
            Ok(log) => Some(log),
            Err(e) => {
                let what = format("{}: no log, its output is on the console", s.name);
                error::complain("svcd", what[..], e);
                None
            }
        },
        None => None,
    }
}

// Start the program svc.cmd names, or that is named as the service is, as
// its user. A bare name is looked for in /sbin, then /bin: fixed, not the
// service's PATH, which its file says.
fn spawn(s: Service) -> Result[Word, Word] {
    let mut args: Vec[Tryte] = Vec::new(); // each ended by a 0
    match service::value(s.text[..], "svc.cmd") {
        Some(v) => {
            let cmd = v.of(s.text[..]);
            let mut at = 0;
            while let Some(w) = text::next_word(cmd, inout at) {
                args.append(w.of(cmd));
                args.push(0);
            }
        }
        None => {
            args.append(s.name[..]);
            args.push(0);
        }
    }
    process::start_by(args[..], "/sbin:/bin", fn(path) fs::spawn_as(path, args[..], s.uid, s.gid))
}

// Send signal `sig` to the process of `s`, if it has one.
pub fn tell(s: Service, sig: Word) {
    if let Some(pid) = s.child {
        let _ = signal::kill_child(pid, sig);
    }
}

// Tell a running service to end, and have it killed if it has not by GRACE.
// One already stopping keeps its deadline: a second call changes nothing
// about this stop but whether a restart is to follow it (the last call's).
// Any other state has nothing to stop.
pub fn stop(inout s: Service, again: bool) {
    if s.state == State::Running {
        tell(s, SIGTERM);
        s.state = State::Stopping;
        s.deadline = Some(time::ticks() + service::GRACE);
    }
    if s.state == State::Stopping {
        s.again = again;
    }
}

// The process of `s` has ended. If it was stopping it is stopped, or started
// again on a restart (whatever its file says since: the admin asked for the
// restart); one whose file is gone is otherwise left for the caller to drop.
// Else it is done if it exited, and started again until it has been too
// often: only a stop asked for says it should stay down.
pub fn ended(inout s: Service, me: Cred) {
    s.last = match s.child.take() {
        Some(pid) => match process::wait(pid, false) {
            Ok(end) => Some(end),
            Err(_) => None,
        },
        None => None,
    };
    if s.state == State::Stopping {
        s.deadline = None;
        if s.again {
            s.again = false;
            fresh(inout s, me);
        } else {
            s.state = State::Stopped;
        }
        return;
    }
    let exited = match s.last {
        Some(End::Exited(_)) => true,
        _ => false,
    };
    if exited || s.listed == Listed::Gone {
        s.state = State::Done;
    } else if s.restarts >= RETRIES {
        // Counted as the starts are done, so that a service given up on says
        // RETRIES, not one more.
        say(s, " ended too often, giving up on it");
        s.state = State::Failed;
    } else {
        s.restarts += 1;
        say(s, " ended, starting it again");
        start(inout s, me);
    }
}
