// One question to an NTP server and its answer (SNTP, RFC 4330).

use layout::E_TIMEDOUT;
use octets::field;
use octets::u32::U32;
use octets::u32::low;
use trystd::error;
use trystd::names;
use trystd::net;
use trystd::net::Address;
use trystd::net::Datagram;
use trystd::time;

const PORT: Word = 123;
const WAIT: Word = 1000000; // ticks to wait for each answer,
const TRIES: Word = 3; // and how many times to ask

// Where a packet has what is used of it: the server's reference, then three
// timestamps, of 8 octets each.
const LENGTH: Word = 48;
const REFERENCE: Word = 12;
const ORIGINATE: Word = 24;
const RECEIVE: Word = 32;
const TRANSMIT: Word = 40;
const STAMP: Word = 8;

// Seconds from 1900-01-01, where NTP counts from, to 1970-01-01.
const NTP_UNIX: Word = 2208988800;
const TWO_31: Word = 2147483648;
const TWO_32: Word = 4294967296;
const MICROS: Word = 1000000;

// Why a server gave no time.
#[derive(Copy, Clone)]
pub enum Trouble { Name(names::Failure), Call(Word), NoAnswer, Kiss, NotSynchronised, NoTime }

impl Show for Trouble {
    fn show[W: Writer](self, inout w: W) {
        match self {
            Trouble::Name(why) => write(inout w, "{}", why),
            Trouble::Call(code) => error::say(inout w, code),
            Trouble::NoAnswer => w.write("no answer"),
            Trouble::Kiss => w.write("the server sent a kiss of death"),
            Trouble::NotSynchronised => w.write("the server is not synchronised"),
            Trouble::NoTime => w.write("the server sent no time"),
        }
    }
}

// What one exchange with a server found.
#[derive(Copy, Clone)]
pub struct Sample {
    pub offset: DWord, // µs to add to the clock
    pub delay: DWord, // µs there and back, less the server's time
    pub stratum: Word,
    pub reference: Reference,
}

// A server's reference: four letters for stratum 1 (a clock, such as
// GPS), the address of its own server above.
#[derive(Copy, Clone)]
pub struct Reference { clock: bool, id: [Tryte; 4] }

impl Show for Reference {
    fn show[W: Writer](self, inout w: W) {
        if !self.clock {
            write(inout w, "{}", Address::read(self.id[..], 0));
            return;
        }
        if self.id[0] == 0 {
            w.write("-");
        }
        for i in self.id[..].indices() {
            let c = self.id[i];
            if c == 0 {
                return;
            }
            w.write(if c > ' ' && c <= '~' { self.id[i..i + 1] } else { "?" });
        }
    }
}

// Ask the server at `address` the time, TRIES times at most.
pub fn ask(address: Address) -> Result[Sample, Trouble] {
    net::bind(0).map_err(fn(e) Trouble::Call(e))?;
    let mut got = Datagram::new();
    for _ in 0..TRIES {
        // The transmit time goes out as it is and must come back as the
        // originate time, so an old or forged answer is not taken.
        let mut query: [Tryte; LENGTH] = [0; LENGTH];
        query[0] = 4 * 8 + 3; // version 4, from a client
        let asked = time::now_micros();
        let sent = time::uptime_nanos();
        put_stamp(inout query[..], TRANSMIT, asked);
        net::send(address, PORT, query[..]).map_err(fn(e) Trouble::Call(e))?;
        loop {
            match got.receive(WAIT) {
                Ok(_) => {}
                Err(E_TIMEDOUT) => break,
                Err(e) => return Err(Trouble::Call(e)),
            }
            // The round trip by the monotonic clock: steady whatever
            // happens to the time of day meanwhile.
            let back = asked + (time::uptime_nanos() - sent) / 1000;
            if got.is_from(address, PORT) && answers(got.data(), query[TRANSMIT..]) {
                return sample(got.data(), asked, back);
            }
        }
    }
    Err(Trouble::NoAnswer)
}

// Whether `p` is a server's answer to the query sent at the timestamp
// `sent`.
fn answers(p: [Tryte], sent: [Tryte]) -> bool {
    p.len() >= LENGTH && p[0] as Word % 8 == 4 && p[ORIGINATE..ORIGINATE + STAMP].same(sent)
}

// What the answer `p` says, asked at `asked` and here at `back` by this
// machine's clock, unless its server will not serve.
fn sample(p: [Tryte], asked: DWord, back: DWord) -> Result[Sample, Trouble] {
    let stratum = p[1] as Word;
    if stratum == 0 {
        return Err(Trouble::Kiss); // RATE, DENY: go away
    }
    if p[0] as Word / 64 == 3 || stratum > 15 {
        return Err(Trouble::NotSynchronised);
    }
    if p[TRANSMIT..LENGTH].all(fn(o) o == 0) {
        return Err(Trouble::NoTime);
    }
    let came = stamp(p, RECEIVE);
    let left = stamp(p, TRANSMIT);
    let mut id: [Tryte; 4] = [0; 4];
    for i in id[..].indices() {
        id[i] = p[REFERENCE + i];
    }
    Ok(Sample {
        offset: ((came - asked) + (left - back)) / 2,
        delay: (back - asked) - (left - came),
        stratum: stratum,
        reference: Reference { clock: stratum == 1, id: id },
    })
}

// Make the 8 octets of `p` from `at` an NTP timestamp of `us`, µs since the
// Unix epoch: seconds since 1900 in 32 bits, then the fraction of a second
// in 32.
fn put_stamp(inout p: [Tryte], at: Word, us: DWord) {
    let part = low((us % MICROS as DWord) as Word, MICROS); // the µs, never below 0
    let secs = ((us - part as DWord) / MICROS as DWord) as Word;
    field::put_n(inout p, at, U32::wrap(secs + NTP_UNIX), 4);
    // µs × 2^32 / 10^6 is µs × 4294.967296: in two parts, so that no
    // product outgrows a word.
    field::put_n(inout p, at + 4, U32::wrap(part * 4294 + part * 967296 / MICROS), 4);
}

// The NTP timestamp of `p` at `at` as µs since the Unix epoch. Its seconds
// wrap in 2036; one with the top bit clear is taken to be after that (RFC
// 4330, section 3), which holds until 2104.
fn stamp(p: [Tryte], at: Word) -> DWord {
    let secs = field::get_n(p, at, 4).word();
    let since = (if secs < TWO_31 { secs + TWO_32 } else { secs }) - NTP_UNIX;
    // The fraction's µs, rounded down.
    let part = field::get_n(p, at + 4, 4).word() as DWord * MICROS as DWord / TWO_32 as DWord;
    since as DWord * MICROS as DWord + part
}
