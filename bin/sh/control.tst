// The built-ins about jobs: wait, jobs, fg, bg and kill.

use builtins::Args;
use jobs::WaitFor;
use jobs::check_jobs;
use jobs::find_job;
use jobs::wait_job;
use jobs::wait_jobs;
use layout::E_NOPROC;
use layout::E_PERM;
use layout::NSIG;
use layout::SIGCONT;
use layout::SIGTERM;
use number::parse_number;
use shell::FAILED;
use shell::SYNTAX;
use shell::Shell;
use shell::complaint;
use shell::say_of;
use trystd::io;
use trystd::io::Out;
use trystd::io::STDOUT;
use trystd::signal;

// Whether an argument is a job spec, %JOB, not a process number.
fn is_spec(s: [Tryte]) -> bool { s.len() > 0 && s[0] == '%' }

// wait [%JOB | PID]...: wait for those background jobs, or every one that
// is running; the last one's status.
pub fn wait(inout sh: Shell, args: Args) -> Word {
    if args.count() == 1 {
        return wait_jobs(inout sh, WaitFor::All);
    }
    let mut status = 0;
    for k in 1..args.count() {
        let s = args.at(k);
        let which = if is_spec(s) {
            find_job(sh, s).map(fn(at) WaitFor::Job(at))
        } else {
            parse_number(s).map(fn(pid) WaitFor::Pid(pid))
        };
        match which {
            Some(which) => status = wait_jobs(inout sh, which),
            None => {
                say_of("wait: not a job: ", s);
                return SYNTAX;
            }
        }
    }
    status
}

// jobs: the jobs running in the background or stopped, the current one
// (%+) marked +, the one before it -.
pub fn jobs(inout sh: Shell) -> Word {
    check_jobs(inout sh);
    let mut out = Out::to(STDOUT);
    let n = sh.jobs.len();
    for k in 0..n {
        write(inout out, "[{}]", sh.jobs[k].id);
        out.put(if k + 1 == n { '+' } else if k + 2 == n { '-' } else { ' ' });
        out.str(if sh.jobs[k].stopped { " stopped  " } else { " running  " });
        out.str(sh.jobs[k].text[..]);
        let _ = out.line();
    }
    0
}

// The job argument `k` names (current with none), or why not, said.
fn job_arg(sh: Shell, args: Args, k: Word) -> Option[Word] {
    let found = if sh.interactive { find_job(sh, args.at_or(k, "%")[..]) } else { None };
    if found.is_none() {
        let mut o = complaint();
        o.str(args.at(0));
        if !sh.interactive {
            o.str(": no job control");
        } else if k < args.count() {
            write(inout o, ": no such job: {}", args.at(k));
        } else {
            o.str(": no current job");
        }
        let _ = o.line();
    }
    found
}

// fg [%JOB]: set the job going in the foreground, giving it the console,
// and wait for it: its status, as if typed again.
pub fn fg(inout sh: Shell, args: Args) -> Word {
    let k = match job_arg(sh, args, 1) {
        Some(k) => k,
        None => return FAILED,
    };
    let job = sh.jobs.remove(k);
    let mut out = Out::to(STDOUT);
    out.str(job.text[..]);
    let _ = out.line();
    wait_job(inout sh, job, true)
}

// bg [%JOB]...: set the stopped jobs going in the background.
pub fn bg(inout sh: Shell, args: Args) -> Word {
    let mut status = 0;
    for k in 1..args.count().max(2) {
        match job_arg(sh, args, k) {
            Some(at) => {
                sh.jobs[at].go_on();
                let mut out = Out::to(STDOUT);
                write(inout out, "[{}] {} &", sh.jobs[at].id, sh.jobs[at].text[..]);
                let _ = out.line();
            }
            None => status = FAILED,
        }
    }
    status
}

// kill [-SIGNAL | -s SIGNAL] (%JOB | PID)... and kill -l: as bin/kill, and
// a job spec signals the job's programs, its whole group.
pub fn kill(inout sh: Shell, args: Args) -> Word {
    let option = args.at_or(1, "");
    if option[..].same("-l") {
        return list();
    }
    let mut sig = SIGTERM;
    let mut first = 1;
    if option.len() > 1 && option[0] == '-' {
        let apart = option[..].same("-s");
        first = if apart { 3 } else { 2 };
        let given = if apart { args.at_or(2, "") } else { Vec::of(option[1..]) };
        sig = match signal_of(given[..]) {
            Some(sig) => sig,
            None => {
                say_of("kill: no such signal: ", if apart { given[..] } else { option[..] });
                return SYNTAX;
            }
        };
    }
    if args.count() <= first {
        io::eprint("usage: kill [-SIGNAL] PID|%JOB... | kill -l");
        return SYNTAX;
    }
    let mut status = 0;
    for k in first..args.count() {
        let why = send(inout sh, args.at(k), sig);
        if !why.is_empty() {
            let mut o = complaint();
            write(inout o, "kill: {}: {}", args.at(k), why[..]);
            let _ = o.line();
            status = FAILED;
        }
    }
    status
}

// Send `sig` to the job or process `to`: why it could not be, or nothing.
fn send(inout sh: Shell, to: [Tryte], sig: Word) -> Vec[Tryte] {
    if is_spec(to) {
        let k = match find_job(sh, to) {
            Some(k) => k,
            None => return Vec::of("no such job"),
        };
        if sig == SIGCONT {
            sh.jobs[k].go_on();
        } else {
            sh.jobs[k].signal(sig);
        }
        return Vec::new();
    }
    let pid = match parse_number(to) {
        Some(pid) => pid,
        None => return Vec::of("not a process or job"),
    };
    match signal::kill(pid, sig) {
        Ok(_) => Vec::new(),
        Err(E_NOPROC) => Vec::of("no such process"),
        Err(E_PERM) => Vec::of("not allowed"),
        Err(_) => Vec::of("cannot signal it"),
    }
}

// The signal `s` names, by number or name.
fn signal_of(s: [Tryte]) -> Option[Word] {
    match parse_number(s) {
        Some(n) => if n >= 0 && n < NSIG { Some(n) } else { None },
        None => signal::by_name(s),
    }
}

// Say every signal that has a name, by number.
fn list() -> Word {
    let mut out = Out::to(STDOUT);
    let mut name = String::new();
    for sig in 1..NSIG {
        name.clear();
        signal::say_name(sig, inout name);
        if name.len() > 0 {
            write(inout out, "{:>2} {}", sig, name);
            let _ = out.line();
        }
    }
    0
}
