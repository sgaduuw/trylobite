// ntpd [-n | -q] [SERVER]: keep the time of day right by asking NTP
// servers (SNTP, RFC 4330): the addresses of pool.ntp.org, or of the
// SERVER named, up to SOURCES of them, or the one address given.
// /etc/init starts it: each round it asks every source, steps the clock
// by the offset the one with the shortest round trip found, then waits
// POLL ticks (about 17 minutes on a live machine), RETRY after a round
// with no answer, which also looks the name up again. It keeps a log,
// /var/log/ntpd (sbin/logd), of when it first sets the clock and when it
// has to step it by more than STEP_LOUD. A failure it reports once it has
// failed QUIET rounds in a row, and not again until an answer comes: with
// no logd the console has these lines, and a machine run without a
// network should not have it in the middle of a session.
//
// While it waits it serves as "ntp" (NTP_PROTOCOL): NTP_STATUS gives
// its state as text, which sbin/ntpctl shows (docs/kernel.md, The time
// of day, for the format).
//
// -q asks once, sets the clock and exits, as ntpd -q does. -n asks
// once and prints what each source said, setting nothing; any program
// may do that, while setting the clock is for programs init starts (the
// kernel says "not allowed" to the rest).

mod exchange;

use exchange::Sample;
use exchange::Trouble;
use layout::E_INVAL;
use layout::NOTE_ALARM;
use layout::NTP_PROTOCOL;
use layout::NTP_STATUS;
use trystd::env;
use trystd::error;
use trystd::io;
use trystd::io::Out;
use trystd::ipc;
use trystd::ipc::Received;
use trystd::log;
use trystd::names;
use trystd::net::Address;
use trystd::time;

const SOURCES: Word = 4; // addresses of a name to ask at most
const POLL: Word = 1024000000; // ticks between rounds: 1,024 s at a million a second,
const RETRY: Word = 64000000; // and after a round with no answer, 64 s
const QUIET: Word = 3; // failed rounds in a row before one is reported
const STEP_LOUD: Word = 128000; // µs: a step this large is worth a line in the log

#[derive(Copy, Clone, Eq)]
enum Mode { Daemon, Once, Show }

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut mode = Mode::Daemon;
    let mut named: Option[Word] = None;
    for i in 1..args.count() {
        let arg = args.at(i);
        if arg.same("-q") && mode == Mode::Daemon {
            mode = Mode::Once;
        } else if arg.same("-n") && mode == Mode::Daemon {
            mode = Mode::Show;
        } else if named.is_none() && (arg.len() == 0 || arg[0] != '-') {
            named = Some(i);
        } else {
            io::eprint("usage: ntpd [-n | -q] [SERVER]");
            return 2;
        }
    }
    let mut ntp = Ntp::new(match named {
        Some(i) => args.at(i),
        None => "pool.ntp.org",
    });
    if mode == Mode::Daemon { daemon(inout ntp) } else { once(inout ntp, mode) }
}

// Ask once, and say what each source said or set the clock by the best.
fn once(inout ntp: Ntp, mode: Mode) -> Word {
    if let Err(e) = ntp.resolve() {
        complain(ntp.server, e);
        return 1;
    }
    let best = ntp.round();
    for s in ntp.sources[..] {
        let name = Name { server: ntp.server, address: s.address };
        match s.last {
            Ok(_) => {
                if mode == Mode::Show {
                    let x = s.good.unwrap();
                    let mut out = Out::to(io::STDOUT);
                    write(inout out, "{}: offset {} s, ", name, Secs { us: x.offset });
                    write(inout out, "delay {} s, stratum {}", Secs { us: x.delay }, x.stratum);
                    let _ = out.line();
                }
            }
            Err(e) => complain(format("{}", name)[..], e),
        }
    }
    match best {
        Err(_) => 1,
        Ok(i) => {
            if mode == Mode::Show {
                return 0;
            }
            if let Err(e) = ntp.step(i) {
                return cannot_set(e);
            }
            let mut out = Out::to(io::STDOUT);
            out.str(ntp.stepped_by(i)[..]);
            let _ = out.line();
            0
        }
    }
}

fn complain(what: [Tryte], why: Trouble) { io::eprint(format("ntpd: {}: {}", what, why)[..]); }

// The clock may not be set: say so, to whoever started this, and exit
// with 1.
fn cannot_set(code: Word) -> Word {
    error::complain("ntpd", "setting the clock", code);
    1
}

// Say `line` in the daemon's log, or on the console if it has none. The
// log is opened for each, there being few: no wait for logd at boot, and
// one started again is found. Closing it ends the line.
fn tell(line: [Tryte]) {
    let said = match log::open("ntpd") {
        Ok(log) => io::write_all(log.fd(), line),
        Err(e) => Err(e),
    };
    if said.is_err() {
        io::eprint(line);
    }
}

// Ask, step, serve status until the next round, for ever: an exit only
// when the clock may not be set, which asking again will not change.
fn daemon(inout ntp: Ntp) -> Word {
    // Without the name (another ntpd has it) it still keeps time.
    let serving = ipc::register("ntp\0", NTP_PROTOCOL).is_ok();
    let mut failures = 0;
    loop {
        let answered = match ntp.resolve() {
            Ok(_) => ntp.round(),
            Err(e) => Err(e),
        };
        ntp.poll = match answered {
            Ok(i) => {
                let offset = ntp.sources[i].good.unwrap().offset;
                let loud = ntp.stepped.is_none() || offset.abs() >= STEP_LOUD as DWord;
                if let Err(e) = ntp.step(i) {
                    return cannot_set(e);
                }
                if loud {
                    tell(ntp.stepped_by(i)[..]);
                }
                failures = 0;
                POLL
            }
            Err(why) => {
                failures += 1;
                if failures == QUIET {
                    tell(format("ntpd: {}: {}", ntp.server, why)[..]);
                }
                RETRY
            }
        };
        let until = time::ticks() + ntp.poll as DWord;
        if serving {
            serve(ntp, until);
        } else {
            time::sleep_until(until);
        }
    }
}

// Answer those who ask for the state, until the machine's clock reaches
// `until`.
fn serve(ntp: Ntp, until: DWord) {
    ipc::alarm_until(until);
    loop {
        match ipc::receive() {
            Received::Notice(NOTE_ALARM) => return,
            Received::Notice(_) => {}
            Received::Call(who, words) => {
                if words[0] == NTP_STATUS {
                    ipc::reply_text(who, ntp.status()[..], words[1], words[2]);
                } else {
                    ipc::reply(who, E_INVAL);
                }
            }
        }
    }
}

// One address of the server, and how it has answered. Moments, here and
// below, are seconds of the monotonic clock, which the steps do not move.
struct Source {
    address: Address,
    reach: Word, // the last 8 rounds as 8 bits, the newest lowest: 1 for an answer
    when: Word, // its last answer, if there is one
    last: Result[(), Trouble], // how its last round went
    good: Option[Sample], // its last answer
    selected: bool, // its offset set the clock last
}

impl Source {
    // Take note of how a round went for it.
    fn hear(inout self, got: Result[Sample, Trouble]) {
        self.reach = self.reach * 2 % 256;
        self.selected = false;
        match got {
            Ok(sample) => {
                self.reach += 1;
                self.when = time::uptime();
                self.good = Some(sample);
                self.last = Ok(());
            }
            Err(e) => self.last = Err(e),
        }
    }
}

// The daemon's state, which NTP_STATUS reports.
struct Ntp {
    server: [Tryte],
    sources: Vec[Source],
    stepped: Option[Step], // the last, if the clock has been set
    poll: Word,
}

// When the clock was stepped, and by how many µs.
#[derive(Copy, Clone)]
struct Step { when: Word, by: DWord }

impl Ntp {
    fn new(server: [Tryte]) -> Ntp from server {
        Ntp { server: server, sources: Vec::new(), stepped: None, poll: 0 }
    }

    // Look the server up while no source has answered for 8 rounds:
    // pools hand out other addresses, and the network may have come up.
    fn resolve(inout self) -> Result[(), Trouble] {
        if self.sources[..].any(fn(s) s.reach != 0) {
            return Ok(());
        }
        let found = match Address::parse(self.server) {
            Some(a) => {
                let mut one: Vec[Address] = Vec::new();
                one.push(a);
                one
            }
            None => names::lookup(self.server).map_err(fn(e) Trouble::Name(e))?,
        };
        self.sources = Vec::new();
        for a in found[..found.len().min(SOURCES)] {
            self.sources.push(Source {
                address: a,
                reach: 0,
                when: 0,
                last: Ok(()),
                good: None,
                selected: false,
            });
        }
        Ok(())
    }

    // Ask every source once: the one to take the time from (the shortest
    // round trip), or the last trouble if none answered.
    fn round(inout self) -> Result[Word, Trouble] {
        let mut best: Option[Word] = None;
        let mut shortest: DWord = 0;
        let mut trouble = Trouble::NoAnswer;
        for i in self.sources[..].indices() {
            let got = exchange::ask(self.sources[i].address);
            self.sources[i].hear(got);
            match got {
                Ok(sample) => {
                    if best.is_none() || sample.delay < shortest {
                        best = Some(i);
                        shortest = sample.delay;
                    }
                }
                Err(e) => trouble = e,
            }
        }
        best.ok_or_else(fn() trouble)
    }

    // Step the clock by what source `i` found.
    fn step(inout self, i: Word) -> Result[(), Word] {
        let offset = self.sources[i].good.unwrap().offset;
        time::step(offset)?;
        self.sources[i].selected = true;
        self.stepped = Some(Step { when: time::uptime(), by: offset });
        Ok(())
    }

    // What there is to say of the step by what source `i` found.
    fn stepped_by(self, i: Word) -> String {
        let by = Secs { us: self.sources[i].good.unwrap().offset };
        let name = Name { server: self.server, address: self.sources[i].address };
        format("ntpd: clock stepped by {} s ({})", by, name)
    }

    // NTP_STATUS: a line of words for the daemon, then one per source.
    //   server NAME POLL-TICKS SYNCED(0/1) STEPPED-AT STEP-µs
    //   source ADDRESS STRATUM REACH WHEN OFFSET-µs DELAY-µs SELECTED REFID
    // STEPPED-AT and WHEN are Unix seconds, 0 for never; REACH is the
    // last 8 rounds as a number, 1 bits for answers; REFID is the
    // server's reference, "-" when it has said none.
    fn status(self) -> String {
        // What turns a moment into the time of day, as it is now.
        let boot = time::now() - time::uptime();
        let mut out = String::new();
        write(inout out, "server {} {} ", self.server, self.poll);
        match self.stepped {
            Some(s) => write(inout out, "1 {} {}\n", boot + s.when, s.by),
            None => out.write("0 0 0\n"),
        }
        for s in self.sources[..] {
            write(inout out, "source {} ", s.address);
            match s.good {
                Some(x) => {
                    write(inout out, "{} {} {} ", x.stratum, s.reach, boot + s.when);
                    let selected = if s.selected { 1 } else { 0 };
                    write(inout out, "{} {} {} {}\n", x.offset, x.delay, selected, x.reference);
                }
                None => write(inout out, "0 {} 0 0 0 0 -\n", s.reach),
            }
        }
        out
    }
}

// An address of the server's: alone when the server was named by it, else
// the name and then the address.
struct Name { server: [Tryte], address: Address }

impl Show for Name {
    fn show[W: Writer](self, inout w: W) {
        if Address::parse(self.server).is_none() {
            write(inout w, "{} ", self.server);
        }
        write(inout w, "{}", self.address);
    }
}

// µs as seconds with a sign and six decimals: +0.004213.
struct Secs { us: DWord }

impl Show for Secs {
    fn show[W: Writer](self, inout w: W) {
        w.write(if self.us < 0 { "-" } else { "+" });
        let us = self.us.abs();
        write(inout w, "{}.{:06}", us / 1000000, (us % 1000000) as Word);
    }
}
