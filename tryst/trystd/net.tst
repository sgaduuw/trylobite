// The network, through the IP server (docs/kernel.md, The network), for
// IPv4: addresses, how the server is set up, ping, TCP connections and UDP
// datagrams, as crates/trystd's net has them. Names are names.tst's.
//
// What goes over the network is octets, one a tryte. Nothing here checks
// that what a program sends is: `are_octets` does, for a program whose
// data may be other text.

use layout::DATAGRAM_MAX;
use layout::E_INVAL;
use layout::E_IO;
use layout::IO_SHUTDOWN;
use layout::IO_TIMEOUT;
use layout::IP_ACCEPT;
use layout::IP_ADDRESS;
use layout::IP_BIND;
use layout::IP_CONFIG;
use layout::IP_CONNECT;
use layout::IP_LISTEN;
use layout::IP_NAMESERVER;
use layout::IP_PING;
use layout::IP_PROTOCOL;
use layout::IP_RECEIVE;
use layout::IP_SEND;
use layout::NET_PROTOCOL;
use layout::NS_KEEP;
use layout::NT_ADDRESS;
use layout::SYS_CALL;
use layout::SYS_CLOSE;
use layout::SYS_IOCALL;
use env;
use io;
use octets::field;
use octets::u32::U32;
use sys::server;
use sys::tst_sys;
use sys::tst_sys2;

// An IPv4 address: a.b.c.d is a * 2^24 + b * 2^16 + c * 2^8 + d.
#[derive(Copy, Clone, Eq)]
pub struct Address { bits: U32 }

impl Address {
    // a.b.c.d, each 0 to 255 in decimal.
    pub fn parse(s: [Tryte]) -> Option[Address] {
        let mut bits = 0;
        let mut at = 0;
        for part in 0..4 {
            let end = if part == 3 { s.len() } else { at + s[at..].position(fn(t) t == '.')? };
            let n = env::number(s[at..end], 10, 3)?;
            if n > 255 {
                return None;
            }
            bits = bits * 256 + n;
            at = end + 1;
        }
        Some(Address { bits: U32::wrap(bits) })
    }

    // The four octets of `m` from `at`.
    pub fn read(m: [Tryte], at: Word) -> Address {
        Address { bits: field::get_n(m, at, 4) }
    }

    // Everyone's on this network.
    pub fn everyone() -> Address { Address { bits: U32::wrap(-1) } }

    // Make the four octets of `m` from `at` this one.
    pub fn put(self, inout m: [Tryte], at: Word) { field::put_n(inout m, at, self.bits, 4); }

    // The address a call gives or takes for one there may not be: 0.0.0.0
    // for none.
    fn some(word: Word) -> Option[Address] {
        if word == 0 { None } else { Some(Address { bits: U32::wrap(word) }) }
    }

    // This one, or None for 0.0.0.0, which stands for none.
    pub fn given(self) -> Option[Address] { Address::some(self.word()) }

    // This one with all but its first `prefix` bits 0, 0 to 32: its network.
    pub fn masked(self, prefix: Word) -> Address {
        let mut size = 1;
        for _ in prefix..32 {
            size *= 2;
        }
        Address { bits: U32::wrap(self.word() / size * size) }
    }

    fn word(self) -> Word { self.bits.word() }
}

impl Show for Address {
    fn show[W: Writer](self, inout w: W) {
        let n = self.word();
        write(inout w, "{}.{}.{}.{}", n / 16777216, n / 65536 % 256, n / 256 % 256, n % 256);
    }
}

// `s` as a port, 1 to 65535.
pub fn port(s: [Tryte]) -> Option[Word] {
    env::number(s, 10, 5).filter(fn(n) n >= 1 && n <= 65535)
}

// Whether each tryte of `s` is an octet. The IP server takes any, but the
// network device refuses a frame with one that is not, so what a program
// writes to a connection would be tried again until it timed out.
pub fn are_octets(s: [Tryte]) -> bool {
    s.all(fn(t) t >= 0 && t as Word < 256)
}

// Whether there is an IP server.
pub fn is_there() -> bool { ip().is_ok() }

fn ip() -> Result[Word, Word] { server("ip\0", IP_PROTOCOL) }

// Operation `op` of the IP server, for one whose arguments are numbers.
fn call(op: Word, a: Word, b: Word, c: Word) -> Result[Word, Word] {
    let pid = ip()?;
    // SAFETY: none of the operations its callers name, all but IP_SEND and
    // IP_RECEIVE, takes an address of memory.
    let got = unsafe { tst_sys(SYS_CALL, pid, op, a, b, c) };
    if got < 0 { Err(got) } else { Ok(got) }
}

// --- the server's setup -------------------------------------------------------

// The machine's address, the length of its network's prefix, 0 to 32, and
// where packets for other networks go, if anywhere.
#[derive(Copy, Clone)]
pub struct Config { pub address: Address, pub prefix: Word, pub gateway: Option[Address] }

impl Config {
    // Add it as ifconfig and dhcp say it, with the name server there is.
    pub fn describe[W: Writer](self, inout w: W, nameserver: Option[Address]) {
        write(inout w, "inet {}/{} gateway ", self.address, self.prefix);
        say_or_none(inout w, self.gateway);
        w.write(" nameserver ");
        say_or_none(inout w, nameserver);
    }
}

fn say_or_none[W: Writer](inout w: W, a: Option[Address]) {
    match a {
        Some(a) => write(inout w, "{}", a),
        None => w.write("none"),
    }
}

pub fn config() -> Result[Config, Word] {
    let pid = ip()?;
    let mut more: [Word; 3] = [0; 3];
    // SAFETY: the call names no memory, and the rest of its answer goes to
    // all words of more, which is this call's alone.
    let got = unsafe {
        tst_sys2(SYS_CALL, pid, IP_ADDRESS, 0, builtin::addr_mut(more[0]) as Word)
    };
    if got < 0 {
        return Err(got);
    }
    let address = Address { bits: U32::wrap(more[0]) };
    Ok(Config { address: address, prefix: more[1], gateway: Address::some(more[2]) })
}

// Give the IP server `c`: E_INVAL for one it refuses.
pub fn set_config(c: Config) -> Result[(), Word] {
    call(IP_CONFIG, c.address.word(), c.prefix, or_none(c.gateway))?;
    Ok(())
}

// The name server that resolvers ask, if there is one.
pub fn nameserver() -> Result[Option[Address], Word] {
    Ok(Address::some(call(IP_NAMESERVER, NS_KEEP, 0, 0)?))
}

pub fn set_nameserver(to: Option[Address]) -> Result[(), Word] {
    call(IP_NAMESERVER, or_none(to), 0, 0)?;
    Ok(())
}

fn or_none(a: Option[Address]) -> Word { a.map(fn(a) a.word()).unwrap_or(0) }

// Send an echo request numbered `seq`, 0 to 65535, and wait up to `wait`
// ticks for its reply: E_TIMEDOUT when none came, E_BUSY while another
// ping is under way.
pub fn ping(to: Address, seq: Word, wait: Word) -> Result[(), Word] {
    call(IP_PING, to.word(), seq, wait)?;
    Ok(())
}

// The network interface's Ethernet address, six octets, from the network
// server.
pub fn hardware_address() -> Result[[Tryte; 6], Word] {
    let pid = server("net\0", NET_PROTOCOL)?;
    let mut more: [Word; 3] = [0; 3];
    // SAFETY: the call names no memory, and the rest of its answer goes to
    // all words of more, which is this call's alone.
    let got = unsafe {
        tst_sys2(SYS_CALL, pid, NT_ADDRESS, 0, builtin::addr_mut(more[0]) as Word)
    };
    if got < 0 {
        return Err(got);
    }
    let mut octets: [Tryte; 6] = [0; 6];
    field::put_n(inout octets[..], 0, U32::wrap(more[0]), 3);
    field::put_n(inout octets[..], 3, U32::wrap(more[1]), 3);
    Ok(octets)
}

// --- TCP ----------------------------------------------------------------------

// A connection, closed when it goes out of scope: what was written to it
// is still delivered.
pub struct Connection { fd: Word }

// Open one to `port` at `to`, waiting for the handshake.
pub fn connect(to: Address, port: Word) -> Result[Connection, Word] {
    Ok(Connection { fd: call(IP_CONNECT, to.word(), port, 0)? })
}

// Take connections to `port` from now on, in place of any port this
// process listened on; 0 stops. The port holds at most `limit` at once,
// accepted or not, and the IP server keeps that many for it, E_NOSPC if it
// cannot: 0 for LISTEN_DEFAULT.
pub fn listen(port: Word, limit: Word) -> Result[(), Word] {
    call(IP_LISTEN, port, limit, 0)?;
    Ok(())
}

// One end of a connection.
#[derive(Copy, Clone)]
pub struct End { pub address: Address, pub port: Word }

impl Show for End {
    fn show[W: Writer](self, inout w: W) {
        write(inout w, "{}:{}", self.address, self.port);
    }
}

// Wait for a connection to the port this process listens on: it, and its
// other end.
pub fn accept() -> Result[(Connection, End), Word] {
    let pid = ip()?;
    let mut more: [Word; 3] = [0; 3];
    // SAFETY: the call names no memory, and the rest of its answer goes to
    // all words of more, which is this call's alone.
    let got = unsafe { tst_sys2(SYS_CALL, pid, IP_ACCEPT, 0, builtin::addr_mut(more[0]) as Word) };
    if got < 0 {
        return Err(got);
    }
    let end = End { address: Address { bits: U32::wrap(more[0]) }, port: more[1] };
    Ok((Connection { fd: got }, end))
}

impl Connection {
    // Its descriptor, for io's calls while the connection is there: a read
    // gives 0 once the other end has closed.
    pub fn fd(self) -> Word { self.fd }

    // From now on a read that waits `read` ticks with nothing coming is
    // E_TIMEDOUT, and so is a write that waits `write` with nothing going:
    // 0 for no limit. The connection stays as it was.
    pub fn set_limits(self, read: Word, write: Word) -> Result[(), Word] {
        // SAFETY: the call names no memory.
        let got = unsafe { tst_sys(SYS_IOCALL, self.fd, IO_TIMEOUT, read, write, 0) };
        if got < 0 { Err(got) } else { Ok(()) }
    }

    // No more writing: the other end reads to its end.
    pub fn end_writing(self) -> Result[(), Word] {
        // SAFETY: the call names no memory.
        let got = unsafe { tst_sys(SYS_IOCALL, self.fd, IO_SHUTDOWN, 0, 0, 0) };
        if got < 0 { Err(got) } else { Ok(()) }
    }
}

impl Drop for Connection {
    fn drop(inout self) {
        // SAFETY: no argument is an address. The descriptor is this
        // Connection's alone, and closing it cannot fail.
        unsafe { tst_sys(SYS_CLOSE, self.fd, 0, 0, 0, 0) };
    }
}

// --- UDP ----------------------------------------------------------------------

// What a datagram has before its data as the IP server takes and gives it:
// the other end's address and port, four octets and two.
const PEER: Word = 6;

// Take UDP port `port`, or with 0 a free one, in place of any this process
// had, for `send` and `Datagram::receive`: the port.
pub fn bind(port: Word) -> Result[Word, Word] { call(IP_BIND, port, 0, 0) }

// Send `data` to `port` at `to`, from this process's port.
pub fn send(to: Address, port: Word, data: [Tryte]) -> Result[(), Word] {
    if data.len() > DATAGRAM_MAX {
        return Err(E_INVAL);
    }
    let pid = ip()?;
    let mut buf: [Tryte; PEER + DATAGRAM_MAX] = [0; PEER + DATAGRAM_MAX];
    to.put(inout buf[..], 0);
    field::put_n(inout buf[..], 4, U32::wrap(port), 2);
    for i in data.indices() {
        buf[PEER + i] = data[i];
    }
    // SAFETY: the server reads the trytes of buf that were just written.
    let got = unsafe {
        tst_sys(SYS_CALL, pid, IP_SEND, builtin::addr(buf[0]) as Word, PEER + data.len(), 0)
    };
    if got < 0 { Err(got) } else { Ok(()) }
}

// Room for a datagram, and the last one received.
pub struct Datagram { n: Word, buf: [Tryte; PEER + DATAGRAM_MAX] }

impl Datagram {
    pub fn new() -> Datagram { Datagram { n: 0, buf: [0; PEER + DATAGRAM_MAX] } }

    // Wait up to `wait` ticks, or for ever with 0, for the next datagram to
    // this process's port: E_TIMEDOUT if none came.
    pub fn receive(inout self, wait: Word) -> Result[(), Word] {
        let pid = ip()?;
        let most = self.buf.len();
        self.n = 0;
        // SAFETY: the server writes at most that many trytes from buf's
        // first, and buf is this call's alone.
        let got = unsafe {
            tst_sys(SYS_CALL, pid, IP_RECEIVE, builtin::addr_mut(self.buf[0]) as Word, most, wait)
        };
        if got < PEER {
            return Err(if got < 0 { got } else { E_IO });
        }
        self.n = got - PEER;
        Ok(())
    }

    pub fn data(self) -> [Tryte] from self { self.buf[PEER..PEER + self.n] }

    // The port it came from.
    pub fn port(self) -> Word { field::get_n(self.buf[..], 4, 2).word() }

    // Whether it came from `port` at `sender`.
    pub fn is_from(self, sender: Address, port: Word) -> bool {
        Address::read(self.buf[..], 0) == sender && self.port() == port
    }
}
