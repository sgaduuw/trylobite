// What an error code means, in words: Error::message of
// crates/trystd/src/io.rs, which tests/test_tryst_programs.py holds this
// to.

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
fn say(inout o: Out, code: Word) {
    match code {
        E_NOENT => o.str("no such file or directory"),
        E_NOTDIR => o.str("not a directory"),
        E_ISDIR => o.str("is a directory"),
        E_BADF => o.str("bad descriptor"),
        E_MFILE => o.str("too many open files"),
        E_INVAL => o.str("invalid argument"),
        E_NAMETOOLONG => o.str("name too long"),
        E_FAULT => o.str("bad address"),
        E_NOEXEC => o.str("not a program"),
        E_IO => o.str("input/output error"),
        E_EXIST => o.str("already exists"),
        E_NOSPC => o.str("no space left"),
        E_NOTEMPTY => o.str("directory not empty"),
        E_FBIG => o.str("file too large"),
        E_BUSY => o.str("busy"),
        E_NOROOM => o.str("buffer too small"),
        E_PERM => o.str("not allowed"),
        E_ACCES => o.str("permission denied"),
        E_PIPE => o.str("broken pipe"),
        E_INTR => o.str("interrupted"),
        E_2BIG => o.str("environment too large"),
        E_TIMEDOUT => o.str("timed out"),
        E_NOROUTE => o.str("no route to host"),
        E_REFUSED => o.str("connection refused"),
        E_RESET => o.str("connection reset"),
        E_NOFS => o.str("no filesystem"),
        E_NOMEM => o.str("out of memory"),
        E_NOPROC => o.str("no such process or program"),
        E_NOSLOT => o.str("no free process slot"),
        E_AGAIN => o.str("system error -27"),
        _ => o.str("system error"),
    }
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
