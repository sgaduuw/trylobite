// sh: the shell, which init (servers/init/init.s) starts from the disk once the
// servers are up. With no arguments it reads lines at a prompt and runs
// them; `sh FILE [ARG...]` runs a script, and `sh -c COMMANDS [NAME
// [ARG...]]` a string. A line typed that does not finish its command
// (an if without its fi, a quote not closed, a | at the end) goes on at
// a "> " prompt.
//
// The language is POSIX sh's, kept reasonable (lex.tst, parse.tst,
// run.tst): pipelines, lists with ; && || and & (background jobs, of
// programs only), if, while, until, for, case, { } and ( ) groups,
// functions, redirections < > >> and N>&M, and comments. Words expand
// (expand.tst): quotes, $NAME and ${NAME...}, the positional and
// special parameters, $(...), $((...)) (arith.tst), ~, and patterns
// (glob.tst). Variables (vars.tst) are the shell's, or exported:
// the environment of the programs it starts.
//
// Some words are built in (builtins.tst): exit; ls, cat, write, rm,
// mkdir, rmdir, cd and pwd, which use the filesystem through the file
// server; export, unset, env and set; true, false, :, test and [, read,
// shift, break, continue, return, wait, jobs, fg, bg, kill, . and
// source, eval.
// pingpong is a program of the kernel image. Any other word names a
// program file: a path if it has a slash, else the first file of that
// name in the directories $PATH lists; a file starting with #! runs
// the program its first line names.
//
// The line is edited as typed (edit.tst): the cursor keys, the Ctrl
// keys of a Unix shell, a history on up and down, and Tab completion.
//
// The console is the console server's. A shell that has no standard
// input (as init starts it) opens the console as its standard input,
// output and error, which the programs it starts inherit; one started
// with them (sh from the shell) keeps its own.
//
// At its prompt the shell has job control (run.tst): it leads a
// process group of its own, starts each job in a new group, and gives
// the job's group the console's foreground while it waits for it, if
// its standard input is the console (a remote shell's is a connection,
// sbin/sshd), so that Ctrl-C ends the whole job and Ctrl-Z stops it;
// at the prompt the console is the shell's, with Ctrl-C a key that
// drops the line. A stopped job, or one started with &, is listed by
// `jobs`, and `fg` and `bg` set it going again, in the foreground or
// not. A script runs without job control: its programs stay in the
// script's group, the job its own shell started. Its own complaints go to standard error, so they
// reach the console whatever a command redirects. It catches SIGPIPE,
// so that a built-in writing to a pipe whose reader has gone carries on,
// while the programs it starts have SIGPIPE's default.

mod arith;
mod builtins;
mod complete;
mod control;
mod edit;
mod expand;
mod files;
mod glob;
mod jobs;
mod lex;
mod names;
mod number;
mod parse;
mod programs;
mod redirect;
mod run;
mod script;
mod shell;
mod test;
mod vars;

use builtins::copies;
use edit::Editor;
use edit::Got;
use jobs::check_jobs;
use jobs::take_console;
use layout::SIGPIPE;
use layout::SIGTSTP;
use layout::SIGTTIN;
use layout::SIGTTOU;
use lex::lex;
use parse::Error;
use parse::Item;
use parse::parser;
use run::run_list;
use script::read_file;
use script::source;
use shell::NOT_FOUND;
use shell::SYNTAX;
use shell::Shell;
use shell::fail;
use shell::say;
use trystd::console;
use trystd::env;
use trystd::env::Args;
use trystd::fd;
use trystd::io;
use trystd::process;
use trystd::signal;

pub fn run(argc: Word, argv: Word) -> Word {
    let _ = signal::catch(SIGPIPE);
    if !fd::is_open(io::STDIN) {
        // Started by init: the console's first descriptor comes as 0.
        if let Ok(con) = console::open() {
            let _ = fd::copy(con, io::STDOUT);
            let _ = fd::copy(con, io::STDERR);
        }
    }
    let args = env::args(argc, argv);
    let mut sh = Shell::new(if argc > 0 { args.at(0) } else { "sh" }, io::is_terminal(io::STDIN));
    if argc < 2 {
        return interactive(inout sh);
    }
    let file = args.at(1);
    if !file.same("-c") {
        // sh FILE [ARG...]
        sh.arg0 = Vec::of(file);
        params(inout sh, args, 2);
        return match read_file(file) {
            Ok(text) => source(inout sh, text[..], file),
            Err(e) => {
                fail(file, e);
                NOT_FOUND
            }
        };
    }
    // sh -c COMMANDS [NAME [ARG...]]
    if argc < 3 {
        say("-c needs commands");
        return SYNTAX;
    }
    if argc > 3 {
        sh.arg0 = Vec::of(args.at(3));
    }
    params(inout sh, args, 4);
    source(inout sh, args.at(2), "-c")
}

// Make the positional parameters the arguments from number `first` on.
fn params(inout sh: Shell, args: Args, first: Word) {
    for k in first..args.count() {
        sh.params.push(Vec::of(args.at(k)));
    }
}

// Read lines at the prompt and run them, until the end of input: 0.
fn interactive(inout sh: Shell) -> Word {
    sh.interactive = true;
    // Job control: a group of its own, whose jobs each get another; the
    // shell itself is not stopped by the keys or reads meant for a job (its
    // handlers do nothing, and its children take the default again).
    let _ = process::lead_group();
    let keys = [SIGTSTP, SIGTTIN, SIGTTOU];
    for sig in keys[..] {
        let _ = signal::catch(sig);
    }
    take_console(sh);
    let mut editor = Editor::new();
    let mut text: Vec[Tryte] = Vec::new();
    loop {
        if text.is_empty() {
            check_jobs(inout sh);
        }
        match editor.read(!text.is_empty(), sh.vars) {
            Got::End => {
                if !text.is_empty() {
                    say("the input ends inside a command");
                }
                return 0;
            }
            Got::Cancel => {
                text.truncate(0);
                continue;
            }
            Got::Line => {}
        }
        sh.lines += 1;
        text.append(editor.line[..]);
        text.push('\n');
        // A line ending in an odd number of \ goes on to the next.
        let kept = match editor.line[..].rposition(fn(c) c != '\\') {
            Some(k) => k + 1,
            None => 0,
        };
        if (editor.line.len() - kept) % 2 == 1 {
            continue;
        }
        match commands(text[..]) {
            Ok(lists) => {
                for list in lists[..] {
                    run_list(inout sh, text[..], list[..]);
                    sh.flow = None;
                }
            }
            Err(Error::Incomplete) => continue, // it goes on to the next line
            Err(Error::Syntax(_, said)) => {
                say(said[..]);
                sh.status = SYNTAX;
            }
        }
        text.truncate(0);
    }
}

// All the command lines in `text`.
fn commands(text: [Tryte]) -> Result[Vec[Vec[Item]], Error] {
    let toks = match lex(text) {
        Some(toks) => toks,
        None => return Err(Error::Incomplete),
    };
    let mut p = parser(text, toks);
    let mut lists: Vec[Vec[Item]] = Vec::new();
    while let Some(list) = p.next_line()? {
        lists.push(list);
    }
    Ok(lists)
}
