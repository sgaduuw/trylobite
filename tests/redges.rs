//! redges [clock | child]: trystd's integers at their edges, as the
//! library gives them before #221 moves it onto trynum's types
//! (tests/test_trystd.py). Each line is one value through one path:
//! a word stored and read back whole and as an i32, a time made of two
//! words, file times and sizes through the file server, seeks, process
//! and thread numbers, and, with `clock`, the time of day and its
//! calendar. The migration must leave every line as it is.
#![no_std]

use trynum::{DWord, Word};
use trystd::fs::{self, DirBuilder, File, FileTimes, OpenOptions, OwnedFd, Permissions};
use trystd::io::SeekFrom;
use trystd::net::{self, Ipv4Addr, SocketAddrV4, TcpListener, UdpSocket};
use trystd::os;
use trystd::prelude::*;
use trystd::sys::{self, Words};
use trystd::time::{SystemTime, Utc};

trystd::main!(run);

/// `v`, read back through a volatile load, which rustc cannot see past.
fn opaque<T: Copy>(v: T) -> T {
    // SAFETY: a volatile read of a live local through a valid reference.
    unsafe { core::ptr::read_volatile(&v) }
}

/// Values either side of each binary width a path might cut at, and a
/// word's ends.
const EDGES: [Word; 12] = [
    Word::ZERO,
    Word::ONE,
    Word::new(-1),
    Word::new(2_147_483_647),
    Word::new(2_147_483_648),
    Word::new(-2_147_483_648),
    Word::new(-2_147_483_649),
    Word::new(4_294_967_296),
    Word::new(-4_294_967_296),
    Word::new(4_294_967_301),
    Word::MAX,
    Word::MIN,
];

/// Seconds for the calendar: the epoch's sides, 2038, 2106, and the
/// first and last second of the years 1 and 9999.
const SECONDS: [Word; 8] = [
    Word::new(-1),
    Word::ZERO,
    Word::new(2_147_483_647),
    Word::new(2_147_483_648),
    Word::new(4_294_967_296),
    Word::new(-2_147_483_649),
    Word::new(253_402_300_799),
    Word::new(-62_135_596_800),
];

fn run() -> io::Result<()> {
    match env::args().nth(1) {
        Some("clock") => clock(),
        Some("child") => child(),
        Some("hold") => {
            // Until standard input closes: a live process in the group.
            let mut all = Vec::new();
            io::stdin().read_to_end(&mut all)?;
            Ok(())
        }
        Some("exit") => trystd::process::exit_w(opaque(Word::new(4_294_967_296))),
        Some("serve") => serve(),
        Some("wide") => {
            wide();
            Ok(())
        }
        _ => {
            words();
            calendar();
            file_times()?;
            sizes()?;
            fs_words()?;
            net_words();
            ids()?;
            process_words()?;
            signal_words()?;
            thread_words()?;
            thread_stack()?;
            console_words();
            os_words();
            user_words();
            call_edge();
            server_words()
        }
    }
}

/// A word stored whole and read back whole (the `(high << 32) | low`
/// join) and as an i32, and a time from a low and a high word.
fn words() {
    let mut w: Words<9> = Words::new();
    for v in EDGES {
        let v = opaque(v).to_i64();
        w.set_word_i64(0, v);
        let i = w.word(0);
        Line::new()
            .str("word ")
            .num(v)
            .str(" ")
            .num(w.word_i64(0))
            .str(" ")
            .num(i.into())
            .print()
            .ok();
        // The same through the words twins (#221): stored and read whole.
        w.set_word_w(0, opaque(Word::new(v)));
        sayln!("word_w ", w.word_w(0));
    }
    let pairs = [
        (0, 0),
        (-1, 1),
        (3_812_798_742_493, 0),
        (-3_812_798_742_493, 1),
        (5, -1),
    ];
    for (low, high) in pairs {
        w.set_word_i64(0, opaque(low));
        w.set_word_i64(3, opaque(high));
        Line::new()
            .str("time ")
            .num(low)
            .str(" ")
            .num(high)
            .str(" ")
            .num(w.time_i64(0, 3))
            .print()
            .ok();
        let same = w.time_w(0, 3) == DWord::new(w.time_i64(0, 3).into());
        sayln!("time_w same ", Word::from(u8::from(same)));
    }
    // trytes_w reads at an offset from the aligned words, as trytes does:
    // two different words, so a wrong offset reads the other one.
    w.set_word_w(0, opaque(Word::new(1_234_567)));
    w.set_word_w(3, opaque(Word::MIN));
    let same = w.trytes_w(0, 6) == w.trytes(0, 6)
        && w.trytes_w(3, 3) == w.trytes(3, 3)
        && w.trytes_w(3, 3) != w.trytes_w(0, 3)
        && w.tryte_w(4) == w.tryte(4);
    sayln!("trytes_w same ", Word::from(u8::from(same)));
    // A sleep to a double-word time wakes no earlier than it.
    let until = sys::ticks_w() + DWord::from(opaque(Word::new(10_000_000)));
    sys::sleep_until_w(until);
    let woke = DWord::new(sys::ticks().into()) >= until;
    sayln!("sleep_until_w woke ", Word::from(u8::from(woke)));
}

fn utc(line: &mut Line, u: &Utc) {
    line.num(u.year)
        .str(" ")
        .num(u.month.into())
        .str(" ")
        .num(u.day.into());
    line.str(" ")
        .num(u.hour.into())
        .str(" ")
        .num(u.minute.into())
        .str(" ")
        .num(u.second.into());
    line.str(" ")
        .num(u.weekday.into())
        .str(" ")
        .num(u.yday.into());
}

/// Utc of each second, and back.
fn calendar() {
    for s in SECONDS {
        let s = opaque(s).to_i64();
        let u = Utc::from_unix(s);
        let mut line = Line::new();
        line.str("utc ").num(s).str(" ");
        utc(&mut line, &u);
        line.str(" back ").num(u.to_unix()).print().ok();
    }
    // The same through the words twins (#221).
    for s in SECONDS {
        let u = Utc::from_unix_w(opaque(s));
        let mut line = Line::new();
        say!(line; "utc_w ", s, " ", u.year_w(), " ", u.month_w(), " ", u.day_w());
        say!(line; " ", u.hour_w(), " ", u.minute_w(), " ", u.second_w());
        say!(line; " ", u.weekday_w(), " ", u.yday_w(), " back ", u.to_unix_w());
        line.print().ok();
    }
    // Nanoseconds past a second either way carry into the seconds, and a
    // time past a word reads as its nearest end.
    let parts = [
        (Word::new(5), Word::new(1_500_000_000)),
        (Word::new(5), Word::new(-1)),
        (Word::new(-5), Word::new(-2_000_000_001)),
        (Word::MAX, Word::ZERO),
        (Word::MAX, Word::new(1_000_000_000)),
    ];
    for (secs, nanos) in parts {
        let t = SystemTime::from_unix_parts_w(opaque(secs), opaque(nanos));
        sayln!("parts_w ", secs, " ", nanos, " ", t.unix_seconds_w(), " ", t.subsec_nanos_w());
    }
    let past = SystemTime::from_unix_seconds(opaque(4_000_000_000_000));
    let before = SystemTime::from_unix_seconds(opaque(-4_000_000_000_000));
    sayln!("past a word ", past.unix_seconds_w(), " ", before.unix_seconds_w());
}

/// A file's modified time set at each edge, nanoseconds too, and read
/// back through the file server.
fn file_times() -> io::Result<()> {
    File::create("/e1")?;
    for v in EDGES {
        let v = opaque(v).to_i64();
        let t = SystemTime::from_unix_parts(v, 999_999_999);
        let mut line = Line::new();
        line.str("mtime ").num(v).str(" ");
        match fs::set_times("/e1", FileTimes::new().set_modified(t)) {
            Ok(()) => {
                let m = fs::metadata("/e1")?.modified()?;
                line.num(m.unix_seconds())
                    .str(" ")
                    .num(m.subsec_nanos().into());
            }
            Err(e) => {
                line.error(&e);
            }
        }
        line.print().ok();
    }
    Ok(())
}

/// A file's length after a write past its end, and seeks at the edges
/// of the i32 the file server takes.
fn sizes() -> io::Result<()> {
    let mut f = OpenOptions::new()
        .read(true)
        .write(true)
        .create(true)
        .open("/e2")?;
    f.seek(SeekFrom::Start(opaque(20_000)))?;
    f.write_all(b"x")?;
    let m = fs::metadata("/e2")?;
    Line::new()
        .str("len ")
        .num(m.len().try_into().unwrap_or(-1))
        .str(" blocks ")
        .num(m.blocks().into())
        .print()
        .ok();
    let seeks = [
        ("end -1", SeekFrom::End(-1)),
        ("current -5", SeekFrom::Current(-5)),
        ("start 2147483647", SeekFrom::Start(2_147_483_647)),
        ("start 2147483648", SeekFrom::Start(2_147_483_648)),
        ("current 1", SeekFrom::Current(1)),
        ("end -20002", SeekFrom::End(-20_002)),
        ("end -2147483649", SeekFrom::End(-2_147_483_649)),
        ("start 0", SeekFrom::Start(0)),
    ];
    for (name, at) in seeks {
        let mut line = Line::new();
        line.str("seek ").str(name).str(" ");
        match f.seek(opaque(at)) {
            Ok(p) => line.num(p.try_into().unwrap_or(-1)),
            Err(e) => line.error(&e),
        };
        line.print().ok();
    }
    Ok(())
}

/// One line: `name`, then what `r` gave, or its error.
fn result(name: &str, r: io::Result<Word>) {
    let mut line = Line::new();
    line.str(name).str(" ");
    match r {
        Ok(v) => line.emit(v),
        Err(e) => line.error(&e),
    };
    line.print().ok();
}

/// fs's word twins (#221) agree with the forms they sit beside, and a
/// descriptor, mode or id past an i32 (or a u32) is refused, rather than
/// cut to a small one that may be open, valid or KEEP_ID.
fn fs_words() -> io::Result<()> {
    let cut = opaque(Word::new(4_294_967_296));
    let one = Word::ONE;
    let no = OwnedFd::from_raw_w(cut + one).into_raw_w();
    sayln!("from_raw_w 2^32 + 1 ", no);
    sayln!("is_open_w 2^32 + 1 ", Word::from(u8::from(fs::is_open_w(cut + one))));
    let five = Word::new(5);
    result("dup2_w 2^32 + 5", fs::dup2_w(one, cut + five).map(|_| five));
    fs::close_w(cut + one);
    sayln!("close_w 2^32 + 1 leaves 1 ", Word::from(u8::from(fs::is_open_w(one))));
    result("set_inherit_w 2^32 + 1", fs::set_inherit_w(cut + one, true).map(|_| one));
    let rw = Word::new(0o644);
    let open = |mode: Word| {
        let f = OpenOptions::new().write(true).create_new(true).mode_w(mode).open("/e3")?;
        Ok(f.as_fd().raw_w())
    };
    result("mode_w 2^32 + 0o644", open(cut + rw));
    result("mode_w -1", open(opaque(Word::new(-1))));
    let dir = DirBuilder::new().mode_w(cut + Word::new(0o755)).create("/e4");
    result("dir mode_w 2^32 + 0o755", dir.map(|_| one));
    let f = File::open("/e2")?;
    let same = f.as_fd().raw_w() == Word::new(f.as_fd().raw().into());
    let m = fs::metadata("/e2")?;
    let same = same
        && m.len_w() == Word::new(m.len().try_into().unwrap_or(-1))
        && m.ino_w() == Word::new(m.ino().into())
        && m.nlink_w() == Word::new(m.nlink().into())
        && m.mode_w() == Word::new(m.mode().into())
        && m.blocks_w() == Word::new(m.blocks().into());
    sayln!("metadata_w same ", Word::from(u8::from(same)));
    let perm = |mode: Word| Permissions::from_mode_w(opaque(mode)).mode_w();
    sayln!("from_mode_w 0o100644 ", perm(Word::new(0o100_644)));
    sayln!("from_mode_w 2^32 + 0o644 ", perm(cut + rw));
    sayln!("from_mode_w -1 ", perm(Word::new(-1)));
    let was = fs::metadata("/e2")?.mode_w();
    let r = fs::set_permissions("/e2", Permissions::from_mode_w(opaque(cut + rw)));
    result("set_permissions from_mode_w 2^32 + 0o644", r.map(|_| one));
    sayln!("set_permissions from_mode_w kept mode ", Word::from(u8::from(fs::metadata("/e2")?.mode_w() == was)));
    // Root gives a file an owner and group past an i32, read back whole.
    match fs::chown_w("/e2", Some(cut), Some(cut + one)).and_then(|_| fs::metadata("/e2")) {
        Ok(m) => sayln!("chown_w 2^32 owner ", m.uid_w(), " group ", m.gid_w()),
        Err(e) => result("chown_w 2^32", Err(e)),
    }
    fs::chown_w("/e2", Some(opaque(Word::new(7))), None)?;
    sayln!("chown_w 7 owner ", fs::metadata("/e2")?.uid_w());
    // fsd refuses a negative id other than KEEP_ID, as the kernel does.
    result("chown_w -2", fs::chown_w("/e2", Some(opaque(Word::new(-2))), None).map(|_| one));
    result("umask_w -1", fs::umask_w(opaque(Word::new(-1))));
    result("umask_w 0o27", fs::umask_w(opaque(Word::new(0o27))));
    result("get_umask_w", fs::get_umask_w());
    fs::umask_w(Word::new(0o22))?;
    result("copy_w", fs::copy_w("/e2", "/e5"));
    let ino = fs::read_dir("/")?
        .filter_map(|e| e.ok())
        .find(|e| e.file_name() == "e2")
        .map(|e| e.ino_w() == Word::new(e.ino().into()) && e.ino_w() == m.ino_w());
    sayln!("ino_w same ", Word::from(u8::from(ino == Some(true))));
    let st = fs::statfs()?;
    let same = st.blocks_w() == Word::new(st.blocks.into())
        && st.blocks_free_w() == Word::new(st.blocks_free.into())
        && st.inodes_w() == Word::new(st.inodes.into())
        && st.inodes_free_w() == Word::new(st.inodes_free.into());
    sayln!("statfs_w same ", Word::from(u8::from(same)));
    Ok(())
}

/// net's word twins (#221): a port, limit, count or wait past what the
/// old form's type holds is refused, rather than cut to a small one.
fn net_words() {
    let cut = opaque(Word::new(4_294_967_296));
    let one = Word::ONE;
    let at = |port: Word| SocketAddrV4::new_w(Ipv4Addr::LOCALHOST, opaque(port)).map(|a| a.port_w());
    sayln!("new_w 65535 ", at(Word::new(65_535)).unwrap_or(-one));
    sayln!("new_w 65536 + 80 none ", Word::from(u8::from(at(Word::new(65_616)).is_none())));
    sayln!("new_w -1 none ", Word::from(u8::from(at(-one).is_none())));
    let limit = TcpListener::bind_with_limit_w(("0.0.0.0", 7), cut + one);
    result("bind_with_limit_w 2^32 + 1", limit.map(|_| one));
    match UdpSocket::bind(("0.0.0.0", 0)) {
        Ok(mut u) => {
            result("timeout_w 2^32 + 5", u.set_read_timeout_ticks_w(Some(cut + Word::new(5))).map(|_| one));
            result("timeout_w 5", u.set_read_timeout_ticks_w(Some(Word::new(5))).map(|_| one));
        }
        Err(e) => {
            Line::new().str("udp bind ").error(&e).print().ok();
        }
    }
    let ping = |seq: Word, wait: Word| net::ping_w(Ipv4Addr::LOCALHOST, opaque(seq), opaque(wait));
    result("ping_w seq 65536 + 1", ping(Word::new(65_537), one));
    result("ping_w wait 2^32 + 1", ping(one, cut + one));
}

/// This process's number, a child's as it and its parent see it, a
/// thread's as it and its spawner see it, and the process group.
fn ids() -> io::Result<()> {
    let me = trystd::process::id();
    let group = trystd::process::group(None)?;
    Line::new()
        .str("pid ")
        .num(me.into())
        .str(" thread ")
        .num(thread::current_id().into())
        .str(" group ")
        .num(group.into())
        .print()
        .ok();
    let mut child = trystd::process::Command::new("redges")
        .arg("child")
        .spawn()?;
    let id = child.id();
    child.wait()?;
    Line::new().str("child ").num(id.into()).print().ok();
    let h = thread::spawn(thread::current_id);
    let spawned = h.id();
    let inside = h.join()?;
    Line::new()
        .str("tid ")
        .num(spawned.into())
        .str(" ")
        .num(inside.into())
        .print()
        .ok();
    Ok(())
}

/// process's word twins (#221): an exit code, signal, process or group
/// number past an i32 is refused or a failure, rather than the small one
/// it would be cut to (2^32 to 0, success; -1 to FOR_SELF).
fn process_words() -> io::Result<()> {
    use trystd::process::{self, Command, Group};
    let cut = opaque(Word::new(4_294_967_296));
    let me = Word::new(process::id().into());
    sayln!("id_w same ", Word::from(u8::from(process::id_w() == me)));
    let mut child = Command::new("redges").arg("exit").spawn()?;
    let same = child.id_w() == Word::new(child.id().into());
    sayln!("child id_w same ", Word::from(u8::from(same)));
    let fifteen = Word::new(15);
    result("signal_w 2^32 + 15", child.signal_w(cut + fifteen).map(|_| fifteen));
    let status = child.wait()?;
    sayln!("exit_w 2^32 code_w ", status.code_w().unwrap_or(-Word::ONE));
    let none = status.signal_w().is_none() && status.fault_w().is_none() && status.stopped_w().is_none();
    sayln!("exit_w 2^32 not signalled ", Word::from(u8::from(none)));
    // A `run` that returns a Word past an i32 exits through Termination's
    // exit_w, whole: rexit (tests/rexit.rs) returns 2^32 for "big".
    let big = Command::new("rexit").arg("big").status()?;
    sayln!("Termination 2^32 code_w ", big.code_w().unwrap_or(-Word::ONE));
    sayln!("of_w 2^32 + me none ", Word::from(u8::from(Group::of_w(cut + me).is_none())));
    sayln!("of_w me ", Word::from(u8::from(Group::of_w(opaque(me)) == Some(Group::Of(process::id())))));
    let own = Word::new(process::group(None)?.into());
    sayln!("group_w same ", Word::from(u8::from(process::group_w(None)? == own)));
    result("group_w 2^32 + me", process::group_w(Some(cut + me)));
    result("group_w -1", process::group_w(Some(opaque(-Word::ONE))));
    result("set_group_w 2^32 + me", process::set_group_w(Some(cut + me), Group::Same).map(|_| me));
    result("release_group_w 2^32 + me", process::release_group_w(cut + me).map(|_| me));
    let minus = opaque(-Word::ONE);
    result("set_group_w -1", process::set_group_w(Some(minus), Group::New).map(|_| me));
    result("release_group_w -1", process::release_group_w(minus).map(|_| me));
    sayln!("of_w -1 none ", Word::from(u8::from(Group::of_w(minus).is_none())));
    let image = process::spawn_image_w(cut + Word::ONE).map(|c| c.id_w());
    result("spawn_image_w 2^32 + 1", image);
    Ok(())
}

/// signal's word twins (#221): a signal, process or group past an i32,
/// or an alarm past a u32, is refused or in no set, rather than the
/// small one it would be cut or shifted to.
fn signal_words() -> io::Result<()> {
    use trystd::signal::{self, Handler, SigSet};
    let cut = opaque(Word::new(4_294_967_296));
    let int = Word::new(signal::SIGINT.into());
    let usr1 = Word::new(signal::SIGUSR1.into());
    sayln!("by_name_w TERM ", signal::by_name_w("TERM").unwrap_or(-Word::ONE));
    sayln!("name_w 2^32 + INT none ", Word::from(u8::from(signal::name_w(cut + int).is_none())));
    let set = signal::signal_w(cut + usr1, Handler::Ignore).map(|_| usr1);
    result("signal_w 2^32 + USR1", set);
    let me = Word::new(trystd::process::id().into());
    result("kill_w 2^32 + me", signal::kill_w(cut + me, Word::ZERO).map(|b| Word::from(u8::from(b))));
    result("kill_w sig 2^32", signal::kill_w(me, cut).map(|b| Word::from(u8::from(b))));
    let group = Word::new(trystd::process::group(None)?.into());
    result("kill_group_w -1", signal::kill_group_w(opaque(-Word::ONE), Word::ZERO).map(|_| group));
    // A child of ours in the group, held there, so that the group cut to
    // a small number would be found.
    let mut held = trystd::process::Command::new("redges")
        .arg("hold")
        .stdin(trystd::process::Stdio::piped())
        .spawn()?;
    result("kill_group_w 2^32 + group", signal::kill_group_w(cut + group, Word::ZERO).map(|_| group));
    held.wait()?;
    result("raise_w 2^32 + USR1", signal::raise_w(cut + usr1).map(|_| usr1));
    let hup = SigSet::empty().with(signal::SIGHUP);
    sayln!("with_w 2^32 + INT empty ", Word::from(u8::from(SigSet::empty().with_w(cut + int) == SigSet::empty())));
    sayln!("contains_w 33 ", Word::from(u8::from(hup.contains_w(opaque(Word::new(33))))));
    let ints = SigSet::of(&[signal::SIGINT]);
    sayln!("without_w 2^32 + INT keeps ", Word::from(u8::from(ints.without_w(cut + int) == ints)));
    let two = SigSet::of_w(&[int, Word::new(signal::SIGTERM.into())]) == SigSet::of(&[signal::SIGINT, signal::SIGTERM]);
    sayln!("of_w same ", Word::from(u8::from(two && ints.contains_w(int) && !ints.contains_w(usr1))));
    result("alarm_w 2^32", signal::alarm_w(cut).map(|_| cut));
    Ok(())
}

/// thread's word twins (#221) agree with the forms they sit beside, and
/// a sleep past 2^31 - 1 ticks sleeps that long, rather than the 2^31 - 1
/// `sleep_ticks` cuts it to.
fn thread_words() -> io::Result<()> {
    let h = thread::spawn(thread::current_id_w);
    let spawned = h.id_w();
    let same = spawned == Word::new(h.id().into());
    let inside = h.join()?;
    let same = same && inside == spawned;
    let me = thread::current_id_w() == Word::new(thread::current_id().into());
    sayln!("thread id_w same ", Word::from(u8::from(same && me)));
    // Harts are numbered -4 to +4 (SYS_HART).
    let hart = thread::hart_w();
    let hart = hart >= Word::new(-4) && hart <= Word::new(4);
    sayln!("hart_w in range ", Word::from(u8::from(hart)));
    let ticks = opaque(Word::new(4_294_967_301));
    let before = sys::ticks_w();
    thread::sleep_ticks_w(ticks);
    let slept = sys::ticks_w() - before >= DWord::from(ticks);
    sayln!("sleep_ticks_w 2^32 + 5 slept ", Word::from(u8::from(slept)));
    Ok(())
}

/// Fill 81 trytes of this frame and go `n` deeper: what each frame
/// holds, summed, read back after the calls below it returned.
fn deep(n: usize) -> usize {
    // One tryte at a time through opaque, which rustc cannot widen.
    let mut frame = [0u8; 81];
    for (i, b) in frame.iter_mut().enumerate() {
        *b = opaque(u8::try_from((i + n) % 251).unwrap_or(0));
    }
    let mut sum = if n == 0 { 0 } else { deep(n - 1) };
    for b in &frame {
        sum += usize::from(opaque(*b));
    }
    sum
}

/// A spawned thread's stack is the block spawn reserved: recursion that
/// takes most of it gives the right sum and leaves the heap on both
/// sides as it was. The thread waits until both canaries are in place.
fn thread_stack() -> io::Result<()> {
    use core::sync::atomic::{AtomicBool, Ordering};
    static GO: AtomicBool = AtomicBool::new(false);
    let before = vec![0x5au8; 2187];
    let h = thread::Builder::new()
        .stack_size(4374)
        .spawn(|| {
            while !GO.load(Ordering::Acquire) {
                thread::yield_now();
            }
            deep(opaque(20))
        })?;
    let after = vec![0xa5u8; 2187];
    GO.store(true, Ordering::Release);
    let sum = h.join()?;
    let want = deep(opaque(20));
    let kept = before.iter().all(|&b| b == 0x5a) && after.iter().all(|&b| b == 0xa5);
    sayln!("thread stack sum ", Word::from(u8::from(sum == want)), " heap kept ", Word::from(u8::from(kept)));
    Ok(())
}

/// console's word twins (#221): a process past an i32, or below 0, is
/// refused, rather than cut to a small one or to NO_FOREGROUND.
fn console_words() {
    use trystd::console;
    let cut = opaque(Word::new(4_294_967_296));
    let me = Word::new(trystd::process::id().into());
    let one = Word::ONE;
    result("set_foreground_w 2^32 + me", console::set_foreground_w(Some(cut + me)).map(|_| me));
    result("set_foreground_w 2^32 - 1", console::set_foreground_w(Some(cut - one)).map(|_| me));
    result("set_foreground_keys_w 2^32 + me", console::set_foreground_keys_w(cut + me).map(|_| me));
    result("set_foreground_w -1", console::set_foreground_w(Some(opaque(-one))).map(|_| me));
    result("set_foreground_keys_w -1", console::set_foreground_keys_w(opaque(-one)).map(|_| me));
}

/// os's word twins (#221) agree with the forms they sit beside, and a
/// number past an i32 is no slot, no hart, and no place in the log,
/// rather than the one it would be cut to.
fn os_words() {
    let i = os::info();
    let same = i.time_w() == DWord::new(i.time().into())
        && i.timer_interrupts_w() == Word::new(i.timer_interrupts())
        && i.pages_w() == Word::new(i.pages().into())
        && i.free_pages_w() == Word::new(i.free_pages().into())
        && i.slots_w() == Word::new(i.slots().into())
        && i.processes_w() == Word::new(i.processes().into())
        && i.harts_w() == Word::new(i.harts().into())
        && i.booted_w() == Word::new(i.booted())
        && i.load_w() == i.load().map(Word::new);
    sayln!("info_w same ", Word::from(u8::from(same)));
    let me = Word::new(trystd::process::id().into());
    if let (Some(p), Some(q)) = (os::process_w(opaque(me)), os::process(trystd::process::id())) {
        let same = p.parent_w() == q.parent.map(|v| Word::new(v.into()))
            && p.pages_w() == Word::new(q.pages.into())
            && p.cpu_w() <= Word::new(q.cpu); // read first
        sayln!("process_w same ", Word::from(u8::from(same)));
    }
    let cut = opaque(Word::new(4_294_967_296));
    let none = os::process_w(cut + me).is_none();
    sayln!("process_w 2^32 + me none ", Word::from(u8::from(none)));
    let hart = os::hart_w(opaque(Word::ZERO)).map(|h| h.time_w() >= h.started_w());
    sayln!("hart_w 0 ", Word::from(u8::from(hart == Some(true))));
    sayln!("hart_w 2^32 none ", Word::from(u8::from(os::hart_w(cut).is_none())));
    let mut buf = [0u8; 9];
    let mut line = Line::new();
    line.str("read_log_w 2^31 ");
    match os::read_log_w(&mut buf, opaque(Word::new(2_147_483_648))) {
        Ok((n, _)) => line.num(n.try_into().unwrap_or(-1)),
        Err(e) => line.error(&e),
    };
    line.print().ok();
}

/// users's word twins (#221) agree with the forms they sit beside, and
/// an id past an i32 is E_INVAL or no one, not the id it would be cut to.
fn user_words() {
    use trystd::users;
    let c = users::cred_w(None).ok();
    let same = c.is_some_and(|c| {
        users::getuid_w() == c.ruid
            && users::geteuid_w() == c.euid
            && users::getgid_w() == c.rgid
            && users::getegid_w() == c.egid
    });
    sayln!("ids_w same ", Word::from(u8::from(same)));
    let me = trystd::process::id();
    let cred = users::cred_w(Some(opaque(Word::new(me.into())))).ok();
    let same = cred.is_some() && cred == users::cred_w(None).ok();
    sayln!("cred_w same ", Word::from(u8::from(same)));
    let cut = opaque(Word::new(4_294_967_296));
    let mut line = Line::new();
    line.str("cred_w 2^32 + me ");
    match users::cred_w(Some(cut + Word::new(me.into()))) {
        Ok(_) => line.str("found"),
        Err(e) => line.error(&e),
    };
    line.print().ok();
    // Past an i32 is no process: not FOR_SELF (-1, which 2^32 - 1 is cut
    // to), nor a negative number for the kernel.
    for (name, pid) in [("2^32 - 1", 4_294_967_295), ("2^31", 2_147_483_648)] {
        let mut line = Line::new();
        line.str("cred_w ").str(name).str(" ");
        match users::cred_w(Some(opaque(Word::new(pid)))) {
            Ok(_) => line.str("found"),
            Err(e) => line.error(&e),
        };
        line.print().ok();
    }
    let had = users::cred_w(None).ok();
    // Root's ids past an i32 are stored and read back whole, never cut
    // to root's 0; a negative one is still refused, by the kernel.
    result("setresuid_w 2^32 getuid_w", users::setresuid_w(Some(cut), None, None).map(|_| users::getuid_w()));
    users::setresuid_w(Some(users::ROOT_W), None, None).ok();
    result("setresgid_w 2^32 getgid_w", users::setresgid_w(Some(cut), None, None).map(|_| users::getgid_w()));
    users::setresgid_w(Some(Word::ZERO), None, None).ok();
    let last = |c: users::Cred| c.groups().last().copied().unwrap_or(-Word::ONE);
    let r = users::setgroups_w(&[Word::ZERO, cut]).and_then(|_| users::cred_w(None)).map(last);
    result("setgroups_w 2^32 last", r);
    let tries = [
        ("setresuid_w -2", users::setresuid_w(Some(opaque(Word::new(-2))), None, None)),
        ("setgroups_w ten", users::setgroups_w(&[Word::ZERO; 10])),
        ("setgroups_w -2", users::setgroups_w(&[Word::ZERO, opaque(Word::new(-2))])),
    ];
    for (name, r) in tries {
        let mut line = Line::new();
        line.str(name).str(" ");
        match r {
            Ok(()) => line.str("ok"),
            Err(e) => line.error(&e),
        };
        line.print().ok();
    }
    // The groups as they were, should a try have changed them.
    if let Some(c) = had {
        users::setgroups_w(c.groups()).ok();
    }
    // None keeps an id (KEEP_ID), rather than setting one that root's 0
    // happens to equal: the real id to 7, then the effective one with the
    // real one kept, which must stay 7; back to root through the saved
    // id, which None kept as 0.
    let other = opaque(Word::new(7));
    let a = users::setresuid_w(Some(other), None, None).is_ok();
    let b = users::setresuid_w(None, Some(other), None).is_ok();
    let kept = users::getuid_w() == other && users::geteuid_w() == other;
    let c = users::setresuid_w(None, Some(users::ROOT_W), None).is_ok();
    let back = users::geteuid_w() == users::ROOT_W;
    // The real id back to 0 too, so the rest of the run is root's.
    let d = users::setresuid_w(Some(users::ROOT_W), None, None).is_ok();
    let all = a && b && kept && c && back && d;
    sayln!("setresuid_w keeps ", Word::from(u8::from(all)));
    let root = users::user_by_uid_w(users::ROOT_W).map(|u| u.name);
    let same = root.as_deref() == Some("root");
    sayln!("user_by_uid_w root ", Word::from(u8::from(same)));
    let none = users::user_by_uid_w(cut + users::ROOT_W).is_none();
    sayln!("user_by_uid_w 2^32 none ", Word::from(u8::from(none)));
}

/// `redges serve`: a server registered with a version past an i32, which
/// answers one call with a value past an i32.
fn serve() -> io::Result<()> {
    sys::register_w(b"redges\0", opaque(Word::new(4_294_967_301)))?;
    if let sys::ReceivedW::Call { from, .. } = sys::receive_w() {
        sys::reply_w(from, opaque(Word::new(4_294_967_303)))?;
    }
    Ok(())
}

/// `register_w`'s version and `reply_w`'s value reach the other side
/// whole (#223): read with the word calls, not cut to 32 bits.
fn server_words() -> io::Result<()> {
    let mut child = trystd::process::Command::new("redges").arg("serve").spawn()?;
    let name: &'static [u8] = b"redges\0";
    let at = sys::len_w(name.as_ptr() as usize);
    let pid = sys::call_w(sys::word::SYS_LOOKUP, &[at, sys::word::LOOKUP_WAIT]);
    sayln!("register_w 2^32 + 5 version ", sys::more_w(0));
    // A client of protocol 5 must not take version 2^32 + 5 for its own.
    let five = sys::Server::new(b"redges\0", 5);
    result("Server 5 of 2^32 + 5", five.pid_w());
    result("reply_w 2^32 + 7", sys::server_call_w(pid, Word::ZERO, &[]));
    child.wait()?;
    Ok(())
}

/// A sleep to a double-word time past +H27 (`redges wide`), where the
/// time's remainder of 3^27 is past a word: it sleeps until then, as
/// `sleep_until` does. Close to +H27 first, in two sleeps, as
/// tests/rtime.rs does.
fn wide() {
    let h27 = Word::MAX.to_i64();
    sys::sleep_until(h27 - 1_000_000);
    sys::sleep_until(h27 - 100_000);
    let until = DWord::from(Word::MAX) + DWord::from(opaque(Word::new(100_000)));
    sys::sleep_until_w(until);
    let woke = DWord::new(sys::ticks().into()) >= until;
    sayln!("sleep_until_w past H27 woke ", Word::from(u8::from(woke)));
}

/// The child: its own number and its parent's, as the kernel reports.
fn child() -> io::Result<()> {
    let me = trystd::process::id();
    let parent = os::process(me)
        .and_then(|p| p.parent)
        .map_or(-1, |p| p.into());
    Line::new()
        .str("in child ")
        .num(me.into())
        .str(" parent ")
        .num(parent)
        .print()
        .ok();
    Ok(())
}

/// The time of day the machine started with (`--clock`), whole and in
/// the calendar.
fn clock() -> io::Result<()> {
    let now = SystemTime::now();
    let mut line = Line::new();
    line.str("clock ").num(now.unix_seconds()).str(" ");
    utc(&mut line, &Utc::from_system_time(now));
    line.print().ok();
    // SYS_CLOCK's own result, the seconds, as call_w gives it: whole,
    // past an i32 too.
    sayln!("call_w clock ", sys::call_w(sys::word::SYS_CLOCK, &[]));
    Ok(())
}

/// `sys::call_w` gives the kernel a call's number and arguments whole
/// (#241): cut to an i32, the last would be getpid, and each argument
/// one getpid ignores.
fn call_edge() {
    let getpid = sys::word::SYS_GETPID;
    let cut = opaque(Word::new(4_294_967_296));
    let cases = [
        ("arg 2147483647", getpid, Word::new(2_147_483_647)),
        ("arg -2147483648", getpid, Word::new(-2_147_483_648)),
        ("arg 2147483648", getpid, Word::new(2_147_483_648)),
        ("arg -2147483649", getpid, Word::new(-2_147_483_649)),
        ("arg max", getpid, Word::MAX),
        ("number 2^32 + getpid", cut + getpid, Word::ZERO),
    ];
    for (name, n, arg) in cases {
        let r = sys::call_w(opaque(n), &[opaque(arg)]);
        sayln!("call_w ", name, " ", r);
    }
    // A negative result comes back whole, its high limb (a1) included:
    // proc of a slot no process has.
    let w: Words<12> = Words::new();
    let r = sys::call_w(sys::word::SYS_PROC, &[opaque(Word::new(-5)), w.ptr_w()]);
    sayln!("call_w proc -5 ", r);
}
