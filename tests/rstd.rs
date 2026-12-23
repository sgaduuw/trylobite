//! rstd [net | threads | modes]: a test of trystd, the Rust system library, from
//! the inside: each check prints a line saying what it found, which
//! tests/test_trystd.py compares with what it should be. With `net`, the
//! sockets too, against the IP server's echo service on port 7 (a
//! machine with a link); with `threads`, threads and their locks alone;
//! with `modes`, the umask and the modes of new files and directories.
#![no_std]

use trynum::{B32, B64, Word};
use trystd::fs::{self, DirBuilder, File, OpenOptions};
use trystd::io::form::Oct;
use trystd::io::{BufReader, SeekFrom};
use trystd::net::{Ipv4Addr, SocketAddrV4, TcpStream, UdpSocket};
use trystd::prelude::*;
use trystd::process::{Command, ExitStatus, Stdio};
use trystd::sync::{Arc, Condvar, Mutex, PoisonError};

trystd::main!(run);

// What `{:?}` and `{}` wrote before this program left core::fmt (#223),
// written by hand, so that tests/test_trystd.py reads the same lines.

/// `s` in double quotes, escaped as `{:?}` escaped it, except a single quote,
/// which none of these strings has.
fn quoted(s: &str) -> String {
    let mut out = String::from("\"");
    out.extend(s.escape_debug());
    out.push('"');
    out
}

/// A list of strings as `{:?}` wrote one: ["a", "b"].
fn list<S: AsRef<str>>(items: &[S]) -> String {
    let mut out = String::from("[");
    for (k, s) in items.iter().enumerate() {
        if k > 0 {
            out.push_str(", ");
        }
        out.push_str(&quoted(s.as_ref()));
    }
    out.push(']');
    out
}

/// "true" or "false", as `{}` wrote a bool.
fn yes(b: bool) -> &'static str {
    if b { "true" } else { "false" }
}

/// A count std's traits give in binary (`io::copy`, `stream_position`),
/// as a word: every count here is far inside one.
fn count(n: B64) -> Word {
    n.to_be_bytes().into_iter().fold(Word::ZERO, |w, o| w * Word::new(256) + Word::from(o))
}

/// A permission mode in octal, as `{:o}` wrote it.
fn oct(m: Word) -> Oct {
    Oct(B32::wrapping_from_word(m))
}

/// How a child ended, as ExitStatus's Display wrote an exit: `exit N`.
fn status(line: &mut Line, s: ExitStatus) -> &mut Line {
    match s.code() {
        Some(c) => line.str("exit ").emit(c),
        None => line.str("not an exit"),
    }
}

/// An address and port, as SocketAddrV4's Display wrote them: a.b.c.d:p.
fn socket(line: &mut Line, a: SocketAddrV4) -> &mut Line {
    line.ip(*a.ip()).byte(b':').emit(a.port())
}

fn run() -> io::Result<()> {
    let args: Vec<&str> = env::args().collect();
    sayln!("args ", &*list(&args));
    if args.get(1) == Some(&"threads") {
        threads()?;
        sayln!("done");
        return Ok(());
    }
    if args.get(1) == Some(&"modes") {
        modes()?;
        sayln!("done");
        return Ok(());
    }
    files()?;
    directories()?;
    processes()?;
    if args.get(1) == Some(&"net") {
        sockets()?;
    }
    sayln!("done");
    Ok(())
}

fn modes() -> io::Result<()> {
    let old = fs::umask(Word::new(0o027))?;
    sayln!("umask ", oct(old), " ", oct(fs::get_umask()?));
    OpenOptions::new().write(true).create(true).mode(Word::new(0o666)).open("/m1")?;
    DirBuilder::new().mode(Word::new(0o777)).create("/m2")?;
    fs::create_dir("/m3")?;
    File::create("/m4")?;
    let mode = |p: &str| -> io::Result<Word> { Ok(fs::metadata(p)?.permissions().mode()) };
    sayln!("modes ", oct(mode("/m1")?), " ", oct(mode("/m2")?), " ", oct(mode("/m3")?), " ", oct(mode("/m4")?));
    // 0o1000 is past the permission bits; -1 is KEEP_ID, which would be
    // a read, so umask refuses it itself.
    let kind = |r: io::Result<Word>| r.err().map(|e| e.kind());
    let (a, b) = (kind(fs::umask(Word::new(0o1000))), kind(fs::umask(Word::new(-1))));
    let name = |k: Option<io::ErrorKind>| k.map_or("none", kind_name);
    Line::new().str("refused ").str(name(a)).str(" ").str(name(b)).print().ok();
    sayln!("kept ", oct(fs::get_umask()?));
    Ok(())
}

fn files() -> io::Result<()> {
    fs::write("/t1", "one\ntwo\n")?;
    let mut f = OpenOptions::new().append(true).open("/t1")?;
    f.write_all(b"three 3\n")?;
    drop(f);
    sayln!("read ", &*quoted(&fs::read_to_string("/t1")?));
    sayln!("len ", fs::metadata("/t1")?.len());
    let lines: Vec<String> = BufReader::new(File::open("/t1")?)
        .lines()
        .collect::<io::Result<_>>()?;
    sayln!("lines ", &*list(&lines));
    let mut f = File::open("/t1")?;
    f.seek(SeekFrom::Start(4))?;
    let mut word = [0u8; 3];
    f.read_exact(&mut word)?;
    let at = count(B64::from_u64(f.stream_position()?));
    sayln!("seek ", &*quoted(core::str::from_utf8(&word).unwrap()), " at ", at);
    match File::open("/missing") {
        Ok(_) => sayln!("missing opened"),
        Err(e) => {
            Line::new().str("missing ").str(kind_name(e.kind())).str(": ").error(&e).print().ok();
        }
    }
    match OpenOptions::new().write(true).create_new(true).open("/t1") {
        Ok(_) => sayln!("create_new made it"),
        Err(e) => {
            Line::new().str("create_new ").str(kind_name(e.kind())).print().ok();
        }
    }
    match File::create("/t1").and_then(|mut f| f.read(&mut word)) {
        Ok(_) => sayln!("read a write-only file"),
        Err(e) => sayln!("write-only read: ", &e),
    }
    sayln!("copy ", fs::copy("/notes", "/t2")?);
    copy_in_chunks()?;
    fs::rename("/t2", "/t3")?;
    sayln!("renamed ", yes(fs::exists("/t2")?), " ", fs::read_to_string("/t3")?.trim_end());
    fs::remove_file("/t3")?;
    sayln!("removed ", yes(fs::exists("/t3")?));
    Ok(())
}

/// A writer that counts the write calls it passes on.
struct Counted<W> {
    inner: W,
    writes: usize,
}

impl<W: Write> Write for Counted<W> {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.writes += 1;
        self.inner.write(buf)
    }
}

/// io::copy of a one-block file: each write call into a committed block
/// copies and sums the whole block, so the number of calls is the cost.
fn copy_in_chunks() -> io::Result<()> {
    let data: Vec<u8> = (0..19_683usize).map(|i| (i % 251) as u8).collect();
    fs::write("/big", &data)?;
    let mut out = Counted { inner: File::create("/big2")?, writes: 0 };
    let n = count(B64::from_u64(io::copy(&mut File::open("/big")?, &mut out)?));
    drop(out.inner);
    let same = fs::read("/big2")? == data;
    sayln!("copied ", n, " in ", out.writes, " writes, same ", yes(same));
    fs::remove_file("/big")?;
    fs::remove_file("/big2")?;
    Ok(())
}

fn directories() -> io::Result<()> {
    fs::create_dir("/d")?;
    fs::write("/d/b", "bee")?;
    fs::create_dir("/d/a")?;
    env::set_current_dir("/d")?;
    sayln!("cwd ", &*env::current_dir()?);
    sayln!("relative ", &*fs::read_to_string("b")?);
    let mut names: Vec<String> = fs::read_dir(".")?
        .map(|e| {
            let e = e?;
            let slash = if e.metadata()?.is_dir() { "/" } else { "" };
            Ok([&*e.file_name(), slash].concat())
        })
        .collect::<io::Result<_>>()?;
    names.sort();
    sayln!("entries ", &*list(&names));
    match fs::remove_dir("/d") {
        Ok(()) => sayln!("removed a full directory"),
        Err(e) => sayln!("remove_dir: ", &e),
    }
    env::set_current_dir("/")?;
    fs::remove_file("/d/b")?;
    fs::remove_dir("/d/a")?;
    fs::remove_dir("/d")?;
    sayln!("gone ", yes(fs::exists("/d")?));
    Ok(())
}

fn processes() -> io::Result<()> {
    let out = Command::new("echo").args(["from", "a child"]).output()?;
    let mut line = Line::new();
    line.str("output ").str(&quoted(&String::from_utf8_lossy(&out.stdout))).byte(b' ');
    status(&mut line, out.status).print().ok();
    let s = Command::new("/bin/fail").status()?;
    let mut line = Line::new();
    status(line.str("fail "), s).str(" ");
    match s.code() {
        Some(c) => line.str("Some(").emit(c).str(")"),
        None => line.str("None"),
    };
    line.str(" ").str(yes(s.success())).print().ok();
    let mut child = Command::new("wc")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()?;
    child
        .stdin
        .as_mut()
        .unwrap()
        .write_all(b"one two\nthree\n")?;
    let out = child.wait_with_output()?;
    sayln!("wc ", &*quoted(&String::from_utf8_lossy(&out.stdout)));
    Command::new("echo")
        .arg("into a file")
        .stdout(File::create("/t4")?)
        .status()?;
    sayln!("redirected ", &*quoted(&fs::read_to_string("/t4")?));
    match Command::new("nosuch").status() {
        Ok(s) => {
            status(Line::new().str("nosuch ran: "), s).print().ok();
        }
        Err(e) => sayln!("nosuch: ", &e),
    }
    // This program's own standard output is as it was.
    sayln!("still here, process ", yes(trystd::process::id() > Word::ZERO));
    // Root starts a program file as another user: id says so. Then with
    // every id named, the real ones distinct from the effective, so that
    // id shows each field reached its own id.
    use trystd::process::RunAs;
    let w = Word::new;
    let as7 = RunAs { uid: Some(w(7)), ..RunAs::default() };
    let s = trystd::process::spawn_file_as(b"/bin/id", b"id\0", as7)?.wait()?;
    status(Line::new().str("as 7 "), s).print().ok();
    let all = RunAs { uid: Some(w(7)), gid: Some(w(5)), ruid: Some(w(8)), rgid: Some(w(6)) };
    let s = trystd::process::spawn_file_as(b"/bin/id", b"id\0", all)?.wait()?;
    status(Line::new().str("as 7 5 8 6 "), s).print().ok();
    // Ids past an i32 reach the child whole (#223): cut, 2^32 would be
    // root's 0 and 2^32 - 1 KEEP_ID, which keeps root.
    let big = RunAs { uid: Some(w(4_294_967_295)), ruid: Some(w(4_294_967_296)), ..RunAs::default() };
    let s = trystd::process::spawn_file_as(b"/bin/id", b"id\0", big)?.wait()?;
    sayln!("as 2^32 - 1 exit ", s.code().unwrap_or(-w(1)));
    machine()
}

/// An error kind's name, as `{:?}` printed it before ErrorKind's Debug
/// became test-only (#221): the ones this program meets.
fn kind_name(k: io::ErrorKind) -> &'static str {
    match k {
        io::ErrorKind::NotFound => "NotFound",
        io::ErrorKind::AlreadyExists => "AlreadyExists",
        io::ErrorKind::InvalidInput => "InvalidInput",
        _ => "another kind",
    }
}

fn machine() -> io::Result<()> {
    use trystd::os;
    let me = os::process(trystd::process::id());
    let (name, state) = me.as_ref().map_or(("none", "none"), |p| (p.name(), p.state.name()));
    Line::new().str("os me ").str(name).str(" ").str(state).print().ok();
    // As `{:?}` wrote an Option<(String, Option<pid>)>.
    let mut line = Line::new();
    line.str("os init ");
    match os::process(Word::ZERO) {
        None => line.str("None"),
        Some(p) => {
            line.str("Some((").str(&quoted(p.name())).str(", ");
            match p.parent() {
                None => line.str("None"),
                Some(w) => line.str("Some(").emit(w).str(")"),
            };
            line.str("))")
        }
    };
    line.print().ok();
    let info = os::info();
    sayln!(
        "os info ",
        yes(info.free_pages() <= info.pages()),
        " ",
        yes(info.processes() >= Word::new(9)),
        " ",
        info.release()
    );
    // A report says the same once it has moved: remove(0) moves the rest
    // of a Vec down.
    let mut infos = Vec::from([os::info(), os::info()]);
    let said = |i: &os::SysInfo| (i.pages(), i.slots(), i.harts(), i.booted());
    let was = said(&infos[1]);
    infos.remove(0);
    sayln!("os moved ", yes(said(&infos[0]) == was), " ", infos[0].release());
    sayln!("os log ", yes(os::log()?.starts_with(b"trylobite: ")));
    sayln!("os hart ", yes(os::hart(Word::ZERO).is_some_and(|h| h.started() <= h.time())));
    let a = trystd::time::Instant::now();
    let wait = trystd::time::Duration::from_micros(Word::new(1500));
    trystd::thread::sleep(wait);
    let b = trystd::time::Instant::now();
    let d = trystd::time::Duration::new(Word::ONE, Word::new(999_999_999));
    sayln!(
        "instant ",
        yes(b - a >= wait),
        " ",
        yes(a.duration_since(b) == trystd::time::Duration::ZERO && a.checked_duration_since(b).is_none()),
        " ",
        yes((a + d) - d == a && (a + d) - a == d),
        " ",
        yes(trystd::time::uptime() >= b - a)
    );
    Ok(())
}

fn sockets() -> io::Result<()> {
    let ours = trystd::net::local_address()?;
    Line::new().str("address ").ip(ours).print().ok();
    let c = trystd::net::config()?;
    let mut line = Line::new();
    line.str("config ").ip(c.address).byte(b'/').emit(Word::from(c.prefix)).str(" ");
    match c.gateway {
        Some(g) => line.str("Some(\"").ip(g).str("\")"),
        None => line.str("None"),
    };
    line.print().ok();
    sayln!("ping ", yes(trystd::net::ping(ours, Word::ONE, Word::new(100_000)).is_ok()));
    let mut udp = UdpSocket::bind("0.0.0.0:0")?;
    udp.set_read_timeout_ticks(Some(Word::new(2_000_000)))?;
    let echo = SocketAddrV4::new(ours, Word::new(7)).ok_or(io::Error::from_raw(trystd::sys::word::E_INVAL))?;
    udp.send_to(b"ping over udp", echo)?;
    let mut buf = [0u8; 64];
    let (n, from) = udp.recv_from(&mut buf)?;
    sayln!("udp ", &*quoted(core::str::from_utf8(&buf[..n]).unwrap()), " from port ", from.port());
    let mut tcp = TcpStream::connect(echo)?;
    tcp.write_all(b"ping over tcp")?;
    tcp.shutdown(trystd::net::Shutdown::Write)?;
    let mut back = String::new();
    tcp.read_to_string(&mut back)?;
    let mut line = Line::new();
    line.str("tcp ").str(&quoted(&back)).str(" from ");
    socket(&mut line, tcp.peer_addr()?).print().ok();
    match TcpStream::connect("10.0.0.2:9000") {
        Ok(_) => sayln!("port 9000 answered"),
        Err(e) => sayln!("port 9000: ", &e),
    }
    let bad = yes("1.2.3".parse::<Ipv4Addr>().is_err());
    Line::new().str("parse ").str(bad).str(" ").ip(Ipv4Addr::new(192, 0, 2, 200)).print().ok();
    Ok(())
}

fn threads() -> io::Result<()> {
    let h = thread::spawn(|| Word::new(6) * Word::new(7));
    sayln!("joined ", h.join()?);

    // A count three threads add to, behind a lock.
    let n = Arc::new(Mutex::new(Word::ZERO));
    let hs: Vec<_> = (0..3)
        .map(|_| {
            let n = n.clone();
            thread::spawn(move || {
                for _ in 0..200 {
                    *n.lock().unwrap_or_else(PoisonError::into_inner) += Word::ONE;
                    thread::yield_now();
                }
            })
        })
        .collect();
    for h in hs {
        h.join()?;
    }
    sayln!("counted ", *n.lock().unwrap_or_else(PoisonError::into_inner));

    // A thread asleep on a Condvar until the flag is set.
    let pair = Arc::new((Mutex::new(false), Condvar::new()));
    let theirs = pair.clone();
    let h = thread::spawn(move || {
        let (m, c) = &*theirs;
        *c.wait_while(m.lock().unwrap_or_else(PoisonError::into_inner), |ready| !*ready).unwrap_or_else(PoisonError::into_inner)
    });
    {
        let (m, c) = &*pair;
        *m.lock().unwrap_or_else(PoisonError::into_inner) = true;
        c.notify_one();
    }
    sayln!("woken ", yes(h.join()?));

    // Its own number, its process's, and its process's directory.
    let (tid, pid) = thread::spawn(|| (thread::current_id(), trystd::process::id())).join()?;
    sayln!("numbers: own ", yes(tid != pid), " process same ", yes(pid == trystd::process::id()));
    fs::create_dir("/thr")?;
    env::set_current_dir("/thr")?;
    fs::write("f", "in thr\n")?;
    let read = thread::spawn(|| fs::read_to_string("f")).join()?;
    let mut line = Line::new();
    line.str("relative ");
    match read {
        Ok(s) => line.str("Ok(").str(&quoted(&s)).str(")"),
        Err(e) => line.str("Err(").error(&e).str(")"),
    };
    line.print().ok();
    env::set_current_dir("/")?;

    // More threads than the process table has slots, half of them let
    // go without join: their slots come back all the same.
    for k in 0..40 {
        let h = thread::Builder::new().stack_size(1000).spawn(move || k)?;
        if k % 2 == 0 {
            drop(h);
            thread::yield_now();
        } else {
            h.join()?;
        }
    }
    sayln!("forty threads");
    thread::spawn(|| sayln!("printed by a thread")).join()?;
    Ok(())
}
