// top [-n COUNT]: the machine and its processes, again every PERIOD
// ticks, as Unix's top shows them. Each screen clears the terminal
// (ANSI: cursor home, erase all) and starts with a header in the shape
// of GNU top's:
//
//   top - 01:52:07 up 00:00:42, trylobite 0.1.0, load average: 0.00, 0.01, 0.00
//   Tasks:   9 total,   1 running,   0 ready,   8 waiting,   0 zombie
//   %Cpu0 :   3.1 us,   1.0 sy,   0.2 lk,  95.7 id
//   Mem   :     81 pages total,     70 free,     11 used  (19,683 trytes a page)
//
// The time of day is the real-time clock's, in UTC; the uptime is the
// monotonic clock's, which stepping the time of day does not move; the
// load averages are the kernel's. There is a %Cpu line for each hart:
// its shares of the ticks since the last screen run in user mode (us), in
// the kernel (sy), waiting for the kernel's lock (lk) and waiting for work
// (id). Then a line per process, with its share of the clock in user mode
// since the last screen (CPU%; with several harts the shares can add up
// past 100) and the ticks it has run (TIME). COUNT screens, or until
// Ctrl-C ends it. Exit with 0, with 1 if output fails, or with 2 for a
// bad argument.

use layout::HART_MAX;
use layout::LOAD_ONE;
use layout::NHART;
use layout::NPROC;
use layout::PAGE;
use layout::ST_READY;
use layout::ST_RUNNING;
use layout::ST_ZOMBIE;
use trystd::env;
use trystd::io;
use trystd::os;
use trystd::os::Hart;
use trystd::os::Info;
use trystd::os::Process;
use trystd::time;

// Ticks between screens.
const PERIOD: DWord = 1000000;

const ESC: Word = 27;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut left = -1; // screens still to show, below 0 for no end
    if args.count() > 1 {
        if args.count() == 3 && args.at(1).same("-n") {
            left = env::number(args.at(2), 10, 9).unwrap_or(0);
        }
        if left <= 0 {
            io::eprint("usage: top [-n COUNT]");
            return 2;
        }
    }
    let mut was: Option[Sample] = None;
    let mut screen = String::new();
    let mut due = time::ticks();
    loop {
        let now = sample();
        screen.clear();
        render(inout screen, was, now);
        // In one write, so that nothing comes between its parts.
        if io::write_all(io::STDOUT, screen[..]).is_err() {
            return 1;
        }
        left -= 1;
        if left == 0 {
            return 0;
        }
        was = Some(now);
        due += PERIOD;
        time::sleep_until(due);
    }
}

// The machine at one moment: all a screen shows is read first, then shown
// from here, so that the parts agree.
struct Sample {
    info: Info,
    clock: Word, // the time of day
    up: Word, // seconds since the machine started
    harts: [Option[Hart]; NHART],
    procs: Vec[Option[Process]], // by number
}

fn sample() -> Sample {
    let info = os::info();
    let mut harts: [Option[Hart]; NHART] = [None; NHART];
    for k in 0..NHART {
        harts[k] = os::hart(k - HART_MAX);
    }
    let mut procs: Vec[Option[Process]] = Vec::new();
    for pid in 0..NPROC {
        procs.push(os::process(pid));
    }
    Sample { info: info, clock: time::now(), up: time::uptime(), harts: harts, procs: procs }
}

// Add the screen for `now`, `was` being the last one's sample.
fn render(inout o: String, was: Option[Sample], now: Sample) {
    o.push(ESC);
    o.append("[H");
    o.push(ESC);
    o.append("[2J");
    summary(inout o, now);
    tasks(inout o, now);
    for k in 0..NHART {
        if let Some(h) = now.harts[k] {
            let before = match was {
                Some(w) => w.harts[k],
                None => None,
            };
            cpu(inout o, k - HART_MAX, before, h);
        }
    }
    let pages = now.info.pages();
    let free = now.info.free_pages();
    write(inout o, "Mem   : {:>6} pages total, {:>6} free, {:>6} used", pages, free, pages - free);
    write(inout o, "  ({},{:03} trytes a page)\n\n", PAGE / 1000, PAGE % 1000);
    o.append("  PID  PPID STATE    PAGES   CPU%       TIME NAME\n");
    let span = now.info.time() - (match was {
        Some(w) => w.info.time(),
        None => 0,
    });
    for pid in 0..NPROC {
        if let Some(p) = now.procs[pid] {
            let before = match was {
                Some(w) => match w.procs[pid] {
                    Some(q) => q.cpu(),
                    None => 0,
                },
                None => 0,
            };
            // The difference is right across the count's wrap, too. Below 0,
            // the slot has a new tenant.
            let ran = p.cpu() - before;
            row(inout o, pid, p, tenths(if ran < 0 { p.cpu() } else { ran }, span));
        }
    }
}

// top - HH:MM:SS up [D days, ]HH:MM:SS, trylobite R, load average: ...
fn summary(inout o: String, now: Sample) {
    o.append("top - ");
    clock(inout o, now.clock);
    o.append(" up ");
    let days = now.up / 86400;
    if days > 0 {
        write(inout o, "{}{}", days, if days == 1 { " day, " } else { " days, " });
    }
    clock(inout o, now.up);
    write(inout o, ", trylobite {}, load average: ", now.info.release());
    let load = now.info.load();
    for i in 0..3 {
        let hundredths = (load[i] * 100 + LOAD_ONE / 2) / LOAD_ONE;
        write(inout o, "{}.{:02}", hundredths / 100, hundredths % 100);
        o.append(if i == 2 { "\n" } else { ", " });
    }
}

// The time within its day of `s` seconds: HH:MM:SS.
fn clock(inout o: String, s: Word) {
    write(inout o, "{:02}:{:02}:{:02}", s / 3600 % 24, s / 60 % 60, s % 60);
}

// The processes by state: running, ready for a hart, waiting (for a call,
// a child, the clock and so on), ended.
fn tasks(inout o: String, now: Sample) {
    let mut running = 0;
    let mut ready = 0;
    let mut waiting = 0;
    let mut zombie = 0;
    for pid in 0..NPROC {
        if let Some(p) = now.procs[pid] {
            match p.state() {
                ST_RUNNING => running += 1,
                ST_READY => ready += 1,
                ST_ZOMBIE => zombie += 1,
                _ => waiting += 1,
            }
        }
    }
    write(inout o, "Tasks:{:>4} total,{:>4} running,", running + ready + waiting + zombie, running);
    write(inout o, "{:>4} ready,{:>4} waiting,{:>4} zombie\n", ready, waiting, zombie);
}

// Hart `h`'s shares of the ticks since the last screen, or since it
// started if it was not the same then.
fn cpu(inout o: String, h: Word, before: Option[Hart], now: Hart) {
    let mut base = Hart { time: now.started, started: now.started, user: 0, idle: 0, lock: 0 };
    if let Some(b) = before {
        if b.started == now.started {
            base = b;
        }
    }
    let span = now.time - base.time;
    let us = tenths(now.user - base.user, span);
    let id = tenths(now.idle - base.idle, span);
    let lk = tenths(now.lock - base.lock, span);
    let sy = (1000 - us - id - lk).max(0);
    write(inout o, "%Cpu{}{}", h, if h < 0 { ":" } else { " :" });
    write(inout o, "{:>4}.{} us,{:>4}.{} sy,", us / 10, us % 10, sy / 10, sy % 10);
    write(inout o, "{:>4}.{} lk,{:>4}.{} id\n", lk / 10, lk % 10, id / 10, id % 10);
}

// `part` of `whole` in tenths of a percent: 0 for no whole.
fn tenths(part: Word, whole: DWord) -> Word {
    if whole <= 0 || part <= 0 { 0 } else { (part as DWord * 1000 / whole) as Word }
}

// A process's line: PID, PPID (- for none), STATE, PAGES, CPU%, TIME and
// NAME (- for none).
fn row(inout o: String, pid: Word, p: Process, cpu: Word) {
    write(inout o, "{:>5}", pid);
    match p.parent() {
        Some(n) => write(inout o, "{:>6} ", n),
        None => o.append("     - "),
    }
    let end = o.len() + 7;
    p.say_state(inout o);
    while o.len() < end {
        o.append(" ");
    }
    write(inout o, "{:>6}{:>5}.{}{:>11} ", p.pages(), cpu / 10, cpu % 10, p.cpu());
    o.append(if p.name().len() == 0 { "-" } else { p.name() });
    o.append("\n");
}
