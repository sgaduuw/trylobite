// The built-ins, by name, and those that steer the shell itself: exit,
// true, false, :, shift, break, continue, return, . and source, eval. The
// others are in files.tst, names.tst, test.tst and control.tst. Each
// prints to descriptors 1 and 2 as they are, so redirections and pipes
// reach it, and gives a status: 0 when it did what it was asked, 1 when
// not, having said why, as Unix's.

use control;
use files;
use names;
use number::parse_number;
use script::read_file;
use script::source;
use shell::FAILED;
use shell::Flow;
use shell::SYNTAX;
use shell::Shell;
use shell::complaint;
use shell::fail;
use shell::say;
use shell::say_of;
use test::test;
use trystd::process;

// A command's words expanded, its name first, and the spaces typed before
// each.
pub struct Args { pub words: Vec[Vec[Tryte]], pub gaps: Vec[Word] }

impl Args {
    pub fn count(self) -> Word { self.words.len() }

    pub fn at(self, k: Word) -> [Tryte] from self { self.words[k][..] }

    // A copy of argument `k`, or of `other` without one.
    pub fn at_or(self, k: Word, other: [Tryte]) -> Vec[Tryte] {
        Vec::of(if k < self.count() { self.at(k) } else { other })
    }
}

// Try each built-in's name on `f`, in the order Tab lists them, until one
// gives true: whether one did.
pub fn any_name[F: FnMut([Tryte]) -> bool](inout f: F) -> bool {
    let names = "exit ls cat write rm mkdir rmdir cd pwd umask export unset env set true false : test [ read shift break continue return wait jobs fg bg kill . source eval";
    let mut at = 0;
    while at < names.len() {
        let end = at + names[at..].position(fn(c) c == ' ').unwrap_or(names.len() - at);
        if f(names[at..end]) {
            return true;
        }
        at = end + 1;
    }
    false
}

pub fn is_builtin(name: [Tryte]) -> bool { any_name(fn(n) n.same(name)) }

// Run the built-in `args` names: its status.
pub fn call(inout sh: Shell, args: Args) -> Word {
    let name = args.at(0);
    if name.same("true") || name.same(":") {
        0
    } else if name.same("false") {
        FAILED
    } else if name.same("test") || name.same("[") {
        test(args)
    } else if name.same("exit") {
        exit(inout sh, args)
    } else if name.same("ls") {
        files::ls(args)
    } else if name.same("cat") {
        files::cat(args)
    } else if name.same("write") {
        files::write_line(args)
    } else if name.same("rm") {
        files::rm(args)
    } else if name.same("mkdir") {
        files::mkdir(args)
    } else if name.same("rmdir") {
        files::rmdir(args)
    } else if name.same("cd") {
        files::cd(sh, args)
    } else if name.same("pwd") {
        files::pwd()
    } else if name.same("umask") {
        files::umask(args)
    } else if name.same("export") {
        names::export(inout sh.vars, args)
    } else if name.same("unset") {
        names::unset(inout sh.vars, args)
    } else if name.same("env") {
        names::env(sh.vars)
    } else if name.same("set") {
        names::set(sh.vars)
    } else if name.same("read") {
        names::read(inout sh.vars, args)
    } else if name.same("shift") {
        shift(inout sh, args)
    } else if name.same("break") || name.same("continue") {
        leave_loops(inout sh, args)
    } else if name.same("return") {
        return_(inout sh, args)
    } else if name.same("wait") {
        control::wait(inout sh, args)
    } else if name.same("jobs") {
        control::jobs(inout sh)
    } else if name.same("fg") {
        control::fg(inout sh, args)
    } else if name.same("bg") {
        control::bg(inout sh, args)
    } else if name.same("kill") {
        control::kill(inout sh, args)
    } else if name.same("eval") {
        eval(inout sh, args)
    } else {
        dot(inout sh, args) // . and source
    }
}

// exit [CODE]: end the shell, with CODE or the last command's status. At
// the prompt, with jobs stopped, it says so the first time instead; exit
// again at once, and the shell ends (its stopped jobs are sent SIGHUP and
// SIGCONT as they lose their parent).
fn exit(inout sh: Shell, args: Args) -> Word {
    if sh.interactive && sh.jobs[..].any(fn(j) j.stopped) && sh.warned_at != sh.lines - 1 {
        say("there are stopped jobs");
        sh.warned_at = sh.lines;
        return FAILED;
    }
    match status_arg(sh, args) {
        Some(code) => process::exit(code),
        None => SYNTAX,
    }
}

// return [N]: end the function (or sourced file) with N, or $?.
fn return_(inout sh: Shell, args: Args) -> Word {
    match status_arg(sh, args) {
        Some(status) => {
            sh.flow = Some(Flow::Return);
            status
        }
        None => SYNTAX,
    }
}

// The status given after a built-in's name, or $?; None, having said so,
// if it is no number.
fn status_arg(sh: Shell, args: Args) -> Option[Word] {
    if args.count() == 1 {
        return Some(sh.status);
    }
    number_arg(args, "a number")
}

fn number_arg(args: Args, what: [Tryte]) -> Option[Word] {
    let n = parse_number(args.at(1));
    if n.is_none() {
        not_a(args, what);
    }
    n
}

fn not_a(args: Args, what: [Tryte]) {
    let mut o = complaint();
    write(inout o, "{}: not {}: {}", args.at(0), what, args.at(1));
    let _ = o.line();
}

// shift [N]: drop the first N positional parameters (1).
fn shift(inout sh: Shell, args: Args) -> Word {
    let n = match count_arg(args) {
        Some(n) => n,
        None => return SYNTAX,
    };
    if n > sh.params.len() {
        say("shift: not that many parameters");
        return FAILED;
    }
    for _ in 0..n {
        sh.params.remove(0);
    }
    0
}

// The count after a built-in's name, 1 without one.
fn count_arg(args: Args) -> Option[Word] {
    if args.count() == 1 {
        return Some(1);
    }
    let n = number_arg(args, "a count")?;
    if n < 0 {
        not_a(args, "a count");
        return None;
    }
    Some(n)
}

// break [N]: leave the innermost N loops. continue [N]: go on with the
// next round of the Nth loop out.
fn leave_loops(inout sh: Shell, args: Args) -> Word {
    let n = count_arg(args).unwrap_or(0);
    if n == 0 {
        return FAILED;
    }
    sh.flow = Some(if args.at(0).same("break") { Flow::Break(n) } else { Flow::Continue(n) });
    0
}

// . FILE [ARG...], source FILE: run the file's commands in this shell.
fn dot(inout sh: Shell, args: Args) -> Word {
    if args.count() == 1 {
        say("which file?");
        return SYNTAX;
    }
    let file = args.at(1);
    let text = match read_file(file) {
        Ok(text) => text,
        Err(e) => return fail(file, e),
    };
    let mut saved: Option[Vec[Vec[Tryte]]] = None;
    if args.count() > 2 {
        saved = Some(replace(inout sh.params, copies(args.words[2..])));
    }
    let status = source(inout sh, text[..], file);
    if sh.flow == Some(Flow::Return) {
        sh.flow = None;
    }
    if let Some(params) = saved {
        sh.params = params;
    }
    status
}

pub fn copies(words: [Vec[Tryte]]) -> Vec[Vec[Tryte]] {
    let mut all: Vec[Vec[Tryte]] = Vec::new();
    for w in words {
        all.push(Vec::of(w[..]));
    }
    all
}

// eval WORD...: run the words, joined by spaces, as a command line.
fn eval(inout sh: Shell, args: Args) -> Word {
    let mut text: Vec[Tryte] = Vec::new();
    for k in 1..args.count() {
        if k > 1 {
            text.push(' ');
        }
        text.append(args.at(k));
    }
    source(inout sh, text[..], "eval")
}
