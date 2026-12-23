// The shell's state, its statuses, and how it says what went wrong.

use layout::E_2BIG;
use layout::E_ACCES;
use layout::E_BUSY;
use layout::E_EXIST;
use layout::E_INVAL;
use layout::E_ISDIR;
use layout::E_NAMETOOLONG;
use layout::E_NOENT;
use layout::E_NOFS;
use layout::E_NOPROC;
use layout::E_NOSPC;
use layout::E_NOTDIR;
use layout::E_NOTEMPTY;
use layout::E_PERM;
use layout::PGRP_SAME;
use jobs::Job;
use lex::Tok;
use trystd::io::Out;
use trystd::io::STDERR;
use vars::Vars;

// The status of a command the shell stopped before it ran.
pub const FAILED: Word = 1;
// The status of a script with a syntax error, and of a usage error.
pub const SYNTAX: Word = 2;
// Those of programs that never ran, as Unix shells give them.
pub const NOT_STARTED: Word = 126;
pub const NOT_FOUND: Word = 127;

// How deep functions and scripts may nest: each takes stack.
pub const MAX_DEPTH: Word = 40;

// What breaks the run of a list: break N, continue N, return.
#[derive(Copy, Clone, Eq)]
pub enum Flow { Break(Word), Continue(Word), Return }

// A function: its name, and its body's text and the tokens in it. Each call
// runs a copy, so one that is running outlives its redefinition.
pub struct Function { pub name: Vec[Tryte], pub text: Vec[Tryte], pub toks: Vec[Tok] }

// A descriptor redirected, and the spare one that keeps what it held
// (redirect.tst).
#[derive(Copy, Clone)]
pub struct Save { pub fd: Word, pub copy: Option[Word] }

pub struct Shell {
    pub vars: Vars,
    // $?: the last command's status.
    pub status: Word,
    // $0, and $1 on.
    pub arg0: Vec[Tryte],
    pub params: Vec[Vec[Tryte]],
    // $!: the last background job's last program.
    pub last_bg: Option[Word],
    pub functions: Vec[Function],
    pub jobs: Vec[Job],
    // The group the shell's next children join (job control), and whether
    // they start stopped (a foreground job's).
    pub child_group: Word,
    pub child_held: bool,
    // A foreground job's group while its programs start, stopped until it
    // has the console.
    pub held: Option[Word],
    // Lines typed so far, and the one at which exit last warned that jobs
    // are stopped: exit right after that one exits all the same.
    pub lines: Word,
    pub warned_at: Word,
    // A break, continue or return under way.
    pub flow: Option[Flow],
    // Reading lines typed at the prompt, not a script.
    pub interactive: bool,
    // Whether standard input is the console, as the shell started.
    pub on_console: bool,
    // More than 0 while a status runs that is tested (an if's condition, a
    // side of && or ||): programs' exits go unsaid.
    pub testing: Word,
    // Functions called and scripts sourced, and not yet done.
    pub depth: Word,
    pub saves: Vec[Save],
    // Command substitutions so far, to name their files.
    pub substs: Word,
}

impl Shell {
    pub fn new(arg0: [Tryte], on_console: bool) -> Shell {
        Shell {
            vars: Vars::import(),
            status: 0,
            arg0: Vec::of(arg0),
            params: Vec::new(),
            last_bg: None,
            functions: Vec::new(),
            jobs: Vec::new(),
            child_group: PGRP_SAME,
            child_held: false,
            held: None,
            lines: 0,
            warned_at: -2, // no line, and none is right after it
            flow: None,
            interactive: false,
            on_console: on_console,
            testing: 0,
            depth: 0,
            saves: Vec::new(),
            substs: 0,
        }
    }
}

// Say `what`, a line on standard error after the shell's name.
pub fn say(what: [Tryte]) {
    let mut o = complaint();
    o.str(what);
    let _ = o.line();
}

// The same with the word it is about after it.
pub fn say_of(what: [Tryte], about: [Tryte]) {
    let mut o = complaint();
    o.str(what);
    o.str(about);
    let _ = o.line();
}

// The start of a line that says more.
pub fn complaint() -> Out {
    let mut o = Out::to(STDERR);
    o.str("sh: ");
    o
}

// Say why a call about `path` failed, as Unix tools do, in the words the
// shell has always used: the status that leaves, 1.
pub fn fail(path: [Tryte], code: Word) -> Word {
    let mut o = complaint();
    o.str(path);
    o.str(": ");
    match code {
        E_NOENT => o.str("no such file or directory"),
        E_NOTDIR => o.str("not a directory"),
        E_ISDIR => o.str("is a directory"),
        E_NOFS | E_NOPROC => o.str("no filesystem on the disk"),
        E_NAMETOOLONG => o.str("name too long"),
        E_EXIST => o.str("file exists"),
        E_NOSPC => o.str("no space left"),
        E_NOTEMPTY => o.str("directory not empty"),
        E_BUSY => o.str("busy"),
        E_INVAL => o.str("invalid argument"),
        E_2BIG => o.str("the environment is full"),
        E_ACCES => o.str("permission denied"),
        E_PERM => o.str("not allowed"),
        _ => write(inout o, "error {}", code),
    }
    let _ = o.line();
    FAILED
}
