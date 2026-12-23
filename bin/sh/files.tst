// The built-ins that use the filesystem, through the file server: ls, cat,
// write, rm, mkdir, rmdir, cd and pwd; and umask, the mask it makes files
// with.

use builtins::Args;
use layout::KEEP_ID;
use layout::PATH_MAX;
use layout::UMASK_MAX;
use shell::FAILED;
use shell::SYNTAX;
use shell::Shell;
use shell::fail;
use shell::say;
use shell::say_of;
use trystd::env;
use trystd::fs;
use trystd::fs::Dir;
use trystd::io;
use trystd::io::Out;
use trystd::io::STDIN;
use trystd::io::STDOUT;

// ls [DIR]: each entry of DIR, or of the current directory, but those
// whose names start with a dot: a file's size and name, a directory's name
// and a slash. With an option first it is /bin/ls instead (run.tst).
pub fn ls(args: Args) -> Word {
    let dir = args.at_or(1, ".");
    match list(dir[..]) {
        Ok(status) => status,
        Err(e) => fail(dir[..], e),
    }
}

fn list(dir: [Tryte]) -> Result[Word, Word] {
    let mut entries = Dir::open(dir)?;
    let mut name = String::new();
    let mut out = Out::to(STDOUT);
    while entries.next(inout name)? {
        if name[0] == '.' {
            continue; // hidden, as ls hides them
        }
        let mut path = Vec::of(dir);
        path.push('/');
        path.append(name[..]);
        let stat = match fs::stat(path[..]) {
            Ok(stat) => stat,
            Err(e) => return Ok(fail(path[..], e)),
        };
        if stat.is_dir() {
            write(inout out, "{}/", name);
        } else {
            write(inout out, "{} {}", stat.size, name);
        }
        let _ = out.line();
    }
    Ok(0)
}

// cat [PATH]: print a file, or standard input to its end.
pub fn cat(args: Args) -> Word {
    if args.count() == 1 {
        return done(copy_out(STDIN), "standard input");
    }
    let name = args.at(1);
    match fs::open(name) {
        Ok(file) => done(copy_out(file.fd()), name),
        Err(e) => fail(name, e),
    }
}

// Copy descriptor `fd` to standard output, to its end or until nobody
// reads.
fn copy_out(fd: Word) -> Result[(), Word] {
    let mut buf: [Tryte; io::CHUNK] = [0; io::CHUNK];
    loop {
        let n = io::read(fd, inout buf[..])?;
        if n == 0 || io::write_all(STDOUT, buf[..n]).is_err() {
            return Ok(());
        }
    }
}

// The status of what was done to `name`, having said why if it failed.
fn done(r: Result[(), Word], name: [Tryte]) -> Word {
    match r {
        Ok(_) => 0,
        Err(e) => fail(name, e),
    }
}

// Whether there is a first argument, the file it is about.
fn named(args: Args) -> bool {
    let is = args.count() > 1;
    if !is {
        say("which file?");
    }
    is
}

// write PATH TEXT: make PATH hold the rest of the line and a newline,
// replacing what it held. The text keeps the spaces typed between its
// words.
pub fn write_line(args: Args) -> Word {
    if !named(args) {
        return FAILED;
    }
    let mut text: Vec[Tryte] = Vec::new();
    for k in 2..args.count() {
        if k > 2 {
            for _ in 0..args.gaps[k] {
                text.push(' ');
            }
        }
        text.append(args.at(k));
    }
    text.push('\n');
    match fs::create(args.at(1)) {
        Ok(file) => done(io::write_all(file.fd(), text[..]), args.at(1)),
        Err(e) => fail(args.at(1), e),
    }
}

pub fn rm(args: Args) -> Word {
    if named(args) { done(fs::remove(args.at(1)), args.at(1)) } else { FAILED }
}

pub fn mkdir(args: Args) -> Word {
    if named(args) { done(fs::make_dir(args.at(1)), args.at(1)) } else { FAILED }
}

pub fn rmdir(args: Args) -> Word {
    if named(args) { done(fs::remove_dir(args.at(1)), args.at(1)) } else { FAILED }
}

// cd [DIR]: make DIR the current directory, or $HOME (else /) with none;
// programs the shell starts begin in it.
pub fn cd(sh: Shell, args: Args) -> Word {
    let home = sh.vars.get("HOME").unwrap_or(Vec::of("/"));
    let dir = args.at_or(1, home[..]);
    done(fs::change_dir(dir[..]), dir[..])
}

// pwd: the current directory's path.
pub fn pwd() -> Word {
    let mut buf: [Tryte; PATH_MAX + 1] = [0; PATH_MAX + 1];
    match fs::current_dir(inout buf[..]) {
        Ok(n) => {
            let mut out = Out::to(STDOUT);
            out.str(buf[..n]);
            let _ = out.line();
            0
        }
        Err(e) => fail(".", e),
    }
}

// umask [MODE]: show the mask new files and directories are made with, as
// four octal digits, or set it to MODE (1 to 4 octal digits). A built-in
// because the mask is this process's own, which what it starts then
// inherits, as `cd` is.
pub fn umask(args: Args) -> Word {
    if args.count() == 1 {
        return match fs::umask(KEEP_ID) {
            Ok(mask) => {
                let mut out = Out::to(STDOUT);
                write(inout out, "{}{}{}{}", mask / 512, mask / 64 % 8, mask / 8 % 8, mask % 8);
                let _ = out.line();
                0
            }
            Err(e) => fail("umask", e),
        };
    }
    // Four octal digits run to 7777, so from 1000 up they pass UMASK_MAX: no
    // mode either.
    let mask = env::number(args.at(1), 8, 4).unwrap_or(UMASK_MAX + 1);
    if mask > UMASK_MAX {
        say_of("umask: not a mode: ", args.at(1));
        return SYNTAX;
    }
    match fs::umask(mask) {
        Ok(_) => 0,
        Err(e) => fail("umask", e),
    }
}
