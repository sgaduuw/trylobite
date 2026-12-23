//! svcd: start the services of /etc/svc.d, each as a user of its own,
//! and keep them running (docs/kernel.md, svcd). /etc/init starts it,
//! as root; it never exits on its own.
//!
//! A file of /etc/svc.d is a service of that name, a `key=value` line
//! at a time, empty lines and lines starting with # saying nothing. The
//! `svc.` keys are svcd's: `svc.cmd`, the program and its words (split
//! at spaces, no shell; the name, from /sbin then /bin, if not given),
//! `svc.user` (`_NAME` if not given), `svc.after`, services to start
//! first, and `svc.disabled=1`; the `log.` keys are the rules of its log
//! (log.rs), which its standard output and error are. Any other key is the
//! service's own, and goes in its environment, with PATH and HOME. A file must be root's,
//! in the service user's group, and neither writable by that group nor
//! open to others, since it says what root starts: one that is not, or
//! that names no user there is, is said and left out.
//!
//! Each service starts with its user's real, effective and saved user
//! and group ids and supplementary groups, so it cannot become root
//! again, and with only its own environment: svcd sets its own
//! environment and supplementary groups to the service's, has the file
//! server start the program with the user's ids, real ones included
//! (FS_SPAWNAS), and puts its own back. Its own user and group ids never
//! change, so no service may signal it at any moment. One that exits is
//! done; one that faults or is killed starts again, RETRIES times at
//! most. What svcd knows of each service is kept for svctl, which asks
//! over IPC: svcd registers as `svc` once the first services are
//! started, answers SVC_STATUS to anyone, and every other call only for
//! a caller whose effective user is root: to start, stop (SIGTERM, then
//! SIGKILL after GRACE, from its one alarm), restart and reload a
//! service by name, and to read /etc/svc.d again (reread). It holds no
//! call open: each is answered once the signal is sent or the start done.
//! Files are `svctl`'s to write, never svcd's.
#![no_std]

use trynum::{DWord, Word};
use trystd::prelude::*;
use trystd::process::{Child, ExitStatus, RunAs};
use trystd::sys::{self, Received, index, word};
use trystd::users;

mod log;

trystd::main!(run);

const DIR: &str = "/etc/svc.d";
/// Starts again a service may have after its first, as init's programs.
const RETRIES: usize = 3;
/// Where a bare command is looked for, in this order: fixed, not the
/// service's PATH, which its file says.
const PROGRAMS: [&str; 2] = ["/sbin/", "/bin/"];
/// The service's PATH unless its file gives one, as Command's default.
const PATH: &str = "/bin:/sbin";
/// Why a service file is left out that someone else could have written,
/// or that others could read.
const UNSAFE: &str = "not root's, in the service user's group, with mode 640 or less";

#[derive(Clone, Copy, PartialEq)]
enum State {
    Disabled,
    Waiting,
    Running,
    /// Told to end by SIGTERM, not yet ended: `ended` stops it, or, for a
    /// restart's stop, starts it again.
    Stopping,
    /// Ended because it was told to: svcd does not start it again.
    Stopped,
    Done,
    Failed,
}

impl State {
    /// The word SVC_STATUS says, which svctl reads back.
    fn word(self) -> &'static str {
        match self {
            State::Disabled => "disabled",
            State::Waiting => "waiting",
            State::Running => "running",
            State::Stopping => "stopping",
            State::Stopped => "stopped",
            State::Done => "done",
            State::Failed => "failed",
        }
    }
}

/// What /etc/svc.d says of a service now, apart from how its process is
/// (`State`): the second word of its status that svctl reads. A service
/// that is running or stopping and not `On` is a rogue.
#[derive(Clone, Copy, PartialEq)]
enum Listed {
    On,
    /// Its file says `svc.disabled=1`.
    Off,
    /// No file names it (any more): dropped when it ends, unless a
    /// restart is pending.
    Gone,
}

impl Listed {
    fn word(self) -> &'static str {
        match self {
            Listed::On => "on",
            Listed::Off => "off",
            Listed::Gone => "gone",
        }
    }
}

struct Service {
    name: String,
    /// The command's words, each ended by 0, the program first.
    args: Vec<u8>,
    uid: Word,
    gid: Word,
    groups: Vec<Word>,
    /// Its environment, in the order set: PATH and HOME, then its keys.
    env: Vec<(String, String)>,
    after: Vec<String>,
    /// The rules of its log, or None to write to the console.
    log: Option<log::Rules>,
    state: State,
    listed: Listed,
    child: Option<Child>,
    /// Starts again done since the first, or since `start` by hand.
    restarts: usize,
    last: Option<ExitStatus>,
    /// While Stopping, when to send SIGKILL (in `sys::ticks`); None once
    /// it has been sent, so that one alarm is never set for it twice.
    deadline: Option<DWord>,
    /// While Stopping, that it is a restart: start it when it has ended.
    again: bool,
}

fn run() -> Word {
    // Nothing of svcd's own environment reaches a service.
    for (key, _) in env::vars_bytes() {
        let _ = env::remove_var(&key);
    }
    let Ok(me) = users::cred(None) else { return Word::ONE };
    let mut all = load();
    let first = order(&all);
    for (i, s) in all.iter_mut().enumerate() {
        if s.state == State::Waiting && !first.contains(&i) {
            s.state = State::Failed; // in a cycle: said by order
        }
    }
    if first.iter().any(|&i| all[i].log.is_some()) {
        log::wait();
    }
    for i in first {
        start(&mut all[i], &me);
    }
    // Only now: a caller that finds `svc` finds a svcd that has started
    // what it was going to, so its first status is not a half-booted one.
    if let Err(e) = sys::register(b"svc\0", word::SVC_PROTOCOL) {
        say(&["cannot register svc: ", e.description()]);
    }
    loop {
        match sys::receive() {
            Received::Notice { note, about } if note == word::NOTE_ENDED => {
                if let Some(s) = all.iter_mut().find(|s| s.child.as_ref().is_some_and(|c| c.id() == about)) {
                    ended(s, &me);
                }
                // A service with no file that has ended is no one's now.
                all.retain(|s| s.listed != Listed::Gone || s.child.is_some());
            }
            Received::Notice { note, .. } if note == word::NOTE_ALARM => kill_overdue(&mut all),
            Received::Call { from, words, .. } => {
                let r = call(&mut all, &me, from, words);
                let _ = sys::reply(from, r);
            }
            _ => {}
        }
        // Whatever happened may have set or cleared a deadline.
        rearm(&all);
    }
}

/// The one alarm, at the earliest deadline of a service being stopped,
/// or none: a process with an alarm set keeps the machine on.
fn rearm(all: &[Service]) {
    sys::alarm_until(all.iter().filter_map(|s| s.deadline).min().unwrap_or(DWord::from(word::NO_ALARM)));
}

/// SIGKILL each service that was told to end and has not by its deadline.
fn kill_overdue(all: &mut [Service]) {
    let now = sys::ticks();
    for s in all.iter_mut().filter(|s| s.deadline.is_some_and(|d| d <= now)) {
        s.deadline = None;
        if let Some(c) = s.child.as_mut() {
            let _ = c.kill();
        }
    }
}

/// Answer one call of svctl's: `words` are its operation and arguments.
fn call(all: &mut Vec<Service>, me: &users::Cred, from: Word, words: [Word; 4]) -> Word {
    let [op, at, size, _] = words;
    // A size below 0 is none.
    let size = size.to_usize().unwrap_or(0);
    if op == word::SVC_STATUS {
        let text = status(all);
        let n = text.len().min(size);
        return match sys::copy_out(from, &text[..n], at) {
            Ok(()) => sys::len(text.len()),
            Err(e) => code(&e, word::E_FAULT),
        };
    }
    // Whoever changes what runs must be root: asked of the kernel at each
    // call, for the caller's process may have changed user since the last.
    // A caller it cannot name is refused too.
    if !matches!(users::cred(Some(from)), Ok(c) if c.euid == users::ROOT) {
        return word::E_PERM;
    }
    if op == word::SVC_REREAD {
        reread(all);
        return Word::ZERO;
    }
    if !(word::SVC_START..=word::SVC_RELOAD).contains(&op) {
        return word::E_INVAL;
    }
    // A name is read and checked here whatever the caller did, since it
    // becomes nothing but a match against the services svcd knows, and
    // a caller other than svctl may send anything. A name is at most
    // NAME_MAX code points, 4 trytes each at the most.
    let mut name = [0u8; index::NAME_MAX * 4];
    let Some(name) = name.get_mut(..size) else {
        return word::E_INVAL;
    };
    if let Err(e) = sys::copy_in(from, at, name) {
        return code(&e, word::E_FAULT);
    }
    if !trysvc::valid_name(name) {
        return word::E_INVAL;
    }
    let Some(s) = all.iter_mut().find(|s| s.name.as_bytes() == name) else {
        return word::E_NOENT;
    };
    let running = matches!(s.state, State::Running | State::Stopping);
    match op {
        word::SVC_STOP => stop(s, false),
        word::SVC_RESTART if running => stop(s, true),
        // A stop is under way and will end it: not an answer of 0, which
        // says it is running or about to be.
        word::SVC_START if s.state == State::Stopping => return word::E_BUSY,
        // Not running: a start, whose failure is the caller's to be told.
        word::SVC_START | word::SVC_RESTART if !running => return fresh(s, me),
        // (A running one is left alone by a start.)
        word::SVC_RELOAD if s.state != State::Running => return word::E_INVAL,
        word::SVC_RELOAD => {
            if let Some(c) = s.child.as_mut() {
                let _ = c.signal(word::SIGHUP);
            }
        }
        _ => {}
    }
    Word::ZERO
}

/// The kernel's number for error `e`, or `or` for one that has none.
fn code(e: &io::Error, or: Word) -> Word {
    e.raw_os_error().map_or(or, |c| Word::new(c.into()))
}

/// Tell a running service to end, and kill it if it has not by GRACE.
/// One already stopping keeps its deadline: there is one alarm, and a
/// second call changes nothing about this stop but whether a restart is
/// to follow it (the last call's). Any other state has nothing to stop.
fn stop(s: &mut Service, again: bool) {
    if s.state == State::Running {
        if let Some(c) = s.child.as_mut() {
            let _ = c.signal(word::SIGTERM);
        }
        s.state = State::Stopping;
        s.deadline = Some(sys::ticks() + trysvc::GRACE);
    }
    if matches!(s.state, State::Running | State::Stopping) {
        s.again = again;
    }
}

/// Start `s` as a new service: its starts again begin at none. As `start`.
fn fresh(s: &mut Service, me: &users::Cred) -> Word {
    s.restarts = 0;
    start(s, me)
}

/// Read /etc/svc.d again (SVC_REREAD). A service of the same name that is
/// running or stopping keeps its process, state, starts again, last end
/// and deadline, so a reread changes nothing about a stop in progress; it
/// takes the new settings and what its file says (`listed`) for its next
/// start. Any other keeps its state (done, failed, stopped) but for one
/// never started since the files were read, which is waiting or disabled
/// as its file now says: never started here, only by `start` or at the
/// next boot. A service with no file now is dropped, unless it is running:
/// kept, as a rogue, until it ends.
fn reread(all: &mut Vec<Service>) {
    let mut old = core::mem::take(all);
    for mut n in load() {
        if let Some(k) = old.iter().position(|o| o.name == n.name) {
            let o = old.remove(k);
            if !matches!(o.state, State::Waiting | State::Disabled) {
                n.state = o.state;
            }
            (n.child, n.restarts, n.last, n.deadline, n.again) = (o.child, o.restarts, o.last, o.deadline, o.again);
        }
        all.push(n);
    }
    // In order, as load puts them.
    for o in old.into_iter().filter(|o| o.child.is_some()) {
        let at = all.iter().position(|s| s.name > o.name).unwrap_or(all.len());
        all.insert(at, Service { listed: Listed::Gone, ..o });
    }
}

/// SVC_STATUS's text: a line per service, `NAME STATE LISTED PID RESTARTS LAST`,
/// where PID is `-` with no process and LAST is `-` or how it last ended
/// (`exit=N`, `signal=N` or `fault=N`). STATE is how its process is,
/// LISTED what /etc/svc.d says of it (`on`, `off` or `gone`), so svctl
/// can say rogue for a running one that is not on. Words, as NTP_STATUS,
/// so that svctl splits them, and no name has a space (trysvc::valid_name).
fn status(all: &[Service]) -> Vec<u8> {
    let mut out = Vec::new();
    for s in all {
        // A name may be longer than a Line holds.
        out.extend_from_slice(s.name.as_bytes());
        let mut line = Line::new();
        line.byte(b' ').str(s.state.word()).byte(b' ').str(s.listed.word()).byte(b' ');
        match &s.child {
            Some(c) => line.emit(c.id()),
            None => line.byte(b'-'),
        };
        line.byte(b' ').emit(s.restarts).byte(b' ');
        match s.last.map(|st| (st.code(), st.signal(), st.fault())) {
            Some((Some(n), ..)) => line.str("exit=").emit(n),
            Some((_, Some(n), _)) => line.str("signal=").emit(n),
            Some((.., Some(n))) => line.str("fault=").emit(n),
            _ => line.byte(b'-'),
        };
        line.byte(b'\n');
        out.extend_from_slice(line.as_bytes());
    }
    out
}

/// `svcd: ` and the rest, on standard error (the console).
fn say(what: &[&str]) {
    let mut line = Line::new();
    line.str("svcd: ");
    for s in what {
        line.str(s);
    }
    line.eprint();
}

/// Every service of DIR that can be read, by name.
fn load() -> Vec<Service> {
    let mut names: Vec<String> = Vec::new();
    if let Ok(dir) = fs::read_dir(DIR) {
        // In order as they come: a sort would cost the program more
        // than the few names it puts in order.
        for e in dir.flatten() {
            if !trysvc::valid_name(e.file_name().as_bytes()) {
                say(&[DIR, "/", e.file_name(), ": not a name for a service, left out"]);
                continue;
            }
            let at = names.iter().position(|n| n.as_str() > e.file_name()).unwrap_or(names.len());
            names.insert(at, String::from(e.file_name()));
        }
    }
    // /etc/passwd and /etc/group once for all of them, not both for each
    // service as a lookup by name reads them: a file read measured about
    // 270,000 steps on format 4, a stat about 90,000 (docs/decisions/2026-12-01-svcd-daemons-as-their-own-users.md).
    let known = users::users();
    let groups = users::groups();
    names.iter().filter_map(|n| service(n, &known, &groups)).collect()
}

/// The service of file `name`, or None, said, if it is no good: its user
/// and groups from `known` and `listed`, /etc/passwd and /etc/group.
fn service(name: &str, known: &[users::User], listed: &[users::Group]) -> Option<Service> {
    let mut path = String::from(DIR);
    path.push('/');
    path.push_str(name);
    let bad = |why: &str| {
        say(&[&path, ": ", why]);
        None
    };
    let meta = match fs::metadata(&path) {
        Ok(m) if m.is_file() => m,
        Ok(_) => return bad("not a file"),
        Err(e) => return bad(e.description()),
    };
    // What root starts: only root may change it, nor others read it. The
    // owner and mode first, before anything of it is read or said; its
    // group once its user is known.
    if meta.uid() != users::ROOT || meta.mode().to_usize().is_none_or(|m| m & 0o027 != 0) {
        return bad(UNSAFE);
    }
    let text = match fs::read_to_string(&path) {
        Ok(t) => t,
        Err(e) => return bad(e.description()),
    };
    let file = match trysvc::parse(&text) {
        Ok(f) => f,
        Err(why) => return bad(why),
    };
    let cmd = file.cmd.map(String::from).unwrap_or_else(|| String::from(name));
    let user = match file.user {
        Some(u) => String::from(u),
        None => {
            let mut u = String::from("_");
            u.push_str(name);
            u
        }
    };
    // The first of that name, as user_by_name finds it.
    let Some(u) = known.iter().find(|k| k.name == user) else {
        return bad("no such user");
    };
    if meta.gid() != u.gid {
        return bad(UNSAFE);
    }
    for key in file.unknown {
        say(&[&path, ": ", key, ": not svcd's, left out"]);
    }
    let log = log::rules(name, &file.log, |what, why| say(&[&path, ": ", what, why]));
    let mut args = Vec::new();
    for word in cmd.split(' ').filter(|w| !w.is_empty()) {
        args.extend_from_slice(word.as_bytes());
        args.push(0);
    }
    // Those that list it as a member, in order, as groups_of gives them.
    let mut groups: Vec<Word> = listed.iter().filter(|g| g.members.contains(&u.name)).map(|g| g.gid).collect();
    if !groups.contains(&u.gid) {
        groups.insert(0, u.gid);
    }
    groups.truncate(index::NGROUPS);
    let mut env = Vec::new();
    env.push((String::from("PATH"), String::from(PATH)));
    env.push((String::from("HOME"), u.home.clone()));
    env.extend(file.own.iter().map(|&(k, v)| (String::from(k), String::from(v))));
    Some(Service {
        name: String::from(name),
        args,
        uid: u.uid,
        gid: u.gid,
        groups,
        env,
        after: file.after.iter().map(|&w| String::from(w)).collect(),
        log,
        state: if file.disabled { State::Disabled } else { State::Waiting },
        listed: if file.disabled { Listed::Off } else { Listed::On },
        child: None,
        restarts: 0,
        last: None,
        deadline: None,
        again: false,
    })
}

/// The services to start, in order: each after those its svc.after
/// names, else by name. One in a cycle is said and not started; a name
/// with no service, or a disabled one, orders nothing.
fn order(all: &[Service]) -> Vec<usize> {
    let waits = |s: &Service, done: &[usize]| {
        s.after.iter().any(|a| {
            all.iter().position(|t| &t.name == a).is_some_and(|k| all[k].state == State::Waiting && !done.contains(&k))
        })
    };
    let mut done = Vec::new();
    loop {
        let next = (0..all.len()).find(|&i| all[i].state == State::Waiting && !done.contains(&i) && !waits(&all[i], &done));
        match next {
            Some(i) => done.push(i),
            None => break,
        }
    }
    for (i, s) in all.iter().enumerate() {
        if s.state == State::Waiting && !done.contains(&i) {
            say(&[&s.name, ": svc.after makes a cycle, not started"]);
        }
    }
    done
}

/// Start service `s` wholly as its user, with its environment and
/// groups, then take back svcd's own environment and groups. 0 if it is
/// running, else the service is failed and the answer is SVC_NOSTART plus
/// the error that stopped it: the call's own, so that svctl can say why,
/// kept apart from the answers svcd gives for a call it refuses, which a
/// bare error (E_NOENT for a missing program, say) would be taken for.
/// Only a start asked for by a call is answered; the others are said on
/// the console.
fn start(s: &mut Service, me: &users::Cred) -> Word {
    // No log is no reason not to run: the console, then.
    let log = s.log.as_ref().and_then(|rules| {
        log::open(&s.name, rules)
            .inspect_err(|e| say(&[&s.name, ": no log, its output is on the console: ", e.description()]))
            .ok()
    });
    let mut started = Err(io::Error::from_raw(word::E_INVAL));
    let mut set = true;
    for (key, value) in &s.env {
        if env::set_var(key, value).is_err() {
            set = false;
        }
    }
    // The user and group ids go to the file server, real ones included,
    // so svcd's own never change: while its real id was the service
    // user's, that user could have killed it. The supplementary groups
    // are lent, which opens no such moment, since the signal rule looks
    // at user ids alone.
    let became = users::setgroups(&s.groups);
    if set && became.is_ok() {
        let (uid, gid) = (Some(s.uid), Some(s.gid));
        started = log::lend(log, || spawn(&s.args, RunAs { uid, gid, ruid: uid, rgid: gid }));
    }
    // Back to root's groups: its effective id never left, so it may.
    let back = users::setgroups(me.groups());
    for (key, _) in &s.env {
        let _ = env::remove_var(key);
    }
    if back.is_err() {
        // Going on in the service's groups would leave svcd holding
        // them: be killed instead, which init answers with a new svcd
        // (and the end of this one's group).
        say(&["cannot take back its own groups"]);
        let _ = signal::raise(word::SIGKILL);
    }
    match (set, became, started) {
        (false, _, _) => {
            say(&[&s.name, ": its environment is too big"]);
            s.state = State::Failed;
            word::SVC_NOSTART + word::E_2BIG
        }
        (_, Err(e), _) | (_, _, Err(e)) => {
            say(&[&s.name, ": cannot start: ", e.description()]);
            s.state = State::Failed;
            // An error with no number of the kernel's is none svctl can name.
            word::SVC_NOSTART + code(&e, word::E_INVAL)
        }
        (_, _, Ok(child)) => {
            let mut line = Line::new();
            line.str("svcd: started ").str(&s.name).str(", process ").emit(child.id()).eprint();
            s.child = Some(child);
            s.state = State::Running;
            Word::ZERO
        }
    }
}

/// Start the program the words of `args` name as `ids`: a bare name from
/// PROGRAMS, the first that has it.
fn spawn(args: &[u8], ids: RunAs) -> io::Result<Child> {
    let program = &args[..args.iter().position(|&c| c == 0).unwrap_or(args.len())];
    if program.contains(&b'/') {
        return process::spawn_file_as(program, args, ids);
    }
    let mut last = io::Error::from_raw(word::E_NOENT);
    for dir in PROGRAMS {
        let mut path = Vec::from(dir.as_bytes());
        path.extend_from_slice(program);
        match process::spawn_file_as(&path, args, ids) {
            Err(e) if e.raw_os_error() == Some(sys::E_NOENT) => last = e,
            r => return r,
        }
    }
    Err(last)
}

/// Service `s`'s process has ended. If it was stopping it is stopped, or
/// started again on a restart (whatever its file says since: the admin
/// asked for the restart); one whose file is gone is otherwise left for
/// the caller to drop. Else it is done if it exited, and started again
/// until it has been too often, as any service is: only a stop asked for
/// says it should stay down.
fn ended(s: &mut Service, me: &users::Cred) {
    let status = s.child.take().and_then(|mut c| c.wait().ok());
    s.last = status;
    if s.state == State::Stopping {
        // However it ended, it was told to.
        s.deadline = None;
        if core::mem::take(&mut s.again) {
            fresh(s, me);
        } else {
            s.state = State::Stopped;
        }
    } else if s.listed == Listed::Gone {
        s.state = State::Done; // dropped by the caller
    } else {
        unasked(s, me);
    }
}

/// An end nobody asked for: done if it exited, else started again until
/// it has been too often.
fn unasked(s: &mut Service, me: &users::Cred) {
    if s.last.is_some_and(|st| st.code().is_some()) {
        s.state = State::Done;
        return;
    }
    // Counted as the starts are done, so that a service given up on says
    // RETRIES, not one more.
    if s.restarts >= RETRIES {
        say(&[&s.name, " ended too often, giving up on it"]);
        s.state = State::Failed;
        return;
    }
    s.restarts += 1;
    say(&[&s.name, " ended, starting it again"]);
    start(s, me);
}
