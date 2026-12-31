// What a session runs, the user's shell: starting it, giving it what the
// client types, and, in a thread, sending what it writes and then how it
// ended.

use layout::NPROC;
use layout::SIGINT;
use trystd::env::Environ;
use trystd::fd;
use trystd::io;
use trystd::io::STDERR;
use trystd::io::STDIN;
use trystd::io::STDOUT;
use trystd::keys::CR;
use trystd::keys::CTRL_C;
use trystd::os;
use trystd::process;
use trystd::process::End;
use trystd::session;
use trystd::signal;
use trystd::text::Span;
use trystd::thread;
use trystd::users;
use trystd::users::Row;
use trystd::users::Table;
use tryssh::channel;
use tryssh::channel::Link;
use tryssh::msg::CHANNEL_CLOSE;
use tryssh::msg::CHANNEL_EOF;
use tryssh::wire::Message;

// What main.tst's `thread` is started with to run `carry_output`.
const CARRY_OUTPUT: Word = 0;
// Words of the output thread's stack.
const STACK: Word = 2187;
static mut CARRYING: [Word; STACK] = [0; STACK];
// What it carries for: set before it starts, and never again.
static mut PROGRAM: Option[Program] = None;

#[derive(Copy, Clone)]
pub struct Program {
    pub pid: Word,
    output: Word, // the pipe from its standard output and error
    terminal: bool,
}

// Start the shell of `user`, a line of `known`, or `SHELL -c` with the part
// `command` of `m`, or with `forced` whatever was asked: it, and the pipe to its standard input. Nothing reads
// its output yet.
pub fn start(
    known: Table,
    user: Row,
    command: Option[Span],
    m: [Tryte],
    forced: Option[String],
    terminal: bool,
) -> Result[(Program, Word), Word] {
    let mut args: Vec[Tryte] = Vec::new();
    let mut environ = Environ::new();
    if let Some(forced) = forced {
        args.append("-c\0");
        args.append(forced[..]);
        args.push(0);
        if let Some(command) = command {
            environ.set("SSH_ORIGINAL_COMMAND", command.of(m))?;
        }
    } else if let Some(command) = command {
        args.append("-c\0");
        args.append(command.of(m));
        args.push(0);
    }
    let (theirs, input) = fd::pipe()?;
    // Standard output and error are one pipe, as a terminal would be.
    let (output, written) = match fd::pipe() {
        Ok(ends) => ends,
        Err(e) => {
            fd::close(theirs);
            fd::close(input);
            return Err(e);
        }
    };
    let started = lend(theirs, input, output, written, fn() session::start(
        environ,
        known.field(user, users::NAME),
        session::or(known.field(user, users::HOME), "/")[..],
        session::or(known.field(user, users::SHELL), "/bin/sh")[..],
        args[..],
    ));
    fd::close(theirs);
    fd::close(written);
    match started {
        Ok(pid) => Ok((Program { pid: pid, output: output, terminal: terminal }, input)),
        Err(e) => {
            fd::close(input);
            fd::close(output);
            Err(e)
        }
    }
}

// What `spawn` gives, while the standard descriptors are the program's: the
// read end `theirs` and the write end `written`, which are none of the three:
// main.tst sees to it that those are taken. Our ends stay ours, and so does
// our standard error afterwards; the other two are not needed again.
fn lend[F: FnOnce() -> Result[Word, Word]](
    theirs: Word,
    input: Word,
    output: Word,
    written: Word,
    sink spawn: F,
) -> Result[Word, Word] {
    for end in [theirs, input, output, written][..] {
        fd::keep(end)?;
    }
    let own = fd::park(STDERR)?;
    let lent = fd::copy(theirs, STDIN)
        .and_then(fn(_) fd::copy(written, STDOUT))
        .and_then(fn(_) fd::copy(written, STDERR));
    let started = match lent {
        Ok(_) => spawn(),
        Err(e) => Err(e),
    };
    fd::close(STDIN);
    fd::close(STDOUT);
    let _ = fd::copy(own, STDERR);
    fd::close(own);
    started
}

impl Program {
    // Pass what the client types to the program: on a terminal, Ctrl-C is
    // SIGINT to what the shell runs (or the key, at the prompt), and CR LF is
    // one Enter. One that takes no more is ending.
    pub fn type_in(self, input: Word, data: [Tryte]) {
        if !self.terminal {
            let _ = io::write_all(input, data);
            return;
        }
        let mut keys: Vec[Tryte] = Vec::new();
        let mut last: Tryte = 0;
        for key in data {
            if (key != '\n' || last != CR) && (key != CTRL_C || !self.interrupt()) {
                keys.push(key);
            }
            last = key;
        }
        let _ = io::write_all(input, keys[..]);
    }

    // Send SIGINT to what the shell runs: false if it runs nothing.
    fn interrupt(self) -> bool {
        let mut any = false;
        for pid in 0..NPROC {
            if os::process(pid).and_then(fn(p) p.parent()).is_some_and(fn(p) p == self.pid) {
                let _ = signal::kill(pid, SIGINT);
                any = true;
            }
        }
        any
    }
}

// Start the thread that runs `carry_output` for `program`, the only one
// there is: its number.
pub fn start_carrying(program: Program) -> Result[Word, Word] {
    // SAFETY: only this thread reaches PROGRAM yet, and CARRYING is the
    // other's alone.
    let tid = unsafe {
        PROGRAM = Some(program);
        thread::tst_thread(CARRY_OUTPUT, builtin::addr(CARRYING[STACK - 1]) as Word + 3)
    };
    if tid < 0 { Err(tid) } else { Ok(tid) }
}

// The output thread: carry what the program writes to the channel until it
// ends, then its exit status and the close. Nobody is there to be told of
// what cannot be sent.
pub fn carry_output(link: Option[Link]) {
    // SAFETY: PROGRAM was set before this thread started.
    let program = unsafe { PROGRAM }.unwrap();
    if let Some(link) = link {
        carry(link, program);
        let code = match process::wait(program.pid, false) {
            Ok(End::Exited(code)) => code,
            _ => 255,
        };
        let mut m = Message::new();
        m.u32(channel::status_of(code));
        let _ = link.request("exit-status", false, m.octets[..]);
        let _ = link.simple(CHANNEL_EOF);
        let _ = link.simple(CHANNEL_CLOSE);
    }
}

// Newlines go as CR LF to a terminal.
fn carry(link: Link, program: Program) {
    let mut buf: [Tryte; 2187] = [0; 2187];
    loop {
        let n = io::read(program.output, inout buf[..]).unwrap_or(0);
        if n == 0 {
            return;
        }
        let sent = if program.terminal {
            link.data(with_returns(buf[..n])[..])
        } else {
            link.data(buf[..n])
        };
        if sent.is_err() {
            return;
        }
    }
}

fn with_returns(s: [Tryte]) -> Vec[Tryte] {
    let mut out: Vec[Tryte] = Vec::new();
    for t in s {
        if t == '\n' {
            out.push(CR);
        }
        out.push(t);
    }
    out
}
