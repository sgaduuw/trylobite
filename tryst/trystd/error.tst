// What an error code means, in words. tests/test_tryst_programs.py
// holds this to words of its own for every error of include/layout.s.

use io::Out;
use io::STDERR;
use layout::E_2BIG;
use layout::E_ACCES;
use layout::E_AGAIN;
use layout::E_BADF;
use layout::E_BUSY;
use layout::E_EXIST;
use layout::E_FAULT;
use layout::E_FBIG;
use layout::E_INTR;
use layout::E_INVAL;
use layout::E_IO;
use layout::E_ISDIR;
use layout::E_MFILE;
use layout::E_NAMETOOLONG;
use layout::E_NOENT;
use layout::E_NOEXEC;
use layout::E_NOFS;
use layout::E_NOMEM;
use layout::E_NOPROC;
use layout::E_NOROOM;
use layout::E_NOROUTE;
use layout::E_NOSLOT;
use layout::E_NOSPC;
use layout::E_NOTDIR;
use layout::E_NOTEMPTY;
use layout::E_PERM;
use layout::E_PIPE;
use layout::E_REFUSED;
use layout::E_RESET;
use layout::E_TIMEDOUT;

// Add what went wrong with a call that gave `code`.
pub fn say[W: Writer](inout o: W, code: Word) {
    match code {
        E_NOENT => o.write("no such file or directory"),
        E_NOTDIR => o.write("not a directory"),
        E_ISDIR => o.write("is a directory"),
        E_BADF => o.write("bad descriptor"),
        E_MFILE => o.write("too many open files"),
        E_INVAL => o.write("invalid argument"),
        E_NAMETOOLONG => o.write("name too long"),
        E_FAULT => o.write("bad address"),
        E_NOEXEC => o.write("not a program"),
        E_IO => o.write("input/output error"),
        E_EXIST => o.write("already exists"),
        E_NOSPC => o.write("no space left"),
        E_NOTEMPTY => o.write("directory not empty"),
        E_FBIG => o.write("file too large"),
        E_BUSY => o.write("busy"),
        E_NOROOM => o.write("buffer too small"),
        E_PERM => o.write("not allowed"),
        E_ACCES => o.write("permission denied"),
        E_PIPE => o.write("broken pipe"),
        E_INTR => o.write("interrupted"),
        E_2BIG => o.write("environment too large"),
        E_TIMEDOUT => o.write("timed out"),
        E_NOROUTE => o.write("no route to host"),
        E_REFUSED => o.write("connection refused"),
        E_RESET => o.write("connection reset"),
        E_NOFS => o.write("no filesystem"),
        E_NOMEM => o.write("out of memory"),
        E_NOPROC => o.write("no such process or program"),
        E_NOSLOT => o.write("no free process slot"),
        E_AGAIN => o.write("system error -27"),
        _ => o.write("system error"),
    }
}

// The same as a text of its own.
pub fn words(code: Word) -> String {
    let mut s = String::new();
    say(inout s, code);
    s
}

// The whole complaint, a line on standard error: NAME: WHAT: why, for
// the program `name` and the argument `what`. With standard error
// gone there is nowhere left to complain, so its own error is dropped.
pub fn complain(name: [Tryte], what: [Tryte], code: Word) {
    let mut o = begin(name, what);
    say(inout o, code);
    let _ = o.line();
}

// The same with a reason of the program's own.
pub fn because(name: [Tryte], what: [Tryte], why: [Tryte]) {
    let mut o = begin(name, what);
    o.str(why);
    let _ = o.line();
}

// The same for what has no name, such as standard input: NAME: why.
pub fn failed(name: [Tryte], code: Word) {
    let mut o = Out::to(STDERR);
    o.str(name);
    o.str(": ");
    say(inout o, code);
    let _ = o.line();
}

fn begin(name: [Tryte], what: [Tryte]) -> Out {
    let mut o = Out::to(STDERR);
    o.str(name);
    o.str(": ");
    o.str(what);
    o.str(": ");
    o
}
