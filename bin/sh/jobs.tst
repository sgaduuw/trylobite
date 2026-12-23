// Jobs: the programs of a pipeline, in the foreground, in the background
// or stopped; waiting for them, and giving them the console.
//
// With job control, at the prompt, a job's programs are a group of their
// own from their first instruction: the first leads it and the rest join.
// Those of a foreground job start stopped, until the group has the
// console.

use layout::PGRP_NEW;
use layout::SIGCONT;
use layout::SIGPIPE;
use layout::SIGTSTP;
use layout::ST_STOPPED;
use layout::ST_ZOMBIE;
use number::parse_number;
use shell::FAILED;
use shell::NOT_FOUND;
use shell::Shell;
use shell::complaint;
use trystd::console;
use trystd::io::Out;
use trystd::io::STDERR;
use trystd::os;
use trystd::process;
use trystd::process::End;
use trystd::signal;

// A status past this one is 128 and a signal: one ended or stopped the
// program.
pub const SIGNALLED: Word = 128;

// A program the shell started, and how it ended once waited for: the
// kernel says so only once.
#[derive(Copy, Clone)]
pub struct Child { pub pid: Word, pub end: Option[End] }

pub struct Job {
    // Its number, %N; 0 until it has one.
    pub id: Word,
    // The process group its programs are in, with job control.
    pub group: Option[Word],
    pub children: Vec[Child],
    // How many of its programs, in order, have been waited for.
    pub done: Word,
    // As typed, for `jobs`.
    pub text: Vec[Tryte],
    pub stopped: bool,
    // The signal that stopped it last.
    pub stop_signal: Word,
}

impl Job {
    pub fn new(sink children: Vec[Child], group: Option[Word], sink text: Vec[Tryte]) -> Job {
        Job {
            id: 0,
            group: group,
            children: children,
            done: 0,
            text: text,
            stopped: false,
            stop_signal: SIGTSTP,
        }
    }

    // Wait for its programs in turn, up to its end or, with `stops`, until
    // one stops, which stops the job: the signal. `ended` gets the end of
    // each, and whether it is the last's; Err for one that is not there.
    fn wait[F: FnMut(Result[End, Word], bool)](
        inout self,
        stops: bool,
        inout ended: F,
    ) -> Option[Word] {
        while self.done < self.children.len() {
            let r = wait_child(inout self.children[self.done], stops);
            if let Ok(End::Stopped(sig)) = r {
                self.stopped = true;
                self.stop_signal = sig;
                return Some(sig);
            }
            self.done += 1;
            ended(r, self.done == self.children.len());
        }
        None
    }

    // Send each of its programs signal `sig`: its group, if it has one.
    pub fn signal(self, sig: Word) {
        if let Some(group) = self.group {
            let _ = signal::kill_group(group, sig);
            return;
        }
        for c in self.children[self.done..] {
            let _ = signal::kill_child(c.pid, sig);
        }
    }

    // Set it going again.
    pub fn go_on(inout self) {
        self.signal(SIGCONT);
        self.stopped = false;
    }

    // A line about it on standard error: [N] and what happened.
    fn say(self, before: [Tryte], what: [Tryte]) {
        let mut o = Out::to(STDERR);
        write(inout o, "{}[{}]{}{}", before, self.id, what, self.text[..]);
        let _ = o.line();
    }
}

fn wait_child(inout c: Child, stops: bool) -> Result[End, Word] {
    if let Some(end) = c.end {
        return Ok(end);
    }
    let end = process::wait(c.pid, stops)?;
    if let End::Stopped(_) = end {
        return Ok(end);
    }
    c.end = Some(end);
    Ok(end)
}

// The status an end leaves.
fn status_of(end: End) -> Word {
    match end {
        End::Exited(code) => code,
        End::Faulted(_) => 255,
        End::Killed(sig) | End::Stopped(sig) => SIGNALLED + sig,
    }
}

// Say how a program ended, if there is something to say: an exit only at
// the prompt, and not with 0, and nothing where its status is tested. On
// standard error, since it is about the program, not its output.
fn report(sh: Shell, end: End) {
    if sh.testing > 0 {
        return;
    }
    let mut o = complaint();
    match end {
        End::Exited(code) => {
            if code == 0 || !sh.interactive {
                return;
            }
            write(inout o, "exit {}", code);
        }
        End::Faulted(cause) => write(inout o, "fault {}", cause),
        End::Killed(sig) | End::Stopped(sig) => {
            if sig == SIGPIPE {
                return; // a writer whose reader left: as in Unix shells
            }
            o.str("killed");
        }
    }
    let _ = o.line();
}

// The console is the shell's, at its prompt: its group's, with Ctrl-C and
// Ctrl-Z as keys. Only a shell with job control, whose input is the
// console, takes it.
pub fn take_console(sh: Shell) {
    if sh.interactive && sh.on_console {
        let _ = console::set_foreground_keys(process::id());
    }
}

// Choose the group the shell's next children join, PGRP_NEW, PGRP_SAME or
// a child's, and whether they start stopped.
pub fn set_child_group(inout sh: Shell, group: Word, held: bool) {
    if group != sh.child_group || held != sh.child_held {
        sh.child_group = group;
        sh.child_held = held;
        let _ = process::set_children_group(group, held);
    }
}

// Program `pid` of a pipeline has started: the first, with job control,
// leads the job's new group, which the rest then join.
pub fn started(inout sh: Shell, pid: Word) {
    if sh.child_group == PGRP_NEW {
        let held = sh.child_held;
        set_child_group(inout sh, pid, held);
        if held {
            sh.held = Some(pid);
        }
    }
}

// A foreground job's programs have started, stopped: give their group the
// console, then set them going. Before anything of the shell's own runs in
// the pipeline, since it may read from them.
pub fn release(inout sh: Shell) {
    if let Some(group) = sh.held.take() {
        if sh.on_console {
            let _ = console::set_foreground(group);
        }
        let _ = process::release_group(group);
    }
}

// Wait for the programs of a job in the foreground, its group having the
// console, with job control, and say how each ended (`report`). One that
// stops stops the job, which goes on the jobs list. With `go_on` the job
// was stopped (fg): it is set going once it has the console. The status of
// the last program, or 128 and the signal that stopped it.
pub fn wait_job(inout sh: Shell, sink mut job: Job, go_on: bool) -> Word {
    if sh.interactive && sh.on_console {
        if let Some(group) = job.group {
            let _ = console::set_foreground(group);
        }
    }
    if go_on {
        job.go_on();
    }
    let mut status = 0;
    let stop = job.wait(sh.interactive, fn(r, last) {
        let code = match r {
            Ok(end) => {
                report(sh, end);
                status_of(end)
            }
            Err(_) => FAILED,
        };
        if last {
            status = code;
        }
    });
    // The console is the shell's again before another program can have this
    // one's number.
    take_console(sh);
    let sig = match stop {
        None => return status,
        Some(sig) => sig,
    };
    if job.id == 0 {
        job.id = next_id(sh);
    }
    job.say("\n", "+ stopped  ");
    sh.jobs.push(job); // the current job now
    SIGNALLED + sig
}

// The number the next job gets.
pub fn next_id(sh: Shell) -> Word {
    let mut most = 0;
    for j in sh.jobs[..] {
        most = most.max(j.id);
    }
    most + 1
}

// Say which jobs have ended, and forget them, and which have stopped or
// gone on since the shell last looked: before a prompt, and for `jobs`.
// The process table says so without waiting.
pub fn check_jobs(inout sh: Shell) {
    let mut k = 0;
    while k < sh.jobs.len() {
        let mut running = false;
        let mut stopped = false;
        for c in sh.jobs[k].children[sh.jobs[k].done..] {
            if let Some(p) = os::process(c.pid) {
                running = running || p.state() != ST_ZOMBIE;
                stopped = stopped || p.state() == ST_STOPPED;
            }
        }
        if running {
            if stopped && !sh.jobs[k].stopped {
                sh.jobs[k].say("", " stopped  ");
            }
            sh.jobs[k].stopped = stopped;
            k += 1;
            continue;
        }
        let mut job = sh.jobs.remove(k);
        let mut status = 0;
        for inout c in job.children[..] {
            status = match wait_child(inout c, false) {
                Ok(end) => status_of(end),
                Err(_) => 0,
            };
        }
        if status == 0 {
            job.say("", " done  ");
        } else {
            job.say("", format(" exit {}  ", status)[..]);
        }
    }
}

// The job a job spec names, its place in the list: %N or N its number, %%
// %+ or % the current one, the last to stop or start, %- the one before,
// and %TEXT the last whose command starts with TEXT.
pub fn find_job(sh: Shell, spec: [Tryte]) -> Option[Word] {
    let n = sh.jobs.len();
    let marked = spec.len() > 0 && spec[0] == '%';
    let s = spec[if marked { 1 } else { 0 }..];
    if s.len() == 0 || s.same("%") || s.same("+") {
        return if n > 0 { Some(n - 1) } else { None };
    }
    if s.same("-") {
        return if n > 1 { Some(n - 2) } else { None };
    }
    match parse_number(s) {
        Some(id) => sh.jobs[..].position(fn(j) j.id == id),
        None => if marked {
            sh.jobs[..].rposition(fn(j) starts_with(j.text[..], s))
        } else {
            None
        },
    }
}

// Whether `s` starts with `start`.
pub fn starts_with(s: [Tryte], start: [Tryte]) -> bool {
    s.len() >= start.len() && s[..start.len()].same(start)
}

// What `wait` waits for.
#[derive(Copy, Clone)]
pub enum WaitFor {
    // Every job that is running.
    All,
    // A job, by its place in the list.
    Job(Word),
    // The job that has process `pid`.
    Pid(Word),
}

// Wait for background jobs: the last one's status. A job that stops
// meanwhile (it read the console), or has stopped, is waited for no
// longer: 128 and the signal.
pub fn wait_jobs(inout sh: Shell, which: WaitFor) -> Word {
    let mut status = 0;
    let mut k = 0;
    let mut found = false;
    while k < sh.jobs.len() {
        let hit = match which {
            WaitFor::All => !sh.jobs[k].stopped,
            WaitFor::Job(at) => k == at,
            WaitFor::Pid(pid) => sh.jobs[k].children[..].any(fn(c) c.pid == pid),
        };
        if !hit {
            k += 1;
            continue;
        }
        found = true;
        if !sh.jobs[k].stopped {
            let stops = sh.interactive;
            let stop = sh.jobs[k].wait(stops, fn(r, _last) {
                if let Ok(end) = r {
                    status = status_of(end);
                }
            });
            if stop.is_none() {
                sh.jobs.remove(k);
                continue;
            }
            sh.jobs[k].say("", " stopped  ");
        }
        status = SIGNALLED + sh.jobs[k].stop_signal;
        k += 1;
    }
    match which {
        WaitFor::All => status,
        _ => if found { status } else { NOT_FOUND },
    }
}
