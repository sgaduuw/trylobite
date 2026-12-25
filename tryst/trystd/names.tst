// Host names: a stub resolver, which asks the IP server's name server over
// UDP (RFC 1035), as crates/trystd's net does. A lookup takes a UDP port,
// in place of any this process had.

use error;
use io::Out;
use io::STDERR;
use layout::E_TIMEDOUT;
use net;
use net::Address;
use net::Datagram;
use octets::field;
use octets::u32::U32;

const PORT: Word = 53;
const WAIT: Word = 200000; // ticks to wait for each answer,
const TRIES: Word = 3; // and how many times to ask

// A message's header, and what follows a name: in a question its type and
// class, in a record those, the time it lasts and the length of its data.
const HEADER: Word = 12;
const QUESTION: Word = 4;
const RECORD: Word = 10;

// The longest name and the longest of its labels.
const NAME_MOST: Word = 253;
const LABEL_MOST: Word = 63;

// Type A, an address, and class IN.
const A: Word = 1;
const IN: Word = 1;

// Why a name gave no address.
#[derive(Copy, Clone, Eq)]
pub enum Failure { NotAName, NoServer, NoAnswer, NoSuchHost, ServerFailed, Call(Word) }

impl Show for Failure {
    fn show[W: Writer](self, inout w: W) {
        match self {
            Failure::NotAName => w.write("not a host name"),
            Failure::NoServer => w.write("no name server"),
            Failure::NoAnswer => w.write("the name server did not answer"),
            Failure::NoSuchHost => w.write("no such host"),
            Failure::ServerFailed => w.write("the name server failed"),
            Failure::Call(code) => error::say(inout w, code),
        }
    }
}

// The complaint of program `name` about `host`, a line on standard error.
pub fn complain(name: [Tryte], host: [Tryte], why: Failure) {
    let mut o = Out::to(STDERR);
    write(inout o, "{}: {}: {}", name, host, why);
    let _ = o.line();
}

// The address `host` gives: a.b.c.d as it stands, else the first of the
// name's. Digits and dots alone that make no address are no name either:
// no top-level domain is a number.
pub fn address(host: [Tryte]) -> Result[Address, Failure] {
    if let Some(a) = Address::parse(host) {
        return Ok(a);
    }
    if host.all(fn(t) t == '.' || t >= '0' && t <= '9') {
        return Err(Failure::NotAName);
    }
    let found = lookup(host)?;
    Ok(found[0])
}

// The addresses of `name`, at least one, from the IP server's name server.
pub fn lookup(name: [Tryte]) -> Result[Vec[Address], Failure] {
    match net::nameserver().map_err(fn(e) Failure::Call(e))? {
        Some(server) => lookup_at(name, server),
        None => Err(Failure::NoServer),
    }
}

// The same, from the one at `server`.
pub fn lookup_at(name: [Tryte], server: Address) -> Result[Vec[Address], Failure] {
    // The question is numbered by the port it comes from.
    let id = net::bind(0).map_err(fn(e) Failure::Call(e))?;
    let query = question(name, id)?;
    let mut got = Datagram::new();
    for _ in 0..TRIES {
        match net::send(server, PORT, query[..]) {
            Ok(_) => {}
            // No ARP answer for the server: it is not there to answer.
            Err(E_TIMEDOUT) => return Err(Failure::NoAnswer),
            Err(e) => return Err(Failure::Call(e)),
        }
        loop {
            match got.receive(WAIT) {
                Ok(_) => {}
                Err(E_TIMEDOUT) => break,
                Err(e) => return Err(Failure::Call(e)),
            }
            if got.is_from(server, PORT) && answers(got.data(), id) {
                return addresses(got.data());
            }
        }
    }
    Err(Failure::NoAnswer)
}

// A query for `name`'s addresses, recursion desired, numbered `id`.
fn question(name: [Tryte], id: Word) -> Result[Vec[Tryte], Failure] {
    let n = name.len();
    let name = name[..if n > 0 && name[n - 1] == '.' { n - 1 } else { n }];
    // Past ASCII a name has another form (RFC 3492), which is not made here.
    if name.len() == 0 || name.len() > NAME_MOST || !name.all(fn(t) t >= 0 && t as Word < 128) {
        return Err(Failure::NotAName);
    }
    let header: [Tryte; HEADER] = [0, 0, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]; // one question
    let mut q = Vec::of(header[..]);
    field::put_n(inout q[..], 0, U32::wrap(id), 2);
    let mut at = 0;
    while at <= name.len() {
        let label = name[at..].position(fn(t) t == '.').unwrap_or(name.len() - at);
        if label == 0 || label > LABEL_MOST {
            return Err(Failure::NotAName);
        }
        q.push(label as Tryte);
        q.append(name[at..at + label]);
        at += label + 1;
    }
    let end: [Tryte; 1 + QUESTION] = [0, 0, A as Tryte, 0, IN as Tryte]; // the root first
    q.append(end[..]);
    Ok(q)
}

// Whether the message `m` is an answer, to the question numbered `id`.
fn answers(m: [Tryte], id: Word) -> bool {
    m.len() >= HEADER && two(m, 0) == id && m[2] as Word >= 128
}

// The addresses the answer `m` gives.
fn addresses(m: [Tryte]) -> Result[Vec[Address], Failure] {
    match m[3] as Word % 16 {
        0 => {}
        3 => return Err(Failure::NoSuchHost),
        _ => return Err(Failure::ServerFailed),
    }
    let mut at = HEADER;
    for _ in 0..two(m, 4) {
        at = past_name(m, at)? + QUESTION;
    }
    let mut found: Vec[Address] = Vec::new();
    for _ in 0..two(m, 6) {
        at = past_name(m, at)?;
        let data = at + RECORD;
        if data > m.len() {
            return Err(Failure::ServerFailed);
        }
        let len = two(m, at + 8);
        if data + len > m.len() {
            return Err(Failure::ServerFailed);
        }
        if two(m, at) == A && two(m, at + 2) == IN && len == 4 {
            found.push(Address::read(m, data));
        }
        at = data + len;
    }
    if found.is_empty() { Err(Failure::NoSuchHost) } else { Ok(found) }
}

// Where the name at `start` ends: after labels up to an empty one, or up to
// a pointer to the rest of it elsewhere.
fn past_name(m: [Tryte], start: Word) -> Result[Word, Failure] {
    let mut at = start;
    while at < m.len() {
        let len = m[at] as Word;
        if len == 0 {
            return Ok(at + 1);
        }
        if len >= 192 {
            return Ok(at + 2);
        }
        if len > LABEL_MOST {
            break;
        }
        at += 1 + len;
    }
    Err(Failure::ServerFailed)
}

fn two(m: [Tryte], at: Word) -> Word { field::get_n(m, at, 2).word() }
