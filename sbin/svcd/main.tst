// svcd: start the services of /etc/svc.d, each as a user of its own, and
// keep them running (docs/kernel.md, Services). /etc/init starts it, as
// root; it never exits on its own.
//
// What a file of /etc/svc.d may say is trystd::service's, which services
// there are load.tst's, starting and ending one start.tst's, and where its
// output goes log.tst's.
//
// One that exits is done; one that faults or is killed starts again,
// RETRIES times at most. What svcd knows of each service is kept for svctl,
// which asks over IPC: svcd registers as `svc` once the first services are
// started, answers SVC_STATUS to anyone, and every other call only for a
// caller whose effective user is root: to start, stop (SIGTERM, then SIGKILL
// after GRACE, from its one alarm), restart and reload a service by name,
// and to read /etc/svc.d again (reread). It holds no call open: each is
// answered once the signal is sent or the start done. The files are svctl's
// to write, never svcd's.

mod load;
mod log;
mod start;

use layout::E_BUSY;
use layout::E_INVAL;
use layout::E_NOENT;
use layout::E_PERM;
use layout::NAME_MAX;
use layout::NOTE_ALARM;
use layout::NOTE_ENDED;
use layout::NO_ALARM;
use layout::ROOT_UID;
use layout::SIGHUP;
use layout::SIGKILL;
use layout::SVC_PROTOCOL;
use layout::SVC_RELOAD;
use layout::SVC_REREAD;
use layout::SVC_RESTART;
use layout::SVC_START;
use layout::SVC_STATUS;
use layout::SVC_STOP;
use load::Listed;
use load::Service;
use load::State;
use trystd::error;
use trystd::ipc;
use trystd::ipc::Received;
use trystd::process::End;
use trystd::service;
use trystd::signal;
use trystd::time;
use trystd::users;
use trystd::users::Cred;

pub fn run(_argc: Word, _argv: Word) -> Word {
    let me = users::own();
    let mut all = load::load();
    let first = load::order(inout all[..]);
    if first[..].any(fn(i) all[i].log.is_some()) {
        log::wait();
    }
    for i in first[..] {
        start::start(inout all[i], me);
    }
    // Only now: a caller that finds `svc` finds a svcd that has started what
    // it was going to, so its first status is not a half-booted one.
    if let Err(e) = ipc::register("svc\0", SVC_PROTOCOL) {
        error::complain("svcd", "cannot register svc", e);
    }
    loop {
        match ipc::receive() {
            Received::Notice(NOTE_ENDED, pid) => {
                if let Some(i) = all[..].position(fn(s) s.child.is_some_and(fn(c) c == pid)) {
                    start::ended(inout all[i], me);
                }
                // A service with no file that has ended is no one's now.
                all.retain(fn(s) s.listed != Listed::Gone || s.child.is_some());
            }
            Received::Notice(NOTE_ALARM, _) => kill_overdue(inout all[..]),
            Received::Notice(_, _) => {}
            Received::Call(who, _, words) => {
                let answer = call(inout all, me, who, words);
                ipc::reply(who, answer);
            }
        }
        // Whatever happened may have set or cleared a deadline.
        rearm(all[..]);
    }
}

// The one alarm, at the earliest deadline of a service being stopped, or
// none: a process with an alarm set keeps the machine on.
fn rearm(all: [Service]) {
    let mut first: Option[DWord] = None;
    for s in all {
        if let Some(d) = s.deadline {
            if first.is_none_or(fn(f) d < f) {
                first = Some(d);
            }
        }
    }
    ipc::alarm_until(first.unwrap_or(NO_ALARM as DWord));
}

// SIGKILL each service that was told to end and has not by its deadline.
fn kill_overdue(inout all: [Service]) {
    let now = time::ticks();
    for inout s in all {
        if s.deadline.is_some_and(fn(d) d <= now) {
            s.deadline = None;
            start::tell(s, SIGKILL);
        }
    }
}

// Answer one call of svctl's: `words` are its operation and arguments.
fn call(inout all: Vec[Service], me: Cred, who: Word, words: [Word; 4]) -> Word {
    let op = words[0];
    let size = words[2];
    if op == SVC_STATUS {
        let text = status(all[..]);
        let n = size.max(0).min(text.len());
        return match ipc::copy_out(who, text[..n], words[1]) {
            Ok(_) => text.len(),
            Err(e) => e,
        };
    }
    // Whoever changes what runs must be root: asked of the kernel at each
    // call, for the caller's process may have changed user since the last. A
    // caller it cannot name is refused too.
    let root = match users::cred(who) {
        Ok(c) => c.euid() == ROOT_UID,
        Err(_) => false,
    };
    if !root {
        return E_PERM;
    }
    if op == SVC_REREAD {
        load::reread(inout all);
        return 0;
    }
    // A name is read and checked here whatever the caller did, since one
    // other than svctl may send anything.
    if op < SVC_START || op > SVC_RELOAD || size < 1 || size > NAME_MAX {
        return E_INVAL;
    }
    let mut name: [Tryte; NAME_MAX] = [0; NAME_MAX];
    if let Err(e) = ipc::copy_in(who, words[1], inout name[..size]) {
        return e;
    }
    if !service::valid_name(name[..size]) {
        return E_INVAL;
    }
    match all[..].position(fn(s) s.name[..].same(name[..size])) {
        Some(i) => change(inout all[i], me, op),
        None => E_NOENT,
    }
}

// Do `op`, SVC_START to SVC_RELOAD, to a service.
fn change(inout s: Service, me: Cred, op: Word) -> Word {
    let running = s.state == State::Running || s.state == State::Stopping;
    match op {
        SVC_STOP => start::stop(inout s, false),
        SVC_RELOAD => {
            if s.state != State::Running {
                return E_INVAL;
            }
            start::tell(s, SIGHUP);
        }
        _ => {
            // Not running: a start, whose failure is the caller's to be told.
            if !running {
                return start::fresh(inout s, me);
            }
            if op == SVC_RESTART {
                start::stop(inout s, true);
            } else if s.state == State::Stopping {
                // The stop will end it: not an answer of 0, which says it is
                // running or about to be.
                return E_BUSY;
            }
        }
    }
    0
}

// SVC_STATUS's text: a line per service, NAME STATE LISTED PID RESTARTS LAST,
// where PID is - with no process and LAST is - or how it last ended (exit=N,
// signal=N or fault=N). STATE is how its process is, LISTED what /etc/svc.d
// says of it, so svctl can say rogue for a running one that is not on.
fn status(all: [Service]) -> String {
    let mut out = String::new();
    for s in all {
        write(inout out, "{} {} {} ", s.name, s.state, s.listed);
        match s.child {
            Some(pid) => write(inout out, "{}", pid),
            None => out.write("-"),
        }
        write(inout out, " {} ", s.restarts);
        match s.last {
            Some(End::Exited(n)) => write(inout out, "exit={}\n", n),
            Some(End::Killed(n)) => write(inout out, "signal={}\n", n),
            Some(End::Faulted(n)) => write(inout out, "fault={}\n", n),
            _ => out.write("-\n"),
        }
    }
    out
}
