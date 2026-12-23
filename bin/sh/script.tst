// Running text: a script's, a sourced file's, eval's, a command
// substitution's.

use layout::PGRP_SAME;
use lex::lex;
use parse::Error;
use parse::parser;
use redirect::restore_to;
use redirect::save_fd;
use run::run_list;
use jobs::release;
use jobs::set_child_group;
use shell::FAILED;
use shell::Flow;
use shell::MAX_DEPTH;
use shell::SYNTAX;
use shell::Shell;
use shell::complaint;
use shell::fail;
use trystd::fd;
use trystd::fs;
use trystd::io;
use trystd::process;

// The mode of the file a substitution goes through: 0o600, its owner's.
const MODE_OWN: Word = 384;

// Run a script's text, a command line at a time: its last status, or
// SYNTAX at an error, said with the script's name and the line it is on.
pub fn source(inout sh: Shell, text: [Tryte], name: [Tryte]) -> Word {
    if sh.depth >= MAX_DEPTH {
        return refuse(name, "nested too deep", FAILED);
    }
    sh.depth += 1;
    let status = lines(inout sh, text, name);
    sh.depth -= 1;
    status
}

fn lines(inout sh: Shell, text: [Tryte], name: [Tryte]) -> Word {
    let toks = match lex(text) {
        Some(toks) => toks,
        None => return refuse(name, "a quote or bracket is not closed", SYNTAX),
    };
    let mut p = parser(text, toks);
    loop {
        match p.next_line() {
            Ok(Some(list)) => {
                run_list(inout sh, text, list[..]);
                if sh.flow == Some(Flow::Return) {
                    return sh.status; // return in a sourced file ends it
                }
                sh.flow = None;
            }
            Ok(None) => return sh.status,
            Err(Error::Incomplete) => {
                return refuse(name, "the file ends inside a command", SYNTAX);
            }
            Err(Error::Syntax(line, said)) => {
                return refuse(name, format("line {}: {}", line, said[..])[..], SYNTAX);
            }
        }
    }
}

fn refuse(name: [Tryte], why: [Tryte], status: Word) -> Word {
    let mut o = complaint();
    write(inout o, "{}: {}", name, why);
    let _ = o.line();
    status
}

// $(LIST): what LIST prints, less the newlines it ends with. Its standard
// output goes to a file meanwhile, which the shell reads back, so that it
// can run anything, built-ins and all, with no fork and no pipe to fill.
pub fn substitute(inout sh: Shell, text: [Tryte]) -> Vec[Tryte] {
    sh.substs += 1;
    let dir = String::of(if fs::is_dir("/tmp") { "/tmp" } else { "" });
    let path = format("{}/.sh{}.{}", dir, process::id(), sh.substs);
    let mark = sh.saves.len();
    // Its owner's alone, whatever the umask: another user who could write
    // it while the command runs could change what the shell reads back.
    let file = match fs::create_as(path[..], MODE_OWN) {
        Ok(f) => f,
        Err(e) => {
            fail(path[..], e);
            return Vec::new();
        }
    };
    let redirected = save_fd(inout sh, io::STDOUT).is_ok();
    if redirected {
        let _ = fd::copy(file.fd(), io::STDOUT);
    }
    drop(file);
    if redirected {
        // No job control in it, and its programs join the shell's own
        // group, not that of a job starting meanwhile.
        let interactive = replace(inout sh.interactive, false);
        let group = sh.child_group;
        // The programs of a job that have started are set going first, as
        // what runs here may read from them, and the rest of it as they start.
        let held = sh.child_held && sh.held.is_none();
        release(inout sh);
        set_child_group(inout sh, PGRP_SAME, false);
        source(inout sh, text, "$(...)");
        set_child_group(inout sh, group, held);
        sh.interactive = interactive;
        sh.flow = None;
    }
    restore_to(inout sh, mark);
    let mut out = read_file(path[..]).unwrap_or(Vec::new());
    let _ = fs::remove(path[..]);
    while out.last() == Some('\n') {
        out.pop();
    }
    out
}

// All that the file at `path` holds.
pub fn read_file(path: [Tryte]) -> Result[Vec[Tryte], Word] {
    let file = fs::open(path)?;
    let mut text: Vec[Tryte] = Vec::new();
    io::read_to_end(file.fd(), inout text)?;
    Ok(text)
}
