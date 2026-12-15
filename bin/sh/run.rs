//! Running what the parser made: lists, and-or lists, pipelines and
//! commands, their redirections, and the programs they start.
//!
//! A pipeline's commands are joined by pipes (the pipe server's): each
//! one's standard output is the next one's standard input. Every program
//! of a pipeline starts before the shell waits for any, so they run side
//! by side, and the shell keeps its end of each pipe out of the children
//! (FD_NOINHERIT), so that a reader sees the end once its writer has
//! gone. What runs in the shell itself (a built-in, a function, a
//! compound command) takes one place in a pipeline and runs once every
//! program has started, since two would wait for each other; with no
//! fork, it cannot run in the background either.
//!
//! Redirections (< > >> and N>&M, on a command or after a compound one)
//! change the shell's own descriptors while the command starts or runs,
//! then the shell puts them back: what each held waits in a spare
//! descriptor, kept out of children, on a stack (`saves`). A process has
//! NDESC (81) descriptors, so redirections nest only so deep.
//!
//! A command's status is a program's exit code, 128 and the signal for
//! one a signal ended, 255 for a fault, a built-in's own, 127 or 126 for
//! a program not found or not started, and 1 for a command the shell
//! could not start (a redirection's file); a pipeline's is its last
//! command's, negated by !.

use trystd::env;
use trystd::fs::{self, OpenOptions};
use trynum::Word;
use trystd::prelude::*;
use trystd::process::{self, Child};
use trystd::{console, os, sys};

use crate::Shell;
use crate::builtin::{self, Builtin};
use crate::expand::{Arg, assignment};
use crate::fail;
use crate::glob;
use crate::lex::{Redir, Tok};
use crate::out::Out;
use crate::parse::{Command, Item, List, Node, Pipeline, Redirect};

/// Statuses of commands that never ran, as Unix shells give them.
pub const NOT_FOUND: Word = Word::new(127);
pub const NOT_STARTED: Word = Word::new(126);
/// The status of a command the shell stopped before it ran.
pub const FAILED: Word = Word::ONE;

/// Programs of the kernel image the shell starts by number (shell.s);
/// everything else is on the disk.
pub const PROGRAMS: &[(&[u8], Word)] = &[(b"pingpong", Word::new(3))];

/// What breaks the run of a list: break N, continue N, return.
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Flow {
    Break(usize),
    Continue(usize),
    Return,
}

/// Something that runs in the shell, waiting for the programs of its
/// pipeline to start.
enum Job<'a> {
    Builtin(Builtin, Vec<Arg>, Vec<(Vec<u8>, Vec<u8>)>, &'a [Redirect]),
    Function(Box<Command>, Vec<Arg>, &'a [Redirect]),
    Compound(&'a Command),
}

/// What starting a command came to.
enum Started<'a> {
    Program(Child),
    Shell(Job<'a>),
    /// Assignments or redirections alone, done: their status.
    Done(Word),
}

/// It has been said why a command did not start; the status it leaves.
pub struct Stop(pub Word);

/// A job: a pipeline's programs, running in the background or stopped.
pub struct JobEntry {
    /// Its number, %N; 0 until it has one.
    pub id: Word,
    /// The process group its programs are in, with job control.
    pub pgrp: Option<Word>,
    pub children: Vec<Child>,
    /// How many of its programs (in order) have been waited for.
    pub done: usize,
    pub text: Vec<u8>,
    pub stopped: bool,
    /// The signal that stopped it last.
    pub stopsig: Word,
}

impl Shell {
    /// Run a list: each and-or list in turn, until break, continue or
    /// return. Its status, the last one's.
    pub fn run_list(&mut self, list: &List) -> Word {
        for item in list {
            if self.flow.is_some() {
                break;
            }
            self.status = self.run_item(item);
        }
        self.status
    }

    fn run_item(&mut self, item: &Item) -> Word {
        if item.background {
            if !item.rest.is_empty() || item.first.bang {
                Out::err().b(b"sh: only a pipeline of programs runs in the background").nl();
                return FAILED;
            }
            return self.pipeline(&item.first.cmds, true);
        }
        let mut status = self.run_pipeline(&item.first, !item.rest.is_empty());
        for (k, (and, p)) in item.rest.iter().enumerate() {
            if self.flow.is_some() {
                break;
            }
            if *and == (status == Word::ZERO) {
                self.status = status;
                status = self.run_pipeline(p, k + 1 < item.rest.len());
            }
        }
        status
    }

    /// A pipeline whose status the caller tests (&&, ||, !) does not say
    /// how its programs ended.
    fn run_pipeline(&mut self, p: &Pipeline, tested: bool) -> Word {
        let tested = tested || p.bang;
        self.testing += usize::from(tested);
        let status = self.pipeline(&p.cmds, false);
        self.testing -= usize::from(tested);
        if p.bang { Word::from((status == Word::ZERO) as u8) } else { status }
    }

    /// Run the commands of a pipeline; in the background, its programs
    /// are left running as a job.
    fn pipeline(&mut self, cmds: &[Command], background: bool) -> Word {
        let mark = self.saves.len();
        let mut children: Vec<Option<Child>> = Vec::new();
        // With job control, the job's programs are a group of their own
        // from their first instruction (sh/run.rs: started).
        let monitor = self.interactive;
        if monitor {
            self.set_child_group(process::Group::New, !background);
        }
        let r = self.stages(cmds, background, &mut children);
        if monitor {
            self.set_child_group(process::Group::Same, false);
        }
        self.release();
        self.restore_to(mark);
        // Only a pipeline of more than one command makes pipes; a single
        // command's descriptors are put back by restore_to.
        if cmds.len() > 1 {
            self.close_strays();
        }
        self.finish(cmds, background, monitor, r, children)
    }

    /// The rest of `pipeline`, once its commands have run or started:
    /// the job it makes, waited for or left in the background. Not
    /// inlined: a function's call runs inside `pipeline` (stages), so its
    /// frame is on the stack once per compound command a call nests
    /// through, and this part's locals would make it several times larger
    /// (tests/test_shell_scripting.py, the nesting limit).
    #[inline(never)]
    fn finish(
        &mut self,
        cmds: &[Command],
        background: bool,
        monitor: bool,
        r: Result<Option<Word>, Stop>,
        children: Vec<Option<Child>>,
    ) -> Word {
        let last_ran = children.last().is_some_and(|c| c.is_some());
        let started: Vec<Child> = children.into_iter().flatten().collect();
        let pgrp = if monitor { started.first().map(|c| c.id_w()) } else { None };
        let job = JobEntry {
            id: Word::ZERO,
            pgrp,
            children: started,
            done: 0,
            text: describe(cmds),
            stopped: false,
            stopsig: sys::word::SIGTSTP,
        };
        if background {
            if let Some(last) = job.children.last() {
                self.last_bg = Some(last.id_w());
                let id = self.next_job_id();
                if self.interactive {
                    Out::err().c(b'[').n(id).b(b"] ").n(last.id_w()).nl();
                }
                self.jobs.push(JobEntry { id, ..job });
            }
            return match r {
                Err(Stop(status)) => status,
                Ok(_) => Word::ZERO,
            };
        }
        let status = if job.children.is_empty() { Word::ZERO } else { self.wait_job(job, false) };
        match r {
            Err(Stop(s)) => s,
            Ok(Some(s)) => s, // the last command ran in the shell
            // A stopped job's status, else the last program's
            Ok(None) if last_ran || status > SIGNALLED => status,
            Ok(None) => Word::ZERO,
        }
    }

    /// Start every command of a pipeline, each program into `children`;
    /// the status of the last if it ran in the shell.
    fn stages<'a>(
        &mut self,
        cmds: &'a [Command],
        background: bool,
        children: &mut Vec<Option<Child>>,
    ) -> Result<Option<Word>, Stop> {
        let n = cmds.len();
        if n == 1 {
            return match self.start(&cmds[0])? {
                Started::Program(child) => {
                    self.started(&child);
                    children.push(Some(child));
                    Ok(None)
                }
                Started::Shell(job) => {
                    if background {
                        return say(b"sh: only programs run in the background");
                    }
                    Ok(Some(self.run_job(job)))
                }
                Started::Done(status) => Ok(Some(status)),
            };
        }
        self.stages_many(cmds, background, children)
    }

    /// `stages` for a pipeline of two commands or more. Not inlined, for
    /// `finish`'s reason: a single command, a function's call among them,
    /// runs in `stages` without this part's frame.
    #[inline(never)]
    fn stages_many<'a>(
        &mut self,
        cmds: &'a [Command],
        background: bool,
        children: &mut Vec<Option<Child>>,
    ) -> Result<Option<Word>, Stop> {
        let n = cmds.len();
        // The shell's standard input and output, which the first and
        // last commands get.
        let mark = self.saves.len();
        self.save_fd(sys::word::STDIN)?;
        self.save_fd(sys::word::STDOUT)?;
        let (shell_in, shell_out) = (self.saves[mark].1, self.saves[mark + 1].1);
        let mut read_end: Option<Word> = None;
        let mut parked: Option<(Job<'a>, Word, Word)> = None;
        let mut last_shell = false;
        let r = (|| {
            for (k, cmd) in cmds.iter().enumerate() {
                match read_end.take() {
                    Some(r) => {
                        let _ = fs::dup2_w(r, sys::word::STDIN);
                        fs::close_w(r);
                    }
                    None => put(shell_in, sys::word::STDIN),
                }
                if k + 1 == n {
                    put(shell_out, sys::word::STDOUT);
                } else {
                    let (r, w) = match process::pipe() {
                        Ok(ends) => ends,
                        Err(e) => {
                            Out::err().b(b"sh: cannot make a pipe: ").code(&e).nl();
                            return Err(Stop(FAILED));
                        }
                    };
                    // The writer must not hold the read end.
                    let _ = r.set_inherit(false);
                    let _ = fs::dup2_w(w.raw_w(), sys::word::STDOUT);
                    read_end = Some(r.into_raw_w());
                }
                match self.start(cmd)? {
                    Started::Program(child) => {
                        self.started(&child);
                        children.push(Some(child));
                    }
                    Started::Shell(job) => {
                        if background {
                            return say(b"sh: only programs run in the background");
                        }
                        if parked.is_some() {
                            return say(b"sh: one built-in to a pipeline");
                        }
                        let into = spare().ok_or_else(too_many)?;
                        park(sys::word::STDIN, into);
                        let out = spare().ok_or_else(too_many)?;
                        park(sys::word::STDOUT, out);
                        parked = Some((job, into, out));
                        last_shell = k + 1 == n;
                        children.push(None);
                    }
                    Started::Done(_) => children.push(None),
                }
            }
            Ok(())
        })();
        if let Some(r) = read_end {
            fs::close_w(r);
        }
        if let Err(stop) = r {
            if let Some((_, i, o)) = parked {
                fs::close_w(i);
                fs::close_w(o);
            }
            return Err(stop);
        }
        if let Some((job, into, out)) = parked {
            self.release();
            self.set_child_group(process::Group::Same, false);
            let _ = fs::dup2_w(into, sys::word::STDIN);
            let _ = fs::dup2_w(out, sys::word::STDOUT);
            fs::close_w(into);
            fs::close_w(out);
            let status = self.run_job(job);
            if last_shell {
                return Ok(Some(status));
            }
        }
        Ok(None)
    }

    /// Start a command: a program it starts, or what runs in the shell,
    /// left to the caller to run.
    fn start<'a>(&mut self, cmd: &'a Command) -> Result<Started<'a>, Stop> {
        match &cmd.node {
            Node::Simple(words) => self.simple(words, &cmd.redirs),
            Node::Function(name, body) => {
                self.functions.retain(|(n, _)| n != name);
                self.functions.push((name.clone(), body.clone()));
                Ok(Started::Done(Word::ZERO))
            }
            _ => Ok(Started::Shell(Job::Compound(cmd))),
        }
    }

    /// A simple command: assignments, then its words expanded, then a
    /// built-in or function (to run in the shell), or a program, started
    /// with the command's redirections and assignments.
    fn simple<'a>(&mut self, words: &[Tok], redirs: &'a [Redirect]) -> Result<Started<'a>, Stop> {
        let mut assigns = Vec::new();
        let mut rest = words.iter().peekable();
        while let Some((name, value)) = rest.peek().and_then(|w| assignment(&w.text)) {
            assigns.push((name.to_vec(), self.expand_one(value)));
            rest.next();
        }
        let mut args: Vec<Arg> = Vec::new();
        for w in rest {
            for (k, text) in self.expand(&w.text).into_iter().enumerate() {
                // The spaces typed before the word, or one between the
                // arguments a value split into.
                let gap = if args.is_empty() { 0 } else if k == 0 { w.gap.max(1) } else { 1 };
                args.push(Arg { text, gap });
            }
        }
        let Some(name) = args.first().map(|a| a.text.clone()) else {
            // Redirections alone make their files; assignments set the
            // shell's variables.
            let mark = self.saves.len();
            let r = self.redirect_all(redirs);
            self.restore_to(mark);
            r?;
            for (name, value) in &assigns {
                if !self.vars.set(name, value) {
                    return Err(Stop(FAILED));
                }
            }
            return Ok(Started::Done(Word::ZERO));
        };
        if let Some(body) = self.function(&name) {
            return Ok(Started::Shell(Job::Function(body, args, redirs)));
        }
        // ls with an option (ls -l) is /bin/ls's: the built-in knows none.
        let option = name == b"ls" && args.get(1).is_some_and(|a| a.text.first() == Some(&b'-'));
        if let Some(f) = builtin::find(&name).filter(|_| !option) {
            return Ok(Started::Shell(Job::Builtin(f, args, assigns, redirs)));
        }
        let mark = self.saves.len();
        if let Err(stop) = self.redirect_all(redirs) {
            self.restore_to(mark);
            return Err(stop);
        }
        let old = set_env(&assigns);
        let started = self.spawn(&name, &args);
        restore_env(old);
        self.restore_to(mark);
        match started {
            Ok(child) => Ok(Started::Program(child)),
            Err(e) => {
                let mut out = Out::err();
                match e.raw_os_error().unwrap_or(0) {
                    sys::E_NOEXEC => out.b(b"sh: not a program: ").b(&name),
                    sys::E_NOENT
                    | sys::E_NOTDIR
                    | sys::E_NOFS
                    | sys::E_NOPROC
                    | sys::E_NAMETOOLONG => out.b(b"sh: no such program: ").b(&name),
                    sys::E_2BIG => out.b(b"sh: the environment is too large for ").b(&name),
                    sys::E_ACCES => out.b(b"sh: ").b(&name).b(b": permission denied"),
                    _ => out.b(b"sh: cannot start it: ").code(&e),
                };
                out.nl();
                Err(Stop(if matches!(e.raw_os_error(), Some(sys::E_NOEXEC | sys::E_ACCES)) { NOT_STARTED } else { NOT_FOUND }))
            }
        }
    }

    /// Function `name`'s body, a copy: one that is running outlives its
    /// redefinition.
    pub fn function(&self, name: &[u8]) -> Option<Box<Command>> {
        self.functions.iter().find(|(n, _)| n == name).map(|(_, b)| b.clone())
    }

    /// Run what runs in the shell, with its redirections meanwhile.
    fn run_job(&mut self, job: Job) -> Word {
        let mark = self.saves.len();
        let redirs = match &job {
            Job::Builtin(_, _, _, r) | Job::Function(_, _, r) => *r,
            Job::Compound(cmd) => &cmd.redirs[..],
        };
        if let Err(Stop(status)) = self.redirect_all(redirs) {
            self.restore_to(mark);
            return status;
        }
        let status = match job {
            Job::Builtin(f, args, assigns, _) => {
                let old = set_env(&assigns);
                let status = f(self, &args);
                restore_env(old);
                status
            }
            Job::Function(body, args, _) => self.call(&body, &args),
            Job::Compound(cmd) => self.compound(&cmd.node),
        };
        self.restore_to(mark);
        status
    }

    /// Call a function: its arguments are the positional parameters
    /// while it runs, and return ends it.
    pub fn call(&mut self, body: &Command, args: &[Arg]) -> Word {
        if self.depth >= MAX_DEPTH {
            Out::err().b(b"sh: functions call each other too deep").nl();
            return FAILED;
        }
        let params = args[1..].iter().map(|a| a.text.clone()).collect();
        let saved = core::mem::replace(&mut self.params, params);
        self.depth += 1;
        let status = match &body.node {
            Node::Simple(_) | Node::Function(..) => FAILED,
            _ => {
                let mark = self.saves.len();
                match self.redirect_all(&body.redirs) {
                    Ok(()) => {
                        let s = self.compound(&body.node);
                        self.restore_to(mark);
                        s
                    }
                    Err(Stop(s)) => {
                        self.restore_to(mark);
                        s
                    }
                }
            }
        };
        self.depth -= 1;
        self.params = saved;
        if self.flow == Some(Flow::Return) {
            self.flow = None;
        }
        status
    }

    fn compound(&mut self, node: &Node) -> Word {
        match node {
            Node::If(arms, els) => {
                for (cond, body) in arms {
                    let s = self.condition(cond);
                    if self.flow.is_some() {
                        return s;
                    }
                    if s == Word::ZERO {
                        return self.run_list(body);
                    }
                }
                match els {
                    Some(body) => self.run_list(body),
                    None => Word::ZERO,
                }
            }
            Node::Loop(until, cond, body) => {
                let mut status = Word::ZERO;
                loop {
                    let s = self.condition(cond);
                    if self.flow.is_some() || (s == Word::ZERO) == *until {
                        break;
                    }
                    status = self.run_list(body);
                    if self.loop_flow() {
                        break;
                    }
                }
                status
            }
            Node::For(name, words, body) => {
                let values: Vec<Vec<u8>> = match words {
                    Some(words) => {
                        let mut v = Vec::new();
                        for w in words {
                            v.extend(self.expand(&w.text));
                        }
                        v
                    }
                    None => self.params.clone(),
                };
                let mut status = Word::ZERO;
                for v in values {
                    if !self.vars.set(name, &v) {
                        return FAILED;
                    }
                    status = self.run_list(body);
                    if self.loop_flow() {
                        break;
                    }
                }
                status
            }
            Node::Case(word, arms) => {
                let w = self.expand_one(&word.text);
                for (patterns, body) in arms {
                    for p in patterns {
                        let (pat, quoted) = self.expand_quoted(&p.text);
                        if glob::matches(&pat, &quoted, &w) {
                            return self.run_list(body);
                        }
                    }
                }
                Word::ZERO
            }
            Node::Group(list) => self.run_list(list),
            Node::Simple(_) | Node::Function(..) => FAILED,
        }
    }

    /// An if's or a loop's condition, whose status is tested.
    fn condition(&mut self, cond: &List) -> Word {
        self.testing += 1;
        let s = self.run_list(cond);
        self.testing -= 1;
        s
    }

    /// After a loop's body: whether break or continue ends this loop,
    /// taking off what this loop answers for.
    fn loop_flow(&mut self) -> bool {
        match self.flow {
            Some(Flow::Break(n)) => {
                self.flow = (n > 1).then(|| Flow::Break(n - 1));
                true
            }
            Some(Flow::Continue(n)) => {
                if n > 1 {
                    self.flow = Some(Flow::Continue(n - 1));
                    true
                } else {
                    self.flow = None;
                    false
                }
            }
            Some(Flow::Return) => true,
            None => false,
        }
    }

    // --- redirections ------------------------------------------------------------

    fn redirect_all(&mut self, redirs: &[Redirect]) -> Result<(), Stop> {
        for r in redirs {
            self.redirect(r)?;
        }
        Ok(())
    }

    /// Point descriptor r.fd where `r` says, keeping what it held.
    fn redirect(&mut self, r: &Redirect) -> Result<(), Stop> {
        let fd = r.fd;
        if !(Word::ZERO..=sys::word::STDERR).contains(&fd) {
            return say(b"sh: only descriptors 0 to 2 can be redirected");
        }
        if r.how == Redir::Dup {
            let from = Word::from(r.target.text[0] - b'0');
            if from == fd {
                return Ok(());
            }
            if !(Word::ZERO..=sys::word::STDERR).contains(&from) || !fs::is_open_w(from) {
                Out::err().b(b"sh: ").n(from).b(b": not an open descriptor").nl();
                return Err(Stop(FAILED));
            }
            self.save_fd(fd)?;
            let _ = fs::dup2_w(from, fd);
            return Ok(());
        }
        let opens = match r.how {
            Redir::In => OpenOptions::new().read(true).clone(),
            Redir::Out => OpenOptions::new().write(true).create(true).truncate(true).clone(),
            _ => OpenOptions::new().write(true).create(true).append(true).clone(),
        };
        let mut paths = self.expand(&r.target.text);
        if paths.len() != 1 {
            return say(b"sh: which file?");
        }
        let path = paths.pop().unwrap_or_default();
        self.save_fd(fd)?;
        let file = match opens.open(&path) {
            Ok(file) => file.into_fd(),
            Err(e) => {
                fail(&path, &e);
                return Err(Stop(FAILED));
            }
        };
        if file.raw_w() == fd {
            file.into_raw_w(); // it came there itself: keep it open
        } else {
            let _ = fs::dup2_w(file.raw_w(), fd);
        }
        Ok(())
    }

    /// Keep what descriptor `fd` holds in a spare one, out of children,
    /// to put back with `restore_to`; once per descriptor per command.
    pub fn save_fd(&mut self, fd: Word) -> Result<(), Stop> {
        if !fs::is_open_w(fd) {
            self.saves.push((fd, None));
            return Ok(());
        }
        let Some(copy) = spare() else {
            return Err(too_many());
        };
        park(fd, copy);
        self.saves.push((fd, Some(copy)));
        Ok(())
    }

    /// Put back every descriptor saved since `mark`, last first.
    pub fn restore_to(&mut self, mark: usize) {
        while self.saves.len() > mark {
            let Some((fd, copy)) = self.saves.pop() else { break };
            fs::close_w(fd);
            if let Some(c) = copy {
                let _ = fs::dup2_w(c, fd);
                fs::close_w(c);
            }
        }
    }

    /// Close whatever a pipeline that stopped partway left open, so that
    /// its programs see their pipes end: every descriptor past 2 that
    /// holds nothing saved.
    fn close_strays(&mut self) {
        for fd in past_stderr() {
            if !self.saves.iter().any(|&(_, c)| c == Some(fd)) {
                fs::close_w(fd);
            }
        }
    }

    // --- programs ----------------------------------------------------------------

    /// Start program `name`: one of the image's, a path, or a file in
    /// one of $PATH's directories, the first that has it. A file that
    /// starts with #! runs the program it names, with the file's path.
    fn spawn(&self, name: &[u8], args: &[Arg]) -> io::Result<Child> {
        if let Some(&(_, number)) = PROGRAMS.iter().find(|&&(p, _)| p == name) {
            return process::spawn_image_w(number);
        }
        let mut block = Vec::new();
        for a in args {
            block.extend_from_slice(&a.text);
            block.push(0);
        }
        if name.contains(&b'/') {
            return spawn_file(name, &block, args);
        }
        let path = self.vars.get(b"PATH").unwrap_or(crate::vars::PATH);
        let mut last = io::Error::from_raw_w(sys::word::E_NOENT);
        for dir in path.split(|&c| c == b':') {
            let mut file = if dir.is_empty() { b".".to_vec() } else { dir.to_vec() };
            file.push(b'/');
            file.extend_from_slice(name);
            match spawn_file(&file, &block, args) {
                Ok(child) => return Ok(child),
                Err(e) => match e.raw_os_error() {
                    // Not in this one: try the next.
                    Some(sys::E_NOENT | sys::E_NOTDIR | sys::E_NAMETOOLONG) => last = e,
                    _ => return Err(e),
                },
            }
        }
        Err(last)
    }

    /// The console is the shell's, at its prompt: its group's, with
    /// Ctrl-C and Ctrl-Z as keys. Only a shell with job control, whose
    /// input is the console, takes it.
    pub fn take_console(&self) {
        if self.interactive && crate::on_console() {
            let _ = console::set_foreground_keys_w(process::id_w());
        }
    }

    /// Choose the group the shell's next children join, and whether
    /// they start stopped.
    pub fn set_child_group(&mut self, g: process::Group, held: bool) {
        if (g, held) != self.child_group {
            self.child_group = (g, held);
            let _ = process::set_children_group(g, held);
        }
    }

    /// A program of a pipeline has started: the first, with job control,
    /// leads the job's new group, which the rest then join.
    fn started(&mut self, child: &Child) {
        let (g, held) = self.child_group;
        if g == process::Group::New {
            if let Some(of) = process::Group::of_w(child.id_w()) {
                self.set_child_group(of, held);
            }
            if held {
                self.held = Some(child.id_w());
            }
        }
    }

    /// A foreground job's programs have started, stopped: give their
    /// group the console, then set them going. Before anything of the
    /// shell's own runs in the pipeline, since it may read from them.
    fn release(&mut self) {
        if let Some(g) = self.held.take() {
            if crate::on_console() {
                let _ = console::set_foreground_w(Some(g));
            }
            let _ = process::release_group_w(g);
        }
    }

    /// Wait for the programs of a job in the foreground (giving its
    /// group the console, with job control), saying how each that did
    /// not exit with 0 ended (but for a status that is tested, or in a
    /// script, only a fault or a signal): on standard error, since it is
    /// about the program, not its output. One that stops stops the job,
    /// which goes on the jobs list. With `cont`, the job was stopped
    /// (fg): it is sent SIGCONT once it has the console. The status of
    /// the last program, or 128 and the signal that stopped it.
    pub fn wait_job(&mut self, mut job: JobEntry, cont: bool) -> Word {
        let console = self.interactive && crate::on_console();
        if console && let Some(g) = job.pgrp {
            let _ = console::set_foreground_w(Some(g));
        }
        if cont {
            signal_job(&mut job, sys::word::SIGCONT);
            job.stopped = false;
        }
        let n = job.children.len();
        let mut status = Word::ZERO;
        let mut stop = None;
        while job.done < n {
            let child = &mut job.children[job.done];
            let r = if self.interactive { child.wait_or_stop() } else { child.wait() };
            let last = job.done + 1 == n;
            match r {
                Ok(s) if s.stopped_w().is_some() => {
                    stop = s.stopped_w();
                    break;
                }
                Ok(s) => {
                    let code = self.report(&s);
                    if last {
                        status = code;
                    }
                }
                Err(_) if last => status = FAILED,
                Err(_) => {}
            }
            job.done += 1;
        }
        // The console is the shell's again before another program can
        // have this one's number.
        if console {
            self.take_console();
        }
        let Some(sig) = stop else { return status };
        job.stopped = true;
        job.stopsig = sig;
        if job.id == Word::ZERO {
            job.id = self.next_job_id();
        }
        Out::err().b(b"\n[").n(job.id).b(b"]+ stopped  ").b(&job.text).nl();
        self.jobs.push(job); // the current job now
        SIGNALLED + sig
    }

    fn next_job_id(&self) -> Word {
        self.jobs.iter().map(|j| j.id).max().unwrap_or(Word::ZERO) + Word::ONE
    }

    /// Say how a program ended, if there is something to say: its
    /// status.
    fn report(&self, status: &process::ExitStatus) -> Word {
        let (code, said) = describe_status(status);
        if let Some(said) = said {
            let quiet = self.testing > 0 || (!self.interactive && status.code_w().is_some());
            if !quiet {
                Out::err().b(b"sh: ").b(&said).nl();
            }
        }
        code
    }

    /// Say which jobs have ended, and forget them, and which have
    /// stopped or gone on since the shell last looked: before a prompt,
    /// and for `jobs`. The process table says so without waiting.
    pub fn check_jobs(&mut self) {
        let mut k = 0;
        while k < self.jobs.len() {
            let job = &mut self.jobs[k];
            let left = &job.children[job.done..];
            let state = |c: &Child| os::process_w(c.id_w()).map(|p| p.state);
            let ended = left.iter().all(|c| state(c).is_none_or(|s| s == os::State::Zombie));
            if !ended {
                let stopped = left.iter().any(|c| state(c) == Some(os::State::Stopped));
                if stopped && !job.stopped {
                    Out::err().c(b'[').n(job.id).b(b"] stopped  ").b(&job.text).nl();
                }
                job.stopped = stopped;
                k += 1;
                continue;
            }
            let mut job = self.jobs.remove(k);
            let status = job.children.iter_mut().map(|c| c.wait()).last();
            let mut out = Out::err();
            out.c(b'[').n(job.id).b(b"] ");
            match status {
                Some(Ok(s)) if s.success() => out.b(b"done  "),
                Some(Ok(s)) => {
                    let (code, _) = describe_status(&s);
                    out.b(b"exit ").n(code).b(b"  ")
                }
                _ => out.b(b"done  "),
            };
            out.b(&job.text).nl();
        }
    }

    /// The job a job spec names: %N or N its number, %% %+ or % (or
    /// none) the current one, the last to stop or start, %- the one
    /// before, and %TEXT the last whose command starts with TEXT. Its
    /// place in the list.
    pub fn find_job(&self, spec: Option<&[u8]>) -> Option<usize> {
        let n = self.jobs.len();
        let spec = spec.unwrap_or(b"%");
        let s = spec.strip_prefix(b"%").unwrap_or(spec);
        match s {
            b"" | b"%" | b"+" => n.checked_sub(1),
            b"-" => n.checked_sub(2),
            _ => match builtin::parse_number(s) {
                Some(id) => self.jobs.iter().position(|j| j.id == id),
                None if spec.starts_with(b"%") => self.jobs.iter().rposition(|j| j.text.starts_with(s)),
                None => None,
            },
        }
    }

    /// Wait for background job `id`, or every one that is running: the
    /// last one's status. A job that stops meanwhile (it read the
    /// console) is waited for no longer: 128 and the signal.
    pub fn wait_jobs(&mut self, which: Option<WaitFor>) -> Word {
        let mut status = Word::ZERO;
        let mut k = 0;
        let mut found = which.is_none();
        while k < self.jobs.len() {
            let hit = match which {
                None => !self.jobs[k].stopped,
                Some(WaitFor::Job(at)) => k == at,
                Some(WaitFor::Pid(pid)) => self.jobs[k].children.iter().any(|c| c.id_w() == pid),
            };
            if !hit {
                k += 1;
                continue;
            }
            found = true;
            let interactive = self.interactive;
            let job = &mut self.jobs[k];
            if job.stopped {
                // It would never end: as if it had stopped meanwhile.
                status = SIGNALLED + job.stopsig;
                k += 1;
                continue;
            }
            let mut stopped = None;
            while job.done < job.children.len() {
                let c = &mut job.children[job.done];
                let r = if interactive { c.wait_or_stop() } else { c.wait() };
                match r {
                    Ok(s) if s.stopped_w().is_some() => {
                        stopped = s.stopped_w();
                        break;
                    }
                    Ok(s) => status = describe_status(&s).0,
                    Err(_) => {}
                }
                job.done += 1;
            }
            if let Some(sig) = stopped {
                if !job.stopped {
                    Out::err().c(b'[').n(job.id).b(b"] stopped  ").b(&job.text).nl();
                }
                job.stopped = true;
                job.stopsig = sig;
                status = SIGNALLED + sig;
                k += 1;
                continue;
            }
            self.jobs.remove(k);
        }
        if !found {
            return NOT_FOUND;
        }
        status
    }
}

/// Send each program of a job signal `sig`: its group, if it has one.
pub fn signal_job(job: &mut JobEntry, sig: Word) {
    if let Some(g) = job.pgrp {
        let _ = trystd::signal::kill_group_w(g, sig);
        return;
    }
    let done = job.done;
    for c in job.children[done..].iter_mut() {
        let _ = c.signal_w(sig);
    }
}

/// What `wait` waits for: a job (its place in the list) or a process
/// number.
#[derive(Clone, Copy)]
pub enum WaitFor {
    Job(usize),
    Pid(Word),
}

/// How deep functions may call each other: each call takes stack.
pub const MAX_DEPTH: usize = 40;

/// A status past this one is 128 and a signal: one ended or stopped the
/// program.
const SIGNALLED: Word = Word::new(128);

/// A status as a number, and what to say about it, if anything.
fn describe_status(status: &process::ExitStatus) -> (Word, Option<Vec<u8>>) {
    let num = crate::expand::number;
    if let Some(code) = status.code_w() {
        let said = (code != Word::ZERO).then(|| [&b"exit "[..], &num(code)].concat());
        return (code, said);
    }
    if let Some(cause) = status.fault_w() {
        return (Word::new(255), Some([&b"fault "[..], &num(cause)].concat()));
    }
    let sig = status.signal_w().unwrap_or(sys::word::SIGKILL);
    // A writer whose reader left: as Unix shells, nothing to say.
    (SIGNALLED + sig, (sig != sys::word::SIGPIPE).then(|| b"killed".to_vec()))
}

/// A pipeline's words as typed, for `jobs`.
fn describe(cmds: &[Command]) -> Vec<u8> {
    let mut text = Vec::new();
    for (k, cmd) in cmds.iter().enumerate() {
        if k > 0 {
            text.extend_from_slice(b" | ");
        }
        if let Node::Simple(words) = &cmd.node {
            for (j, w) in words.iter().enumerate() {
                if j > 0 {
                    text.push(b' ');
                }
                text.extend_from_slice(&w.text);
            }
        }
    }
    text
}

/// Start the program file at `path`; one that starts with #! by the
/// program its first line names, given the file's path and arguments.
fn spawn_file(path: &[u8], block: &[u8], args: &[Arg]) -> io::Result<Child> {
    let e = match process::spawn_file(path, block) {
        Ok(child) => return Ok(child),
        Err(e) => e,
    };
    if e.raw_os_error() != Some(sys::E_NOEXEC) {
        return Err(e);
    }
    let mut head = [0u8; 81];
    let n = fs::File::open(path).and_then(|mut f| f.read(&mut head)).unwrap_or(0);
    let Some(line) = head[..n].strip_prefix(b"#!") else { return Err(e) };
    let line = &line[..line.iter().position(|&c| c == b'\n').unwrap_or(line.len())];
    let mut words = line.split(|&c| c == b' ' || c == b'\t').filter(|w| !w.is_empty());
    let Some(interp) = words.next() else { return Err(e) };
    let mut b = Vec::new();
    for w in core::iter::once(interp).chain(words.next()).chain(core::iter::once(path)) {
        b.extend_from_slice(w);
        b.push(0);
    }
    for a in &args[1..] {
        b.extend_from_slice(&a.text);
        b.push(0);
    }
    process::spawn_file(interp, &b)
}

/// Put assignments in the environment: what each name had, to go back.
pub fn set_env(assigns: &[(Vec<u8>, Vec<u8>)]) -> Vec<(Vec<u8>, Option<Vec<u8>>)> {
    let mut old = Vec::new();
    for (name, value) in assigns {
        old.push((name.clone(), env::var_bytes(name)));
        if let Err(e) = env::set_var(name, value) {
            fail(name, &e);
        }
    }
    old
}

/// Take back what `set_env` did, last first.
pub fn restore_env(old: Vec<(Vec<u8>, Option<Vec<u8>>)>) {
    for (name, value) in old.into_iter().rev() {
        let _ = match value {
            Some(v) => env::set_var(&name, &v),
            None => env::remove_var(&name),
        };
    }
}

fn say<T>(what: &[u8]) -> Result<T, Stop> {
    Out::err().b(what).nl();
    Err(Stop(FAILED))
}

fn too_many() -> Stop {
    Out::err().b(b"sh: no descriptor left to redirect with").nl();
    Stop(FAILED)
}

/// The descriptors past standard error, lowest first.
fn past_stderr() -> impl DoubleEndedIterator<Item = Word> {
    (sys::index::STDERR + 1..sys::index::NDESC).map(sys::len_w)
}

/// The highest descriptor past 2 that holds nothing.
fn spare() -> Option<Word> {
    past_stderr().rev().find(|&fd| !fs::is_open_w(fd))
}

/// Copy descriptor `fd` to `to`, kept out of children.
fn park(fd: Word, to: Word) {
    if fs::dup2_w(fd, to).is_ok() {
        let _ = fs::set_inherit_w(to, false);
    }
}

/// Point descriptor `fd` at what `copy` holds, or close it for none.
fn put(copy: Option<Word>, fd: Word) {
    match copy {
        Some(c) => {
            let _ = fs::dup2_w(c, fd);
        }
        None => fs::close_w(fd),
    }
}
