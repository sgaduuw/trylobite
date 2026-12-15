//! rstd [net | threads | modes]: a test of trystd, the Rust system library, from
//! the inside: each check prints a line saying what it found, which
//! tests/test_trystd.py compares with what it should be. With `net`, the
//! sockets too, against the IP server's echo service on port 7 (a
//! machine with a link); with `threads`, threads and their locks alone;
//! with `modes`, the umask and the modes of new files and directories.
#![no_std]

use trystd::fs::{self, DirBuilder, File, OpenOptions};
use trystd::io::{BufReader, SeekFrom};
use trystd::net::{Ipv4Addr, TcpStream, UdpSocket};
use trystd::prelude::*;
use trystd::process::{Command, Stdio};
use trystd::sync::{Arc, Condvar, Mutex, PoisonError};

trystd::main!(run);

fn run() -> io::Result<()> {
    let args: Vec<&str> = env::args().collect();
    println!("args {args:?}");
    if args.get(1) == Some(&"threads") {
        threads()?;
        println!("done");
        return Ok(());
    }
    if args.get(1) == Some(&"modes") {
        modes()?;
        println!("done");
        return Ok(());
    }
    files()?;
    directories()?;
    processes()?;
    if args.get(1) == Some(&"net") {
        sockets()?;
    }
    println!("done");
    Ok(())
}

fn modes() -> io::Result<()> {
    let old = fs::umask(0o027)?;
    println!("umask {:o} {:o}", old, fs::get_umask()?);
    OpenOptions::new().write(true).create(true).mode(0o666).open("/m1")?;
    DirBuilder::new().mode(0o777).create("/m2")?;
    fs::create_dir("/m3")?;
    File::create("/m4")?;
    let mode = |p: &str| -> io::Result<u32> { Ok(fs::metadata(p)?.permissions().mode()) };
    println!("modes {:o} {:o} {:o} {:o}", mode("/m1")?, mode("/m2")?, mode("/m3")?, mode("/m4")?);
    // 0o1000 is past the permission bits; u32::MAX as an i32 is KEEP_ID,
    // which would be a read, so umask refuses it itself.
    let kind = |r: io::Result<u32>| r.err().map(|e| e.kind());
    let (a, b) = (kind(fs::umask(0o1000)), kind(fs::umask(u32::MAX)));
    let name = |k: Option<io::ErrorKind>| k.map_or("none", kind_name);
    Line::new().str("refused ").str(name(a)).str(" ").str(name(b)).print().ok();
    println!("kept {:o}", fs::get_umask()?);
    Ok(())
}

fn files() -> io::Result<()> {
    fs::write("/t1", "one\ntwo\n")?;
    let mut f = OpenOptions::new().append(true).open("/t1")?;
    writeln!(f, "three {}", 3)?;
    drop(f);
    println!("read {:?}", fs::read_to_string("/t1")?);
    println!("len {}", fs::metadata("/t1")?.len());
    let lines: Vec<String> = BufReader::new(File::open("/t1")?)
        .lines()
        .collect::<io::Result<_>>()?;
    println!("lines {lines:?}");
    let mut f = File::open("/t1")?;
    f.seek(SeekFrom::Start(4))?;
    let mut word = [0u8; 3];
    f.read_exact(&mut word)?;
    println!(
        "seek {:?} at {}",
        core::str::from_utf8(&word).unwrap(),
        f.stream_position()?
    );
    match File::open("/missing") {
        Ok(_) => println!("missing opened"),
        Err(e) => {
            Line::new().str("missing ").str(kind_name(e.kind())).str(": ").error(&e).print().ok();
        }
    }
    match OpenOptions::new().write(true).create_new(true).open("/t1") {
        Ok(_) => println!("create_new made it"),
        Err(e) => {
            Line::new().str("create_new ").str(kind_name(e.kind())).print().ok();
        }
    }
    match File::create("/t1").and_then(|mut f| f.read(&mut word)) {
        Ok(_) => println!("read a write-only file"),
        Err(e) => println!("write-only read: {e}"),
    }
    println!("copy {}", fs::copy("/notes", "/t2")?);
    copy_in_chunks()?;
    fs::rename("/t2", "/t3")?;
    println!(
        "renamed {} {}",
        fs::exists("/t2")?,
        fs::read_to_string("/t3")?.trim_end()
    );
    fs::remove_file("/t3")?;
    println!("removed {}", fs::exists("/t3")?);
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
    let data: Vec<u8> = (0..19_683u32).map(|i| (i % 251) as u8).collect();
    fs::write("/big", &data)?;
    let mut out = Counted { inner: File::create("/big2")?, writes: 0 };
    let n = io::copy(&mut File::open("/big")?, &mut out)?;
    drop(out.inner);
    let same = fs::read("/big2")? == data;
    println!("copied {n} in {} writes, same {same}", out.writes);
    fs::remove_file("/big")?;
    fs::remove_file("/big2")?;
    Ok(())
}

fn directories() -> io::Result<()> {
    fs::create_dir("/d")?;
    fs::write("/d/b", "bee")?;
    fs::create_dir("/d/a")?;
    env::set_current_dir("/d")?;
    println!("cwd {}", env::current_dir()?);
    println!("relative {}", fs::read_to_string("b")?);
    let mut names: Vec<String> = fs::read_dir(".")?
        .map(|e| {
            let e = e?;
            Ok(format!(
                "{}{}",
                e.file_name(),
                if e.metadata()?.is_dir() { "/" } else { "" }
            ))
        })
        .collect::<io::Result<_>>()?;
    names.sort();
    println!("entries {names:?}");
    match fs::remove_dir("/d") {
        Ok(()) => println!("removed a full directory"),
        Err(e) => println!("remove_dir: {e}"),
    }
    env::set_current_dir("/")?;
    fs::remove_file("/d/b")?;
    fs::remove_dir("/d/a")?;
    fs::remove_dir("/d")?;
    println!("gone {}", fs::exists("/d")?);
    Ok(())
}

fn processes() -> io::Result<()> {
    let out = Command::new("echo").args(["from", "a child"]).output()?;
    println!(
        "output {:?} {}",
        String::from_utf8_lossy(&out.stdout),
        out.status
    );
    let status = Command::new("/bin/fail").status()?;
    println!("fail {status} {:?} {}", status.code(), status.success());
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
    println!("wc {:?}", String::from_utf8_lossy(&out.stdout));
    Command::new("echo")
        .arg("into a file")
        .stdout(File::create("/t4")?)
        .status()?;
    println!("redirected {:?}", fs::read_to_string("/t4")?);
    match Command::new("nosuch").status() {
        Ok(s) => println!("nosuch ran: {s}"),
        Err(e) => println!("nosuch: {e}"),
    }
    // This program's own standard output is as it was.
    println!("still here, process {}", trystd::process::id() > 0);
    // Root starts a program file as another user: id says so. Then with
    // every id named, the real ones distinct from the effective, so that
    // id shows each field reached its own id.
    use trystd::process::RunAs;
    let w = trynum::Word::new;
    let as7 = RunAs { uid: Some(w(7)), ..RunAs::default() };
    let status = trystd::process::spawn_file_as(b"/bin/id", b"id\0", as7)?.wait()?;
    println!("as 7 {status}");
    let all = RunAs { uid: Some(w(7)), gid: Some(w(5)), ruid: Some(w(8)), rgid: Some(w(6)) };
    let status = trystd::process::spawn_file_as(b"/bin/id", b"id\0", all)?.wait()?;
    println!("as 7 5 8 6 {status}");
    // Ids past an i32 reach the child whole (#223): cut, 2^32 would be
    // root's 0 and 2^32 - 1 KEEP_ID, which keeps root.
    let big = RunAs { uid: Some(w(4_294_967_295)), ruid: Some(w(4_294_967_296)), ..RunAs::default() };
    let status = trystd::process::spawn_file_as(b"/bin/id", b"id\0", big)?.wait()?;
    sayln!("as 2^32 - 1 exit ", status.code_w().unwrap_or(-w(1)));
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
    let init = os::process(0).map(|p| (p.name().to_string(), p.parent));
    println!("os init {init:?}");
    let info = os::info();
    println!(
        "os info {} {} {}",
        info.free_pages() <= info.pages(),
        info.processes() >= 9,
        info.release()
    );
    println!("os log {}", os::log()?.starts_with(b"trylobite: "));
    println!("os hart {}", os::hart(0).is_some_and(|h| h.started <= h.time));
    let a = trystd::time::Instant::now();
    let wait = trystd::time::Duration::from_micros(trynum::Word::new(1500));
    trystd::thread::sleep(wait);
    let b = trystd::time::Instant::now();
    let d = trystd::time::Duration::new(trynum::Word::ONE, trynum::Word::new(999_999_999));
    println!(
        "instant {} {} {} {}",
        b - a >= wait,
        a.duration_since(b) == trystd::time::Duration::ZERO && a.checked_duration_since(b).is_none(),
        (a + d) - d == a && (a + d) - a == d,
        trystd::time::uptime() >= b - a
    );
    Ok(())
}

fn sockets() -> io::Result<()> {
    let ours = trystd::net::local_address()?;
    println!("address {ours}");
    let c = trystd::net::config()?;
    let gateway = c.gateway.map(|g| g.to_string());
    println!("config {}/{} {gateway:?}", c.address, c.prefix);
    println!("ping {}", trystd::net::ping(ours, 1, 100_000).is_ok());
    let mut udp = UdpSocket::bind("0.0.0.0:0")?;
    udp.set_read_timeout_ticks(Some(2_000_000))?;
    udp.send_to(b"ping over udp", (ours, 7))?;
    let mut buf = [0u8; 64];
    let (n, from) = udp.recv_from(&mut buf)?;
    println!(
        "udp {:?} from port {}",
        core::str::from_utf8(&buf[..n]).unwrap(),
        from.port()
    );
    let mut tcp = TcpStream::connect((ours, 7))?;
    tcp.write_all(b"ping over tcp")?;
    tcp.shutdown(trystd::net::Shutdown::Write)?;
    let mut back = String::new();
    tcp.read_to_string(&mut back)?;
    println!("tcp {back:?} from {}", tcp.peer_addr()?);
    match TcpStream::connect("10.0.0.2:9000") {
        Ok(_) => println!("port 9000 answered"),
        Err(e) => println!("port 9000: {e}"),
    }
    println!(
        "parse {:?} {}",
        "1.2.3".parse::<Ipv4Addr>().is_err(),
        Ipv4Addr::new(192, 0, 2, 200)
    );
    Ok(())
}

fn threads() -> io::Result<()> {
    let h = thread::spawn(|| 6 * 7);
    println!("joined {}", h.join()?);

    // A count three threads add to, behind a lock.
    let n = Arc::new(Mutex::new(0u32));
    let hs: Vec<_> = (0..3)
        .map(|_| {
            let n = n.clone();
            thread::spawn(move || {
                for _ in 0..200 {
                    *n.lock().unwrap_or_else(PoisonError::into_inner) += 1;
                    thread::yield_now();
                }
            })
        })
        .collect();
    for h in hs {
        h.join()?;
    }
    println!("counted {}", *n.lock().unwrap_or_else(PoisonError::into_inner));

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
    println!("woken {}", h.join()?);

    // Its own number, its process's, and its process's directory.
    let (tid, pid) = thread::spawn(|| (thread::current_id(), trystd::process::id())).join()?;
    println!(
        "numbers: own {} process same {}",
        tid != pid as i32,
        pid == trystd::process::id()
    );
    fs::create_dir("/thr")?;
    env::set_current_dir("/thr")?;
    fs::write("f", "in thr\n")?;
    let read = thread::spawn(|| fs::read_to_string("f")).join()?;
    let mut line = Line::new();
    line.str("relative ");
    match read {
        Ok(s) => line.str("Ok(\"").str(&s.escape_debug().collect::<String>()).str("\")"),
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
    println!("forty threads");
    thread::spawn(|| println!("printed by a thread")).join()?;
    Ok(())
}
