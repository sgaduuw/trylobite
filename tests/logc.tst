// logc OP...: a client of /dev/log for tests/test_logd.py, which does
// each OP in order and says on standard output what each call gave:
//
//   open            open /dev/log; later ops use this handle
//   name:NAME       IO_LOGNAME
//   set:S,K,A,C     IO_LOGSET with these four words
//   say:TEXT        write TEXT and a newline; part:TEXT without one,
//                   where \r and \n stand for those bytes
//   thread:TEXT     part, from a second thread
//   many:N          N writes, `line 1` to `line N`; says how many failed
//   burst:N         N lines of 80 bytes in one write
//   long:N          a line of N bytes
//   eat             take all the memory the machine has left
//   soak            leave unfinished lines on many handles, long ones first,
//                   until logd has only what it keeps to spare
//   logs:N          open, name and write N logs (up to 676), each with a
//                   long name; says how many could not be
//   bad             a write from no memory of this process
//   read            a read
//   close           close the handle
//   hold:PATH       open PATH to read, and keep it open
//   held            what is left to read of it, in bytes
//   sleep:MS        wait

use layout::FS_OPEN;
use layout::IO_LOGNAME;
use layout::IO_LOGSET;
use layout::IO_READ;
use layout::IO_WRITE;
use layout::LOG_NAME_MAX;
use layout::O_RDWR;
use layout::PAGE;
use layout::SYS_BRK;
use layout::SYS_CALL;
use layout::SYS_IOCALL;
use trystd::env;
use trystd::error;
use trystd::fd;
use trystd::fs;
use trystd::io;
use trystd::log;
use trystd::thread;
use trystd::time;

// lib/fs.s, and lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;
extern fn fs_server() -> Word;

// What the second thread writes, and to where, set before it starts.
static mut TEXT: Option[(Word, Vec[Tryte])] = None;
static mut STACK: [Word; 600] = [0; 600];

// A call on descriptor `fd` with `text` and its length.
fn iocall(fd: Word, op: Word, text: [Tryte]) -> Word {
    // SAFETY: logd reads the trytes of text, which the borrow keeps in place,
    // and none if it is empty.
    unsafe {
        let at = if text.len() == 0 { 0 } else { builtin::addr(text[0]) as Word };
        tst_sys(SYS_IOCALL, fd, op, at, text.len(), 0)
    }
}

pub fn thread(_arg: Word) -> Word {
    // SAFETY: the first thread only waits for this one.
    unsafe {
        match TEXT {
            Some((fd, text)) => iocall(fd, IO_WRITE, text[..]),
            None => 0,
        }
    }
}

fn by_thread(fd: Word, sink text: Vec[Tryte]) -> Result[Word, Word] {
    // SAFETY: no thread runs but this one until tst_thread, and STACK is that
    // one's alone until it is joined.
    let tid = unsafe {
        TEXT = Some((fd, text));
        thread::tst_thread(0, builtin::addr(STACK[599]) as Word + 3)
    };
    thread::join(tid)
}

// `text` with \r and \n as the bytes they stand for.
fn unescaped(text: [Tryte]) -> Vec[Tryte] {
    let mut out: Vec[Tryte] = Vec::new();
    for t in text {
        let n = out.len();
        if n > 0 && out[n - 1] == '\\' && (t == 'r' || t == 'n') {
            out[n - 1] = if t == 'r' { 13 } else { '\n' };
        } else {
            out.push(t);
        }
    }
    out
}

// `n` of `t`, and a newline.
fn line(t: Tryte, n: Word) -> Vec[Tryte] {
    let mut out: Vec[Tryte] = Vec::new();
    for _ in 0..n {
        out.push(t);
    }
    out.push('\n');
    out
}

fn set(fd: Word, rules: [Tryte]) -> Word {
    let mut words: [Word; 4] = [0; 4];
    let mut i = 0;
    let mut start = 0;
    for end in 0..rules.len() + 1 {
        if end == rules.len() || rules[end] == ',' {
            words[i] = parse_word(rules[start..end]).unwrap();
            i += 1;
            start = end + 1;
        }
    }
    // SAFETY: logd reads the four words, alive for the call.
    unsafe { tst_sys(SYS_IOCALL, fd, IO_LOGSET, builtin::addr(words[0]) as Word, 0, 0) }
}

// With no memory of the heap's: it also runs when `eat` has taken it all.
fn many(fd: Word, n: Word) -> Word {
    let mut failed = 0;
    for i in 1..n + 1 {
        let mut text: [Tryte; 18] = ['\n'; 18];
        let mut at = text.len() - 1;
        let mut left = i;
        while left > 0 {
            at -= 1;
            text[at] = ('0' as Word + left % 10) as Tryte;
            left /= 10;
        }
        for t in " enil" {
            at -= 1;
            text[at] = t;
        }
        if iocall(fd, IO_WRITE, text[at..]) != text.len() - at {
            failed += 1;
        }
    }
    failed
}

// How many of `times` new handles did not take an unfinished line of `size`.
fn unfinished(size: Word, times: Word) -> Word {
    let text: [Tryte; 4000] = ['p'; 4000];
    let mut failed = 0;
    for _ in 0..times {
        let wrote = log::open("soak").map(fn(f) iocall(f.into_fd(), IO_WRITE, text[..size]));
        if wrote != Ok(size) {
            failed += 1;
        }
    }
    failed
}

fn soak() -> Word {
    unfinished(4000, 6) + unfinished(2000, 5) + unfinished(1000, 5) + unfinished(500, 8)
        + unfinished(250, 8) + unfinished(120, 8) + unfinished(60, 8) + unfinished(30, 10)
        + unfinished(8, 8)
}

fn logs(n: Word) -> Word {
    let mut failed = 0;
    for i in 0..n {
        let mut name: [Tryte; LOG_NAME_MAX] = ['a'; LOG_NAME_MAX];
        name[0] = ('a' as Word + i / 26) as Tryte;
        name[1] = ('a' as Word + i % 26) as Tryte;
        let wrote = log::open(name[..]).map(fn(f) iocall(f.fd(), IO_WRITE, "hello\n"));
        if wrote != Ok(6) {
            failed += 1;
        }
    }
    failed
}

fn each(args: env::Args) -> Result[(), Word] {
    let mut fd = -1;
    let mut held = -1;
    for i in 1..args.count() {
        let arg = args.at(i);
        let end = arg.position(fn(t) t == ':').unwrap_or(arg.len());
        let op = arg[..end];
        let rest = arg[(end + 1).min(arg.len())..];
        let number = fn() parse_word(rest).unwrap();
        let gave = if op.same("open") {
            // To read and write, which log::open does not ask for.
            let path = "/dev/log\0";
            // SAFETY: the path is a string ended by a 0.
            let got = unsafe {
                tst_sys(SYS_CALL, fs_server(), FS_OPEN, builtin::addr(path[0]) as Word, O_RDWR, 0)
            };
            if got < 0 {
                println("open: {}", error::words(got));
                continue;
            }
            fd = got;
            0
        } else if op.same("name") {
            iocall(fd, IO_LOGNAME, rest)
        } else if op.same("set") {
            set(fd, rest)
        } else if op.same("say") {
            let mut text = Vec::of(rest);
            text.push('\n');
            iocall(fd, IO_WRITE, text[..])
        } else if op.same("part") {
            iocall(fd, IO_WRITE, unescaped(rest)[..])
        } else if op.same("thread") {
            by_thread(fd, unescaped(rest))?
        } else if op.same("many") {
            many(fd, number())
        } else if op.same("burst") {
            let mut text: Vec[Tryte] = Vec::new();
            for _ in 0..number() {
                text.append(line('b', 79)[..]);
            }
            iocall(fd, IO_WRITE, text[..])
        } else if op.same("long") {
            iocall(fd, IO_WRITE, line('x', number())[..])
        } else if op.same("eat") {
            // SAFETY: brk names no memory, and takes none back.
            unsafe {
                let mut top = tst_sys(SYS_BRK, 0, 0, 0, 0, 0);
                while top >= 0 {
                    top = tst_sys(SYS_BRK, top + PAGE, 0, 0, 0, 0);
                }
            }
            0
        } else if op.same("soak") {
            soak()
        } else if op.same("logs") {
            logs(number())
        } else if op.same("bad") {
            // SAFETY: logd's copy from address 0 is to fail.
            unsafe { tst_sys(SYS_IOCALL, fd, IO_WRITE, 0, 10, 0) }
        } else if op.same("read") {
            let mut buf: [Tryte; 8] = [0; 8];
            // SAFETY: logd writes at most the 8 trytes of buf.
            unsafe { tst_sys(SYS_IOCALL, fd, IO_READ, builtin::addr_mut(buf[0]) as Word, 8, 0) }
        } else if op.same("close") {
            fd::close(fd);
            0
        } else if op.same("hold") {
            held = fs::open(rest)?.into_fd();
            0
        } else if op.same("held") {
            let mut all: Vec[Tryte] = Vec::new();
            io::read_to_end(held, inout all)?;
            all.len()
        } else if op.same("sleep") {
            time::sleep_nanos(number() as DWord * 1000000);
            continue;
        } else {
            return Err(layout::E_INVAL);
        };
        println("{} {}", op, gave);
    }
    Ok(())
}

pub fn run(argc: Word, argv: Word) -> Word {
    match each(env::args(argc, argv)) {
        Ok(_) => 0,
        Err(e) => {
            error::failed("logc", e);
            1
        }
    }
}
