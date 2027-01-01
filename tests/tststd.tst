// tststd WHAT ARG...: tryst/trystd from inside, a part at a time, for
// tests/test_trystd_tryst.py. It exits with what went wrong's code, made
// positive, if a call failed.

use layout::NDESC;
use trystd::env;
use trystd::env::Args;
use trystd::fs;
use trystd::fs::Dir;
use trystd::io;
use trystd::io::Out;
use trystd::time;
use trystd::time::Utc;

// Each entry as its value, and where the name ARG is.
fn vars(args: Args) {
    let v = env::vars();
    for i in 0..v.count() {
        println("{}", env::value(v.at(i)));
    }
    match v.find(args.at(2)) {
        Some(i) => println("at {}", i),
        None => println("none"),
    }
}

fn utc(args: Args) {
    for i in 2..args.count() {
        let t = Utc::of(parse_word(args.at(i)).unwrap());
        print("{:04}-{:02}-{:02} ", t.year, t.month, t.day);
        print("{:02}:{:02}:{:02} ", t.hour, t.minute, t.second);
        println("{} {:03}", t.weekday, t.yday);
    }
}

fn stat(args: Args) -> Result[(), Word] {
    for i in 2..args.count() {
        let s = fs::stat(args.at(i))?;
        println(
            "{} {} {} {} {} {} {} {} {}",
            s.kind, s.links, s.size, s.mode, s.uid, s.gid, s.mtime.secs, s.is_dir(), s.is_device(),
        );
    }
    Ok(())
}

fn dir(args: Args) -> Result[(), Word] {
    let mut d = Dir::open(args.at(2))?;
    let mut name = String::new();
    while d.next(inout name)? {
        println("{}", name);
    }
    println("then {}", name); // as it was
    Ok(())
}

// Open ARG more often than there are descriptors: each is closed as its
// File goes, on the way out of the loop's body or by a `?`.
fn reopen(args: Args) -> Result[(), Word] {
    for i in 0..NDESC + 5 {
        let f = fs::open(args.at(2))?;
        if early(f.fd(), args.at(2)).is_ok() {
            println("read a directory");
        }
    }
    Ok(())
}

fn early(fd: Word, path: [Tryte]) -> Result[Word, Word] {
    let f = fs::open(path)?;
    let mut buf: [Tryte; 3] = [0; 3];
    io::read(f.fd(), inout buf[..])
}

fn with_a_0(args: Args) -> Result[(), Word] {
    let mut path = String::of(args.at(2));
    path.push(0);
    path.append("x");
    fs::open(path.as_str())?;
    Ok(())
}

// Copy ARG 2 to ARG 3 through the heap, and say how much there was.
fn copy(args: Args) -> Result[(), Word] {
    let mut text: Vec[Tryte] = Vec::new();
    text.push('>');
    let f = fs::open(args.at(2))?;
    io::read_to_end(f.fd(), inout text)?;
    let to = fs::create(args.at(3))?;
    let mut out = Out::to(to.fd());
    out.str(text[..]);
    write(inout out, "{}{:>4}", text.len() - 1, -5);
    out.flush()
}

// Write to standard output, which is open only to read.
fn refused() -> Result[(), Word] {
    let mut out = Out::to(io::STDOUT);
    out.str("lost");
    let first = out.flush();
    assert(out.flush().is_err()); // though there is nothing left to write
    first
}

// More than a pipe or a disk block holds, in writes of 81 trytes, so that
// one finds a pipe (729) with no room at all.
fn long() {
    for i in 0..400 {
        println("line {:075}", i);
    }
}

// Copy standard input to standard output once there is a file ARG.
fn late(args: Args) -> Result[(), Word] {
    while fs::stat(args.at(2)).is_err() {}
    let mut buf: [Tryte; 243] = [0; 243];
    loop {
        let n = io::read(io::STDIN, inout buf[..])?;
        if n == 0 {
            return Ok(());
        }
        io::write_all(io::STDOUT, buf[..n])?;
    }
}

// Print a line, and end once there is a file ARG.
fn hold(args: Args) {
    println("cab");
    while fs::stat(args.at(2)).is_err() {}
}

// Sleep past the largest word of ticks, in steps: the first wake after a
// long idle catches up the load averages.
fn wide() -> Result[(), Word] {
    let most: DWord = 3812798742493; // (3^27 - 1) / 2
    time::sleep_until(most - 1000000);
    time::sleep_until(most - 100000);
    let short = time::ticks() < most;
    let until = most + 100000;
    time::sleep_until(until);
    let woke = time::ticks();
    // The high word is 1 now.
    time::sleep_until(woke + 50000);
    let again = time::ticks();
    println("{} {} {}", short, woke >= until, again >= woke + 50000);
    println("{}", again < until + 1000000);
    Ok(())
}

fn which(args: Args) -> Result[(), Word] {
    let what = args.at(1);
    if what.same("vars") { vars(args); return Ok(()); }
    if what.same("utc") { utc(args); return Ok(()); }
    if what.same("long") { long(); return Ok(()); }
    if what.same("hold") { hold(args); return Ok(()); }
    if what.same("stat") { return stat(args); }
    if what.same("dir") { return dir(args); }
    if what.same("reopen") { return reopen(args); }
    if what.same("zero") { return with_a_0(args); }
    if what.same("copy") { return copy(args); }
    if what.same("late") { return late(args); }
    if what.same("wide") { return wide(); }
    if what.same("exit") { return Err(-parse_word(args.at(2)).unwrap()); }
    refused()
}

pub fn run(argc: Word, argv: Word) -> Word {
    match which(env::args(argc, argv)) {
        Ok(_) => 0,
        Err(e) => -e,
    }
}
