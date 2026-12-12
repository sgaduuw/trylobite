//! top [-n COUNT]: the machine and its processes, again every PERIOD
//! ticks, as Unix's top shows them. Each screen clears the terminal
//! (ANSI: cursor home, erase all) and starts with a header in the shape
//! of GNU top's:
//!
//!   top - 01:52:07 up 00:00:42, trylobite 0.1.0, load average: 0.00, 0.01, 0.00
//!   Tasks:   9 total,   1 running,   0 ready,   8 waiting,   0 zombie
//!   %Cpu0 :   3.1 us,   1.2 sy,  95.7 id
//!   Mem   :     81 pages total,     70 free,     11 used  (19,683 trytes a page)
//!
//! The time of day is the real-time clock's, in UTC; the uptime is the
//! monotonic clock's (time::uptime), which stepping the time of day
//! does not move; the load averages are the kernel's. There
//! is a %Cpu line for each hart: its shares of the ticks since the last
//! screen run in user mode (us), in the kernel (sy) and waiting for
//! work (id). Then a line per process, with its share of the clock in
//! user mode since the last screen (CPU%; with several harts the shares
//! can add up past 100) and the ticks it has run (TIME). COUNT screens,
//! or until Ctrl-C ends it. Exit with 0, with 1 if output fails, or
//! with 2 for a bad argument.
//!
//! A screen is written by hand into one buffer, not with core::fmt or
//! String (a String::push is some 150 steps, and a monitor should not
//! top its own list), and its numbers are words: a clock reading is a
//! double word only until two are taken apart.
#![no_std]

use trynum::{DWord, Word};
use trystd::os::{self, HartInfo, ProcInfo, State, SysInfo};
use trystd::prelude::*;
use trystd::sys::{self, index, len_w, word};
use trystd::time::{self, SystemTime};

trystd::main!(run);

/// Ticks between screens. The pacing stays on the old time calls until
/// PR 6 moves trystd's time (#223).
const PERIOD: i64 = 1_000_000;

const NPROC: usize = index::NPROC;
const NHART: usize = 2 * index::HART_MAX + 1;

fn run() -> Word {
    let mut left: Option<Word> = None; // screens still to show
    let args: Vec<&str> = env::args().skip(1).collect();
    match args.as_slice() {
        [] => {}
        [n, count] if *n == "-n" => match number(count) {
            Some(c) if c > Word::ZERO => left = Some(c),
            _ => return usage(),
        },
        _ => return usage(),
    }
    let mut top = Top::new();
    let mut out = Screen::new();
    let mut due = sys::ticks();
    loop {
        top.sample();
        out.clear();
        top.render(&mut out);
        if io::stdout().write_all(out.bytes()).and_then(|_| io::stdout().flush()).is_err() {
            return Word::ONE;
        }
        if let Some(n) = left.as_mut() {
            *n -= Word::ONE;
            if *n == Word::ZERO {
                return Word::ZERO;
            }
        }
        due += PERIOD;
        sys::sleep_until(due);
    }
}

/// A count in decimal digits, at most 9 of them (by hand: str::parse
/// needs an overflow check detrytus ll does not translate yet).
fn number(text: &str) -> Option<Word> {
    if text.is_empty() || text.len() > 9 || !text.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    Some(text.bytes().fold(Word::ZERO, |n, b| n * Word::new(10) + Word::from(b - b'0')))
}

fn usage() -> Word {
    esayln!("usage: top [-n COUNT]");
    Word::new(2)
}

/// The machine as two screens in a row saw it: everything a screen shows
/// is read first, then shown from here, so that the parts agree.
struct Top {
    up: Word, // seconds since the machine started
    info: SysInfo,
    clock: Word,
    harts: [Option<HartInfo>; NHART],
    was_harts: [Option<HartInfo>; NHART],
    procs: [Option<ProcInfo>; NPROC],
    was_cpu: [Word; NPROC],
    time: DWord,
    was_time: DWord,
}

impl Top {
    fn new() -> Top {
        Top {
            info: os::info(),
            up: Word::ZERO,
            clock: Word::ZERO,
            harts: [None; NHART],
            was_harts: [None; NHART],
            procs: [None; NPROC],
            was_cpu: [Word::ZERO; NPROC],
            time: DWord::ZERO,
            was_time: DWord::ZERO,
        }
    }

    /// Read the kernel's numbers, keeping the last screen's.
    fn sample(&mut self) {
        self.info = os::info();
        self.was_time = self.time;
        self.time = self.info.time_w();
        self.clock = SystemTime::now().unix_seconds_w();
        // Seconds fit a usize for 136 years. The Duration is PR 6's.
        self.up = Word::from_usize(time::uptime().as_secs() as usize).unwrap_or(Word::ZERO);
        let mut h = -word::HART_MAX;
        for k in 0..NHART {
            self.was_harts[k] = self.harts[k];
            self.harts[k] = os::hart_w(h);
            h += Word::ONE;
        }
        for pid in 0..NPROC {
            self.was_cpu[pid] = self.procs[pid].map_or(Word::ZERO, |p| p.cpu_w());
            self.procs[pid] = os::process_w(len_w(pid));
        }
    }

    fn render(&self, out: &mut Screen) {
        out.text(b"\x1b[H\x1b[2J");
        self.summary(out);
        self.tasks(out);
        self.cpus(out);
        let (pages, free) = (self.info.pages_w(), self.info.free_pages_w());
        out.text(b"Mem   : ");
        out.num(pages, 6);
        out.text(b" pages total, ");
        out.num(free, 6);
        out.text(b" free, ");
        out.num(pages - free, 6);
        out.text(b" used  (");
        out.grouped(word::PAGE);
        out.text(b" trytes a page)\n\n  PID  PPID STATE    PAGES   CPU%       TIME NAME\n");
        let span = ticks(self.time, self.was_time);
        for (pid, p) in self.procs.iter().enumerate() {
            if let Some(p) = p {
                let mut ran = p.cpu_w() - self.was_cpu[pid];
                if ran < Word::ZERO {
                    ran = p.cpu_w(); // a new tenant of the slot
                }
                row(out, len_w(pid), p, tenths(ran, span));
            }
        }
    }

    /// top - HH:MM:SS up [D days, ]HH:MM:SS, trylobite R, load average: ...
    fn summary(&self, out: &mut Screen) {
        let day = Word::new(86_400);
        out.text(b"top - ");
        // The seconds into the day; the clock is after 1970.
        out.clock(self.clock % day);
        out.text(b" up ");
        let days = self.up / day;
        if days > Word::ZERO {
            out.num(days, 0);
            out.text(if days == Word::ONE { b" day, " } else { b" days, " });
        }
        out.clock(self.up % day);
        out.text(b", trylobite ");
        out.text(self.info.release().as_bytes());
        out.text(b", load average: ");
        let (one, hundred) = (word::LOAD_ONE, Word::new(100));
        for (i, load) in self.info.load_w().into_iter().enumerate() {
            let hundredths = (load * hundred + one / Word::new(2)) / one;
            out.num(hundredths / hundred, 0);
            out.byte(b'.');
            out.digits(hundredths % hundred, 2);
            out.text(if i == 2 { b"\n" } else { b", " });
        }
    }

    /// Tasks: the processes by state: running, ready for a hart,
    /// waiting (for a call, a child, the clock and so on), ended.
    fn tasks(&self, out: &mut Screen) {
        let mut count = [0usize; 5]; // total, running, ready, waiting, zombie
        for p in self.procs.iter().flatten() {
            count[0] += 1;
            count[match p.state {
                State::Running => 1,
                State::Ready => 2,
                State::Zombie => 4,
                _ => 3,
            }] += 1;
        }
        let words: [&[u8]; 5] = [b" total,", b" running,", b" ready,", b" waiting,", b" zombie\n"];
        out.text(b"Tasks:");
        for (n, what) in count.into_iter().zip(words) {
            out.num(len_w(n), 4);
            out.text(what);
        }
    }

    /// A line for each hart: its shares of the ticks since the last
    /// screen (or since it started) in user mode, in the kernel and idle.
    fn cpus(&self, out: &mut Screen) {
        const LABELS: [&[u8]; NHART] =
            [b"%Cpu-4:", b"%Cpu-3:", b"%Cpu-2:", b"%Cpu-1:", b"%Cpu0 :", b"%Cpu1 :", b"%Cpu2 :", b"%Cpu3 :", b"%Cpu4 :"];
        for (k, label) in LABELS.iter().enumerate() {
            let Some(now) = self.harts[k] else {
                continue;
            };
            let (from, user, idle) = match self.was_harts[k] {
                Some(was) if was.started_w() == now.started_w() => (was.time_w(), was.user_w(), was.idle_w()),
                _ => (now.started_w(), Word::ZERO, Word::ZERO),
            };
            let span = ticks(now.time_w(), from);
            let us = tenths(now.user_w() - user, span);
            let id = tenths(now.idle_w() - idle, span);
            let sy = (Word::new(1000) - us - id).max(Word::ZERO);
            out.text(label);
            out.percent(us, 6);
            out.text(b" us,");
            out.percent(sy, 6);
            out.text(b" sy,");
            out.percent(id, 6);
            out.text(b" id\n");
        }
    }
}

/// The ticks from `was` to `now`, two clock readings: a word, as a count
/// of ticks is (MAX for a span no word holds).
fn ticks(now: DWord, was: DWord) -> Word {
    (now - was).to_word().unwrap_or(Word::MAX)
}

/// `part` of `whole` in tenths of a percent, 0 for no whole. Both are
/// halved while the whole is past 4,000,000, as they were when this was
/// a u32's arithmetic, so the shares round as before.
fn tenths(mut part: Word, mut whole: Word) -> Word {
    if whole <= Word::ZERO || part <= Word::ZERO {
        return Word::ZERO;
    }
    let two = Word::new(2);
    while whole > Word::new(4_000_000) {
        whole = whole / two;
        part = part / two;
    }
    let thousand = Word::new(1000);
    part.min(Word::new(100) * whole) * thousand / whole // at most 100 wholes
}

/// A process's line: PID, PPID (- for none), STATE, PAGES, CPU%, TIME
/// and NAME (- for none).
fn row(out: &mut Screen, pid: Word, p: &ProcInfo, cpu: Word) {
    out.num(pid, 5);
    match p.parent_w() {
        None => out.text(b"     -"),
        Some(parent) => out.num(parent, 6),
    }
    out.text(match p.state {
        State::Sleep => b" sleep  ",
        State::Lookup => b" lookup ",
        State::Receive => b" receive",
        State::Reply => b" reply  ",
        State::Call => b" call   ",
        State::Zombie => b" zombie ",
        State::Wait => b" wait   ",
        State::Recv => b" recv   ",
        State::Ready => b" ready  ",
        State::Running => b" run    ",
        _ => b" ?      ",
    });
    out.num(p.pages_w(), 6);
    out.percent(cpu, 7);
    out.num(p.cpu_w(), 11);
    out.byte(b' ');
    match p.name() {
        "" => out.byte(b'-'),
        name => out.text(name.as_bytes()),
    }
    out.byte(b'\n');
}

/// `n` in exactly `to.len()` decimal digits.
fn put(to: &mut [u8], mut n: Word) {
    let ten = Word::new(10);
    for d in to.iter_mut().rev() {
        *d = b'0' + (n % ten).to_u8().unwrap_or(0);
        n = n / ten;
    }
}

/// Room for one screen: a header with a line for each hart and NPROC
/// lines of processes fit with room to spare. What would run past the
/// end is dropped.
const SCREEN: usize = 4096;

struct Screen {
    buf: [u8; SCREEN],
    len: usize,
}

impl Screen {
    fn new() -> Screen {
        Screen { buf: [0; SCREEN], len: 0 }
    }

    fn clear(&mut self) {
        self.len = 0;
    }

    fn bytes(&self) -> &[u8] {
        &self.buf[..self.len]
    }

    fn byte(&mut self, b: u8) {
        self.text(&[b]);
    }

    /// The length is read and written once, not for each byte.
    fn text(&mut self, s: &[u8]) {
        let len = self.len;
        let n = s.len().min(SCREEN - len);
        self.buf[len..len + n].copy_from_slice(&s[..n]);
        self.len = len + n;
    }

    /// `n` in decimal, right-aligned in `width` columns.
    fn num(&mut self, n: Word, width: usize) {
        let mut said = 0;
        n.write_decimal(&mut |digits: &[u8]| said = digits.len());
        for _ in said..width {
            self.byte(b' ');
        }
        n.write_decimal(&mut |digits: &[u8]| self.text(digits));
    }

    /// `n`, 0 to 10^width - 1, in exactly `width` digits (at most 3).
    fn digits(&mut self, n: Word, width: usize) {
        let mut d = [0u8; 3];
        put(&mut d[..width], n);
        self.text(&d[..width]);
    }

    /// Seconds within a day as HH:MM:SS.
    fn clock(&mut self, s: Word) {
        let (sixty, hour) = (Word::new(60), Word::new(3600));
        let mut t = [b':'; 8];
        put(&mut t[0..2], s / hour);
        put(&mut t[3..5], s % hour / sixty);
        put(&mut t[6..8], s % sixty);
        self.text(&t);
    }

    /// Tenths of a percent as a percentage in `width` columns: " 95.7".
    fn percent(&mut self, tenths: Word, width: usize) {
        let ten = Word::new(10);
        self.num(tenths / ten, width - 2);
        self.byte(b'.');
        self.digits(tenths % ten, 1);
    }

    /// A number with commas between its thousands: 19,683.
    fn grouped(&mut self, n: Word) {
        let thousand = Word::new(1000);
        if n >= thousand {
            self.grouped(n / thousand);
            self.byte(b',');
            self.digits(n % thousand, 3);
        } else {
            self.num(n, 0);
        }
    }
}
