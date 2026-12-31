// httpd [-n COUNT] [-p PORT]: serve files over HTTP/1.1 on PORT, or 80, from
// the directory `wwwroot`, or that of the vhost whose name a request's host
// is (config.tst: the settings, which svcd makes of a service file). It serves
// COUNT requests and ends, or for ever. docs/kernel.md, httpd, says what it
// answers and logs.
//
// It says its URL on standard output and closes that, so that a pipe can hand
// it on (`httpd -n 1 | fetch -`), and logs on standard error.
//
// The first thread accepts connections and puts them in line for the
// `workers`, each a thread that serves one at a time; one more, the logger,
// writes the log. The last worker to stop closes the log, and the logger ends
// httpd once that is written.

mod access;
mod answer;
mod ascii;
mod body;
mod cache;
mod config;
mod connection;
mod conns;
mod date;
mod escape;
mod log;
mod mime;
mod path;
mod reply;
mod request;
mod shared;
mod status;
mod utf8;

use config::Config;
use connection::Worker;
use conns::Caller;
use layout::E_NOMEM;
use layout::LISTEN_DEFAULT;
use layout::NTCP;
use layout::UNRESERVED;
use shared::Shared;
use trystd::env;
use trystd::env::Args;
use trystd::error;
use trystd::fd;
use trystd::fs;
use trystd::io;
use trystd::io::STDOUT;
use trystd::net;
use trystd::net::Address;
use trystd::net::End;
use trystd::process;
use trystd::thread;
use trystd::time;

// The most connections the port may hold at once: with sshd's, a listener's
// usual limit, and as many to spare, for `nc -l` or a daemon to come, all
// that ipd reserves. It drops a SYN past the limit, so a burst of clients here
// cannot lock sshd out.
const LISTEN_MAX: Word = NTCP - UNRESERVED - 2 * LISTEN_DEFAULT;

// Words of a thread's stack: 702 is the most that tests/test_httpd.py had a
// worker take, 2026-12-31. Below it is other heap, so an overflow is not
// caught.
const STACK: Word = 2187;
// The logger's argument to `thread`; a worker's is its number, from 1.
const LOGGER: Word = 0;

// What the threads share, and their stacks: both are made before there is a
// second thread, and last as long as httpd.
static mut SHARED: Option[Shared] = None;
static mut STACKS: Option[Vec[Vec[Word]]] = None;

pub fn thread(number: Word) -> Word {
    // SAFETY: SHARED does not change once there are threads, but for what is
    // in its atomics and behind its locks.
    unsafe { run_thread(number, SHARED) }
    0
}

fn run_thread(number: Word, shared: Option[Shared]) {
    if let Some(s) = shared {
        if number == LOGGER {
            s.log.write_out();
            process::exit(0);
        } else {
            work(s);
        }
    }
}

// A worker: serve connections until there are no more to come.
fn work(shared: Shared) {
    let mut worker = Worker::new();
    while let Some(caller) = shared.conns.next() {
        let end = caller.from_;
        // Once the count is reached, what is still in line is closed unread.
        let done: Result[(), Word] = if shared.has_ended() { Ok(()) } else { worker.serve(caller, shared) };
        drop(caller);
        shared.closed();
        if let Err(e) = done {
            shared.log.line(format("httpd: {}: {}\n", end, words(e)[..])[..]);
        }
        if shared.has_ended() {
            shared.conns.close();
        }
    }
    if shared.stopped() {
        shared.log.close();
    }
}

pub fn run(argc: Word, argv: Word) -> Word {
    let (count, port) = match options(env::args(argc, argv)) {
        Some(got) => got,
        None => {
            io::eprint("usage: httpd [-n COUNT] [-p PORT]");
            return 2;
        }
    };
    match serve(count, port) {
        Ok(_) => 0,
        Err(why) => {
            io::eprint(format("httpd: {}", why[..])[..]);
            1
        }
    }
}

// How many requests to serve, None for no end, and the port.
fn options(args: Args) -> Option[(Option[Word], Word)] {
    let mut count: Option[Word] = None;
    let mut port = 80;
    let mut i = 1;
    while i < args.count() {
        if i + 1 == args.count() {
            return None;
        }
        if args.at(i).same("-n") {
            count = Some(parse_word(args.at(i + 1)).filter(fn(n) n >= 0)?);
        } else if args.at(i).same("-p") {
            port = net::port(args.at(i + 1))?;
        } else {
            return None;
        }
        i += 2;
    }
    Some((count, port))
}

fn words(code: Word) -> String {
    let mut why = String::new();
    error::say(inout why, code);
    why
}

// The settings in the environment.
fn settings() -> Result[Config, String] {
    let mut config = Config::standard();
    let vars = env::vars();
    for i in 0..vars.count() {
        let entry = vars.at(i);
        if let Some(n) = entry.position(fn(t) t == '=') {
            config.set(entry[..n], entry[n + 1..])?;
        }
    }
    config.check()?;
    is_directory(config.root[..])?;
    for v in config.vhosts[..] {
        is_directory(v.root[..])?;
    }
    Ok(config)
}

fn is_directory(root: [Tryte]) -> Result[(), String] {
    match fs::stat(root) {
        Ok(stat) => if stat.is_dir() { Ok(()) } else { Err(format("{}: not a directory", root)) },
        Err(e) => Err(format("{}: {}", root, words(e)[..])),
    }
}

fn serve(count: Option[Word], port: Word) -> Result[(), String] {
    let config = settings()?;
    let workers = config.workers;
    // Those being served, as many in line, and one in this thread's hand.
    let limit = (2 * workers + 1).min(LISTEN_MAX);
    let address = listen(port, limit).map_err(fn(e) words(e))?;
    let url = format("http://{}/\n", End { address: address, port: port });
    io::write_all(STDOUT, url[..]).map_err(fn(e) words(e))?;
    // So that who reads it sees its end.
    fd::close(STDOUT);
    if count.is_some_and(fn(n) n == 0) {
        return Ok(());
    }
    // SAFETY: there is one thread.
    unsafe {
        SHARED = Some(Shared::new(config, count, limit));
        STACKS = Some(Vec::new());
    }
    for number in LOGGER..workers + 1 {
        start(number).map_err(fn(e) words(e))?;
    }
    // SAFETY: as in thread.
    let ended = unsafe { accept(SHARED) };
    ended.map_err(fn(e) words(e))
}

// Listen on `port`: the machine's address.
fn listen(port: Word, limit: Word) -> Result[Address, Word] {
    net::listen(port, limit)?;
    Ok(net::config()?.address)
}

// Start thread `number`.
fn start(number: Word) -> Result[(), Word] {
    let mut stack: Vec[Word] = Vec::new();
    if !stack.try_reserve(STACK) {
        return Err(E_NOMEM);
    }
    stack.push(0); // the first word, to have its address
    // SAFETY: there is room for STACK words from the first on, which are the
    // thread's alone: STACKS, which this thread alone reaches, holds them for
    // as long as httpd runs.
    let tid = unsafe {
        let top = builtin::addr(stack[0]) as Word + 3 * STACK;
        hold(stack, inout STACKS);
        thread::tst_thread(number, top)
    };
    if tid < 0 { Err(tid) } else { Ok(()) }
}

fn hold(sink stack: Vec[Word], inout stacks: Option[Vec[Vec[Word]]]) {
    if let Some(stacks) = stacks {
        stacks.push(stack);
    }
}

// Put the connections that come in line, for ever, or the error that ends it.
fn accept(shared: Option[Shared]) -> Result[(), Word] {
    if let Some(s) = shared {
        loop {
            let (stream, end) = net::accept()?;
            s.accepted();
            if !s.conns.add(Caller { stream: stream, from_: end }) {
                break;
            }
        }
    }
    // The count is reached. Nothing wakes an accept, so the logger ends httpd,
    // and this thread with it: until then who comes is closed at once, and not
    // left to wait in ipd.
    loop {
        if net::accept().is_err() {
            time::sleep_until(time::ticks() + 1000000);
        }
    }
}
