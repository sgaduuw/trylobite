// Starting programs, and the environment they start with.

use builtins::Args;
use layout::E_2BIG;
use layout::E_ACCES;
use layout::E_NAMETOOLONG;
use layout::E_NOENT;
use layout::E_NOEXEC;
use layout::E_NOFS;
use layout::E_NOPROC;
use layout::E_NOTDIR;
use shell::NOT_FOUND;
use shell::NOT_STARTED;
use shell::complaint;
use trystd::env::Environ;
use trystd::fs;
use trystd::io;
use trystd::process;
use vars::Vars;
use vars::default_path;
use vars::put;

// pingpong, the program of the kernel image the shell starts, by number
// (shell.s); everything else is on the disk.
const PINGPONG: Word = 3;

// How much of a script's first line counts.
const HEAD_MAX: Word = 81;

// A variable of the environment, and its value, or that it is not set.
pub struct Setting { pub name: Vec[Tryte], pub value: Option[Vec[Tryte]] }

// Make the settings in the environment, first to last: what there was, in
// the order that takes them back.
pub fn exchange(inout environ: Environ, sink mut settings: Vec[Setting]) -> Vec[Setting] {
    for inout s in settings[..] {
        let old = environ.get(s.name[..]);
        match s.value.take() {
            Some(value) => {
                put(inout environ, s.name[..], value[..]);
            }
            None => {
                let _ = environ.remove(s.name[..]);
            }
        }
        s.value = old;
    }
    settings[..].reverse();
    settings
}

// Start the program a command names: one of the image's, a path, or a file
// in one of $PATH's directories, the first that has it. Its process number,
// or, having said why not, the status that leaves.
pub fn start_program(vars: Vars, args: Args) -> Result[Word, Word] {
    let name = args.at(0);
    let e = match find_and_start(vars, name, args) {
        Ok(pid) => return Ok(pid),
        Err(e) => e,
    };
    let mut o = complaint();
    match e {
        E_NOEXEC => write(inout o, "not a program: {}", name),
        E_NOENT | E_NOTDIR | E_NOFS | E_NOPROC | E_NAMETOOLONG => {
            write(inout o, "no such program: {}", name);
        }
        E_2BIG => write(inout o, "the environment is too large for {}", name),
        E_ACCES => write(inout o, "{}: permission denied", name),
        _ => write(inout o, "cannot start it: {}", e),
    }
    let _ = o.line();
    Err(if e == E_NOEXEC || e == E_ACCES { NOT_STARTED } else { NOT_FOUND })
}

fn find_and_start(vars: Vars, name: [Tryte], args: Args) -> Result[Word, Word] {
    if name.same("pingpong") {
        return process::spawn_image(PINGPONG);
    }
    if name.any(fn(c) c == '/') {
        return start_file(name, args);
    }
    let path = vars.get("PATH").unwrap_or(default_path());
    let mut last = E_NOENT;
    let mut at = 0;
    while at <= path.len() {
        let end = dir_end(path[..], at);
        let mut file = Vec::of(if end == at { "." } else { path[at..end] });
        file.push('/');
        file.append(name);
        match start_file(file[..], args) {
            Ok(pid) => return Ok(pid),
            Err(e) => {
                // Not in this one: try the next.
                if e != E_NOENT && e != E_NOTDIR && e != E_NAMETOOLONG {
                    return Err(e);
                }
                last = e;
            }
        }
        at = end + 1;
    }
    Err(last)
}

// Where the directory of $PATH that starts at `at` ends.
pub fn dir_end(path: [Tryte], at: Word) -> Word {
    at + path[at..].position(fn(c) c == ':').unwrap_or(path.len() - at)
}

// Start the program file at `path`; one that starts with #! by the program
// its first line names, given what else is there (one word), the file's
// path and its arguments.
fn start_file(path: [Tryte], args: Args) -> Result[Word, Word] {
    let mut block: Vec[Tryte] = Vec::new();
    add_words(inout block, args.words[..]);
    let e = match fs::spawn(path, block[..]) {
        Ok(pid) => return Ok(pid),
        Err(e) => e,
    };
    if e != E_NOEXEC {
        return Err(e);
    }
    let mut head: [Tryte; HEAD_MAX] = [0; HEAD_MAX];
    let n = read_head(path, inout head[..]).unwrap_or(0);
    if n < 2 || head[0] != '#' || head[1] != '!' {
        return Err(e);
    }
    let mut words: Vec[Vec[Tryte]] = Vec::new();
    let mut at = 2;
    while at < n && head[at] != '\n' && words.len() < 2 {
        let end = at + head[at..n].position(fn(c) c == ' ' || c == '\t' || c == '\n').unwrap_or(n - at);
        if end > at {
            words.push(Vec::of(head[at..end]));
            at = end;
        } else {
            at += 1;
        }
    }
    if words.is_empty() {
        return Err(e);
    }
    block.truncate(0);
    add_words(inout block, words[..]);
    block.append(path);
    block.push(0);
    add_words(inout block, args.words[1..]);
    fs::spawn(words[0][..], block[..])
}

fn read_head(path: [Tryte], inout head: [Tryte]) -> Result[Word, Word] {
    let file = fs::open(path)?;
    io::read(file.fd(), inout head)
}

// Add each word, ended by a 0, as a program's arguments are given.
fn add_words(inout block: Vec[Tryte], words: [Vec[Tryte]]) {
    for w in words {
        block.append(w[..]);
        block.push(0);
    }
}
