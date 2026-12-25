// svctl: look at the services of /etc/svc.d, and change them, as OpenBSD's
// rcctl does.
//
//   svctl ls all|on|off|started|stopped|failed|rogue
//   svctl check NAME
//   svctl start|stop|restart|reload NAME
//   svctl enable|disable NAME
//   svctl set NAME KEY VALUE
//   svctl get NAME [KEY]
//
// `ls` is list.tst's, and the verbs for the files, `enable` to `get`,
// files.tst's. `check` exits 0 for a service that is running, else 1, and
// says which. `start`, `stop`, `restart` and `reload` are for root: svcd
// answers once the signal is sent, so `stop` and `restart` then ask its
// status until the service is no longer stopping, and say so, exit 1, if it
// still is by the time svcd's grace and a little more have passed. A program
// of /etc/init is init's, not svcd's: refused, as is a name no service can
// have, before svcd is asked. A start svcd answers with its failure, or
// because the service is stopping (it will end stopped), is said and exit 1:
// the call is not what ran.
//
// What runs is svcd's to say, asked over IPC (SVC_STATUS, which anyone may
// ask).

mod files;
mod list;
mod status;

use layout::E_BUSY;
use layout::E_INVAL;
use layout::E_NOENT;
use layout::E_NOPROC;
use layout::SVC_NOSTART;
use layout::SVC_RELOAD;
use layout::SVC_RESTART;
use layout::SVC_START;
use layout::SVC_STOP;
use status::Status;
use trystd::env;
use trystd::env::Args;
use trystd::error;
use trystd::io;
use trystd::io::Out;
use trystd::ipc;
use trystd::service;
use trystd::time;

// Ticks between asks of the status while a service stops, and past svcd's
// grace for a stop to show before giving up.
const POLL: DWord = 500000;
const SLACK: DWord = 2000000;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let n = args.count();
    if n < 3 {
        return usage();
    }
    let verb = args.at(1);
    let name = args.at(2);
    if n == 5 && verb.same("set") {
        return files::set(name, args.at(3), args.at(4));
    }
    if n == 4 && verb.same("get") {
        return files::get(name, args.at(3), true);
    }
    if n != 3 {
        return usage();
    }
    if verb.same("ls") {
        return list::list(name).unwrap_or_else(usage);
    }
    if verb.same("check") {
        return check(name);
    }
    if verb.same("start") {
        return change(SVC_START, name);
    }
    if verb.same("stop") {
        return change(SVC_STOP, name);
    }
    if verb.same("restart") {
        return change(SVC_RESTART, name);
    }
    if verb.same("reload") {
        return change(SVC_RELOAD, name);
    }
    if verb.same("enable") {
        return files::enable(name);
    }
    if verb.same("disable") {
        return files::disable(name);
    }
    if verb.same("get") {
        return files::get(name, "", false);
    }
    usage()
}

fn usage() -> Word {
    io::eprint("usage: svctl ls all|on|off|started|stopped|failed|rogue");
    io::eprint("       svctl check NAME");
    io::eprint("       svctl start|stop|restart|reload NAME");
    io::eprint("       svctl enable|disable NAME");
    io::eprint("       svctl set NAME KEY VALUE");
    io::eprint("       svctl get NAME [KEY]");
    2
}

// Say why, and the exit code that is.
pub fn complain(why: [Tryte]) -> Word {
    io::eprint(format("svctl: {}", why)[..]);
    1
}

// The same for a call of svcd's that failed: it is not there, or its answer.
pub fn svcd_failed(code: Word) -> Word {
    if code == E_NOPROC {
        return complain("svcd is not running");
    }
    error::failed("svctl", code);
    1
}

fn check(name: [Tryte]) -> Word {
    let status = match Status::ask() {
        Ok(status) => status,
        Err(e) => return svcd_failed(e),
    };
    let up = status.is(name, "running");
    let mut out = Out::to(io::STDOUT);
    write(inout out, "{}{}", name, if up { "(ok)" } else { "(failed)" });
    if out.line().is_ok() && up { 0 } else { 1 }
}

// Whether `name` can be acted on, else said: a name a service can have (so
// that none reaches a path outside /etc/svc.d) and, for a verb that changes
// it, not one of init's programs, which svcd does not run.
pub fn usable(name: [Tryte], changing: bool) -> bool {
    if !service::valid_name(name) {
        complain("bad service name");
        return false;
    }
    if changing && list::init_programs()[..].any(fn(p) p[..].same(name)) {
        complain(format("{} is init's", name)[..]);
        return false;
    }
    true
}

// Have svcd do `op` to `name`, once it is a name for it.
fn change(op: Word, name: [Tryte]) -> Word {
    if !usable(name, true) {
        return 1;
    }
    if let Err(e) = ipc::svc_change(op, name) {
        return match e {
            E_NOENT => complain(format("{} is not a service", name)[..]),
            // Of the calls with a name valid here, only reload's can be this.
            E_INVAL => complain(format("{} is not running", name)[..]),
            // It will end stopped: not started, though not refused.
            E_BUSY => complain(format("{} is stopping", name)[..]),
            _ => if e > SVC_NOSTART { svcd_failed(e) } else { not_started(name, e - SVC_NOSTART) },
        };
    }
    if op == SVC_STOP || op == SVC_RESTART { settle(name, op == SVC_RESTART) } else { 0 }
}

fn not_started(name: [Tryte], code: Word) -> Word {
    error::complain("svctl", format("{} did not start", name)[..], code);
    1
}

// Ask until `name` is no longer stopping: for a stop whatever it is, for a
// restart running again. Said and 1 if it is stopping still when svcd's grace
// and SLACK have gone by, or if it did not come back.
fn settle(name: [Tryte], running: bool) -> Word {
    let until = time::ticks() + service::GRACE + SLACK;
    loop {
        let status = match Status::ask() {
            Ok(status) => status,
            Err(e) => return svcd_failed(e),
        };
        if !status.is(name, "stopping") {
            if running && !status.is(name, "running") {
                return complain(format("{} did not start again", name)[..]);
            }
            return 0;
        }
        if time::ticks() >= until {
            return complain(format("{} did not stop", name)[..]);
        }
        time::sleep_until(time::ticks() + POLL);
    }
}
