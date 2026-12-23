// Running what the parser made: lists, and-or lists, pipelines and
// commands.
//
// A pipeline's commands are joined by pipes (the pipe server's): each
// one's standard output is the next one's standard input. Every program
// of a pipeline starts before the shell waits for any, so they run side
// by side, and the shell keeps its end of each pipe out of the children
// (FD_NOINHERIT), so that a reader sees the end once its writer has
// gone. What runs in the shell itself (a built-in, a function, a
// compound command) takes one place in a pipeline and runs once every
// program has started, since two would wait for each other; with no
// fork, it cannot run in the background either.
//
// A command's status is a program's exit code, 128 and the signal for
// one a signal ended, 255 for a fault, a built-in's own, 127 or 126 for
// a program not found or not started, and 1 for a command the shell
// could not start (a redirection's file); a pipeline's is its last
// command's, negated by !.
//
// `src` is everywhere the text the tree's tokens are places in, and an
// Err the status of a command that did not start, the reason having been
// said.

use builtins;
use builtins::Args;
use expand::assignment;
use expand::expand;
use expand::expand_one;
use expand::expand_quoted;
use glob;
use jobs::Child;
use jobs::Job;
use jobs::SIGNALLED;
use jobs::next_id;
use jobs::release;
use jobs::set_child_group;
use jobs::started;
use jobs::wait_job;
use layout::PGRP_NEW;
use layout::PGRP_SAME;
use lex::Tok;
use parse::Command;
use parse::Item;
use parse::Node;
use parse::Pipeline;
use parse::parser;
use programs::Setting;
use programs::exchange;
use programs::not_started;
use programs::start_program;
use redirect::close_strays;
use redirect::park;
use redirect::put;
use redirect::redirect_all;
use redirect::restore_to;
use redirect::save_fd;
use shell::FAILED;
use shell::Flow;
use shell::Function;
use shell::MAX_DEPTH;
use shell::Shell;
use shell::complaint;
use shell::say;
use trystd::fd;
use trystd::io::Out;
use trystd::io::STDERR;
use trystd::io::STDIN;
use trystd::io::STDOUT;

// Something that runs in the shell, waiting for the programs of its
// pipeline to start: a built-in and its assignments, a function, or the
// command itself, a compound one.
enum Work {
    Builtin(Args, Vec[Setting]),
    Function(Args, Function),
    Compound,
}

// What starting a command came to.
enum Started {
    // A program's process number.
    Program(Word),
    Shell(Work),
    // Assignments or redirections alone, done.
    Done,
}

// A pipeline as it starts.
struct Line {
    // Its programs, and whether its last command is one.
    children: Vec[Child],
    last_ran: bool,
    // The read end of the pipe from the last command to the next.
    read_end: Option[Word],
    parked: Option[Parked],
}

// The command of a pipeline that runs in the shell: its place, and the
// spare descriptors that keep its standard input and output.
struct Parked { work: Work, at: Word, input: Word, output: Word }

// Run a list: each and-or list in turn, until break, continue or return.
// Its status, the last one's.
pub fn run_list(inout sh: Shell, src: [Tryte], list: [Item]) -> Word {
    for item in list {
        if sh.flow.is_some() {
            break;
        }
        sh.status = run_item(inout sh, src, item);
    }
    sh.status
}

fn run_item(inout sh: Shell, src: [Tryte], item: Item) -> Word {
    if item.background {
        if !item.rest.is_empty() || item.first.bang {
            say("only a pipeline of programs runs in the background");
            return FAILED;
        }
        return pipeline(inout sh, src, item.first.cmds[..], true);
    }
    let n = item.rest.len();
    let mut status = run_pipeline(inout sh, src, item.first, n > 0);
    for k in 0..n {
        if sh.flow.is_some() {
            break;
        }
        if item.rest[k].and == (status == 0) {
            sh.status = status;
            status = run_pipeline(inout sh, src, item.rest[k].pipeline, k + 1 < n);
        }
    }
    status
}

// A pipeline whose status the caller tests (&&, ||, !) does not say how
// its programs ended.
fn run_pipeline(inout sh: Shell, src: [Tryte], p: Pipeline, tested: bool) -> Word {
    let quiet = if tested || p.bang { 1 } else { 0 };
    sh.testing += quiet;
    let status = pipeline(inout sh, src, p.cmds[..], false);
    sh.testing -= quiet;
    if !p.bang {
        status
    } else if status == 0 {
        1
    } else {
        0
    }
}

// Run the commands of a pipeline; in the background, its programs are left
// running as a job.
fn pipeline(inout sh: Shell, src: [Tryte], cmds: [Command], background: bool) -> Word {
    let mark = sh.saves.len();
    let mut line = Line { children: Vec::new(), last_ran: false, read_end: None, parked: None };
    // With job control, the job's programs are a group of their own from
    // their first instruction (jobs.tst).
    let monitor = sh.interactive;
    if monitor {
        set_child_group(inout sh, PGRP_NEW, !background);
    }
    let r = if cmds.len() == 1 {
        single(inout sh, src, cmds[0], background, inout line)
    } else {
        several(inout sh, src, cmds, background, inout line)
    };
    if monitor {
        set_child_group(inout sh, PGRP_SAME, false);
    }
    release(inout sh);
    restore_to(inout sh, mark);
    // Only a pipeline of more than one command makes pipes; a single
    // command's descriptors are put back by restore_to.
    if cmds.len() > 1 {
        close_strays(sh);
    }
    if line.children.is_empty() {
        return match r {
            Ok(status) => status.unwrap_or(0),
            Err(status) => status,
        };
    }
    let group = if monitor { Some(line.children[0].pid) } else { None };
    let last_ran = line.last_ran;
    let job = Job::new(line.children, group, describe(src, cmds));
    if background {
        leave(inout sh, job);
        return if let Err(status) = r { status } else { 0 };
    }
    let status = wait_job(inout sh, job, false);
    match r {
        Err(s) | Ok(Some(s)) => s, // the last command ran in the shell
        // A stopped job's status, else the last program's.
        Ok(None) => if last_ran || status > SIGNALLED { status } else { 0 },
    }
}

// Leave a job running in the background.
fn leave(inout sh: Shell, sink mut job: Job) {
    let last = job.children[job.children.len() - 1].pid;
    sh.last_bg = Some(last);
    job.id = next_id(sh);
    if sh.interactive {
        let mut o = Out::to(STDERR);
        write(inout o, "[{}] {}", job.id, last);
        let _ = o.line();
    }
    sh.jobs.push(job);
}

// Start a pipeline's only command: its status if it ran in the shell.
fn single(
    inout sh: Shell,
    src: [Tryte],
    cmd: Command,
    background: bool,
    inout line: Line,
) -> Result[Option[Word], Word] {
    match start(inout sh, src, cmd)? {
        Started::Program(pid) => {
            add(inout sh, inout line, pid);
            Ok(None)
        }
        Started::Shell(work) => {
            if background {
                say("only programs run in the background");
                return Err(FAILED);
            }
            Ok(Some(run_work(inout sh, src, cmd, work)))
        }
        Started::Done => Ok(Some(0)),
    }
}

// Start two commands or more, then run the one that runs in the shell, if
// there is one: its status if it is the last.
fn several(
    inout sh: Shell,
    src: [Tryte],
    cmds: [Command],
    background: bool,
    inout line: Line,
) -> Result[Option[Word], Word] {
    let r = start_all(inout sh, src, cmds, background, inout line);
    if let Some(end) = line.read_end {
        fd::close(end);
    }
    if let Some(p) = line.parked.take() {
        if r.is_ok() {
            release(inout sh);
            set_child_group(inout sh, PGRP_SAME, false);
            let _ = fd::copy(p.input, STDIN);
            let _ = fd::copy(p.output, STDOUT);
        }
        fd::close(p.input);
        fd::close(p.output);
        r?;
        let at = p.at;
        let status = run_work(inout sh, src, cmds[at], p.work);
        if at + 1 == cmds.len() {
            return Ok(Some(status));
        }
    }
    r?;
    Ok(None)
}

fn start_all(
    inout sh: Shell,
    src: [Tryte],
    cmds: [Command],
    background: bool,
    inout line: Line,
) -> Result[(), Word] {
    // The shell's standard input and output, which the first and last
    // commands get.
    let mark = sh.saves.len();
    save_fd(inout sh, STDIN)?;
    save_fd(inout sh, STDOUT)?;
    for k in 0..cmds.len() {
        match line.read_end.take() {
            Some(end) => {
                let _ = fd::copy(end, STDIN);
                fd::close(end);
            }
            None => put(sh.saves[mark].copy, STDIN),
        }
        if k + 1 == cmds.len() {
            put(sh.saves[mark + 1].copy, STDOUT);
        } else {
            let (input, output) = match fd::pipe() {
                Ok(ends) => ends,
                Err(e) => {
                    let mut o = complaint();
                    write(inout o, "cannot make a pipe: {}", e);
                    let _ = o.line();
                    return Err(FAILED);
                }
            };
            // The writer must not hold the read end.
            let _ = fd::keep(input);
            let _ = fd::copy(output, STDOUT);
            fd::close(output);
            line.read_end = Some(input);
        }
        line.last_ran = false;
        match start(inout sh, src, cmds[k])? {
            Started::Program(pid) => add(inout sh, inout line, pid),
            Started::Shell(work) => {
                if background {
                    say("only programs run in the background");
                    return Err(FAILED);
                }
                if line.parked.is_some() {
                    say("one built-in to a pipeline");
                    return Err(FAILED);
                }
                let input = park(STDIN)?;
                let output = park(STDOUT)?;
                line.parked = Some(Parked { work: work, at: k, input: input, output: output });
            }
            Started::Done => {}
        }
    }
    Ok(())
}

fn add(inout sh: Shell, inout line: Line, pid: Word) {
    started(inout sh, pid);
    line.children.push(Child { pid: pid, end: None });
    line.last_ran = true;
}

// Start a command: a program it starts, or what runs in the shell, left to
// the caller to run.
fn start(inout sh: Shell, src: [Tryte], cmd: Command) -> Result[Started, Word] {
    match cmd.node {
        Node::Simple(words) => simple(inout sh, src, words[..], cmd),
        Node::Function(name, body) => {
            define(inout sh, name.text(src), src, body[..]);
            Ok(Started::Done)
        }
        _ => Ok(Started::Shell(Work::Compound)),
    }
}

// Keep a function: the text its body's tokens are in, and them.
fn define(inout sh: Shell, name: [Tryte], src: [Tryte], body: [Tok]) {
    let base = body[0].start;
    let mut toks = Vec::of(body);
    for inout t in toks[..] {
        t.start -= base;
        t.end -= base;
    }
    sh.functions.retain(fn(f) !f.name[..].same(name));
    sh.functions.push(Function {
        name: Vec::of(name),
        text: Vec::of(src[base..body[body.len() - 1].end]),
        toks: toks,
    });
}

// A simple command: assignments, then its words expanded, then a built-in
// or function (to run in the shell), or a program, started with the
// command's redirections and assignments.
fn simple(inout sh: Shell, src: [Tryte], words: [Tok], cmd: Command) -> Result[Started, Word] {
    let mut settings: Vec[Setting] = Vec::new();
    let mut first = 0;
    while first < words.len() {
        let word = words[first].text(src);
        let eq = match assignment(word) {
            Some(eq) => eq,
            None => break,
        };
        let value = expand_one(inout sh, word[eq + 1..]);
        settings.push(Setting { name: Vec::of(word[..eq]), value: Some(value) });
        first += 1;
    }
    let mut args = Args { words: Vec::new(), gaps: Vec::new() };
    for w in words[first..] {
        // The spaces typed before the word, or one between the arguments a
        // value split into.
        let mut gap = w.gap.max(1);
        expand(inout sh, w.text(src), inout args.words);
        while args.gaps.len() < args.words.len() {
            args.gaps.push(gap);
            gap = 1;
        }
    }
    let mark = sh.saves.len();
    if args.words.is_empty() {
        // Redirections alone make their files; assignments set the shell's
        // variables.
        let r = redirect_all(inout sh, src, cmd.redirs[..]);
        restore_to(inout sh, mark);
        r?;
        for s in settings[..] {
            if let Some(value) = s.value {
                if !sh.vars.set(s.name[..], value[..]) {
                    return Err(FAILED);
                }
            }
        }
        return Ok(Started::Done);
    }
    if let Some(f) = function(sh, args.at(0)) {
        return Ok(Started::Shell(Work::Function(args, f)));
    }
    // ls with an option (ls -l) is /bin/ls's: the built-in knows none.
    let option = args.at(0).same("ls") && args.count() > 1
        && args.at(1).len() > 0 && args.at(1)[0] == '-';
    if !option && builtins::is_builtin(args.at(0)) {
        return Ok(Started::Shell(Work::Builtin(args, settings)));
    }
    let r = redirect_all(inout sh, src, cmd.redirs[..]);
    if let Err(status) = r {
        restore_to(inout sh, mark);
        return Err(status);
    }
    let old = exchange(inout sh.vars.environ, settings);
    let got = start_program(sh.vars, args);
    exchange(inout sh.vars.environ, old);
    restore_to(inout sh, mark);
    // Said once standard error is the shell's again: it may have been a pipe
    // that nothing will read.
    match got {
        Ok(pid) => Ok(Started::Program(pid)),
        Err(e) => Err(not_started(args.at(0), e)),
    }
}

// A copy of function `name`: one that is running outlives its
// redefinition.
fn function(sh: Shell, name: [Tryte]) -> Option[Function] {
    let k = sh.functions[..].position(fn(f) f.name[..].same(name))?;
    Some(Function {
        name: Vec::new(),
        text: Vec::of(sh.functions[k].text[..]),
        toks: Vec::of(sh.functions[k].toks[..]),
    })
}

// Run what runs in the shell, with its redirections meanwhile.
fn run_work(inout sh: Shell, src: [Tryte], cmd: Command, sink work: Work) -> Word {
    let mark = sh.saves.len();
    let status = match redirect_all(inout sh, src, cmd.redirs[..]) {
        Err(status) => status,
        Ok(_) => match work {
            Work::Builtin(args, settings) => {
                let old = exchange(inout sh.vars.environ, settings);
                let status = builtins::call(inout sh, args);
                exchange(inout sh.vars.environ, old);
                status
            }
            Work::Function(args, f) => call(inout sh, f, args),
            Work::Compound => compound(inout sh, src, cmd.node),
        },
    };
    restore_to(inout sh, mark);
    status
}

// Call a function: its arguments are the positional parameters while it
// runs, and return ends it.
fn call(inout sh: Shell, sink mut f: Function, sink mut args: Args) -> Word {
    if sh.depth >= MAX_DEPTH {
        say("functions call each other too deep");
        return FAILED;
    }
    let body = match body_of(inout f) {
        Some(body) => body,
        None => return FAILED, // it was parsed when it was defined
    };
    args.words.remove(0);
    let saved = replace(inout sh.params, args.words);
    sh.depth += 1;
    let status = run_work(inout sh, f.text[..], body, Work::Compound);
    sh.depth -= 1;
    sh.params = saved;
    if sh.flow == Some(Flow::Return) {
        sh.flow = None;
    }
    status
}

fn body_of(inout f: Function) -> Option[Command] {
    let toks = replace(inout f.toks, Vec::new());
    let mut p = parser(f.text[..], toks);
    match p.command() {
        Ok(body) => Some(body),
        Err(_) => None,
    }
}

fn compound(inout sh: Shell, src: [Tryte], node: Node) -> Word {
    match node {
        Node::If(arms, other) => {
            for arm in arms[..] {
                let status = condition(inout sh, src, arm.cond[..]);
                if sh.flow.is_some() {
                    return status;
                }
                if status == 0 {
                    return run_list(inout sh, src, arm.body[..]);
                }
            }
            if other.is_empty() { 0 } else { run_list(inout sh, src, other[..]) }
        }
        Node::Loop(until, cond, body) => {
            let mut status = 0;
            loop {
                let held = condition(inout sh, src, cond[..]) == 0;
                if sh.flow.is_some() || held == until {
                    return status;
                }
                status = run_list(inout sh, src, body[..]);
                if loop_ends(inout sh) {
                    return status;
                }
            }
        }
        Node::For(name, words, body) => {
            let mut values: Vec[Vec[Tryte]] = Vec::new();
            match words {
                Some(words) => for w in words[..] {
                    expand(inout sh, w.text(src), inout values);
                },
                None => for p in sh.params[..] {
                    values.push(Vec::of(p[..]));
                },
            }
            let mut status = 0;
            for v in values[..] {
                if !sh.vars.set(name.text(src), v[..]) {
                    return FAILED;
                }
                status = run_list(inout sh, src, body[..]);
                if loop_ends(inout sh) {
                    break;
                }
            }
            status
        }
        Node::Case(word, choices) => {
            let w = expand_one(inout sh, word.text(src));
            for c in choices[..] {
                for p in c.patterns[..] {
                    let pat = expand_quoted(inout sh, p.text(src));
                    if glob::matches(pat.text[..], pat.quoted[..], w[..]) {
                        return run_list(inout sh, src, c.body[..]);
                    }
                }
            }
            0
        }
        Node::Group(list) => run_list(inout sh, src, list[..]),
        Node::Simple(_) | Node::Function(_, _) => FAILED, // not compound
    }
}

// An if's or a loop's condition, whose status is tested.
fn condition(inout sh: Shell, src: [Tryte], cond: [Item]) -> Word {
    sh.testing += 1;
    let status = run_list(inout sh, src, cond);
    sh.testing -= 1;
    status
}

// After a loop's body: whether break, continue or return ends this loop,
// taking off what this loop answers for.
fn loop_ends(inout sh: Shell) -> bool {
    let (left, ends) = match sh.flow {
        Some(Flow::Break(n)) => (if n > 1 { Some(Flow::Break(n - 1)) } else { None }, true),
        Some(Flow::Continue(n)) => (if n > 1 { Some(Flow::Continue(n - 1)) } else { None }, n > 1),
        Some(Flow::Return) => return true,
        None => return false,
    };
    sh.flow = left;
    ends
}

// A pipeline's words as typed, for `jobs`.
fn describe(src: [Tryte], cmds: [Command]) -> Vec[Tryte] {
    let mut text: Vec[Tryte] = Vec::new();
    for k in 0..cmds.len() {
        if k > 0 {
            text.append(" | ");
        }
        if let Node::Simple(words) = cmds[k].node {
            for j in 0..words.len() {
                if j > 0 {
                    text.push(' ');
                }
                text.append(words[j].text(src));
            }
        }
    }
    text
}
