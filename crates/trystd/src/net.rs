//! Sockets, from the IP server (docs/kernel.md, Packets), as std::net
//! has them, for IPv4: `TcpStream`, `TcpListener`, `UdpSocket`, and a
//! stub resolver, `lookup_host`, which asks the IP server's name server
//! over UDP, and the IP server's own calls: its setup (`config`,
//! `set_config`, `set_nameserver`) and `ping`.
//!
//! The IP server gives each process one UDP port and one TCP port to
//! listen on, so a second `UdpSocket` (or a lookup, which needs a UDP
//! port) takes the port in place of the first's, and likewise a second
//! `TcpListener`. Connections have no such limit, past the descriptors.

use alloc::string::String;
use alloc::vec::Vec;
use core::fmt;
use core::str::FromStr;
use core::sync::atomic::{AtomicU32, Ordering};
use core::time::Duration;

use trynum::Word;

use crate::fs::OwnedFd;
use crate::io::{self, ErrorKind, Read, Write};
use crate::sys::{self, IP, word};

/// An IPv4 address.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
#[cfg_attr(test, derive(Debug))]
pub struct Ipv4Addr(u32);

impl Ipv4Addr {
    pub const UNSPECIFIED: Ipv4Addr = Ipv4Addr(0);
    /// 255.255.255.255: every host on the wire. A datagram to it goes
    /// out to everyone, and one to it comes in as if to us.
    pub const BROADCAST: Ipv4Addr = Ipv4Addr(u32::MAX);
    pub const LOCALHOST: Ipv4Addr = Ipv4Addr::new(127, 0, 0, 1);

    pub const fn new(a: u8, b: u8, c: u8, d: u8) -> Ipv4Addr {
        Ipv4Addr(u32::from_be_bytes([a, b, c, d]))
    }

    pub const fn octets(&self) -> [u8; 4] {
        self.0.to_be_bytes()
    }

    pub const fn to_bits(self) -> u32 {
        self.0
    }

    pub const fn from_bits(bits: u32) -> Ipv4Addr {
        Ipv4Addr(bits)
    }

    pub const fn is_unspecified(&self) -> bool {
        self.0 == 0
    }
}

impl fmt::Display for Ipv4Addr {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        let [a, b, c, d] = self.octets();
        write!(f, "{a}.{b}.{c}.{d}")
    }
}

/// A string that is not an address, or not an address and port.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct AddrParseError;

impl fmt::Display for AddrParseError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("invalid IP address syntax")
    }
}

impl FromStr for Ipv4Addr {
    type Err = AddrParseError;

    /// a.b.c.d, each 0 to 255 in decimal.
    fn from_str(s: &str) -> Result<Ipv4Addr, AddrParseError> {
        let mut octets = [0u8; 4];
        let mut parts = s.split('.');
        for octet in &mut octets {
            let part = parts.next().ok_or(AddrParseError)?;
            if part.is_empty() || part.len() > 3 || !part.bytes().all(|c| c.is_ascii_digit()) {
                return Err(AddrParseError);
            }
            *octet = part.parse().map_err(|_| AddrParseError)?;
        }
        if parts.next().is_some() {
            return Err(AddrParseError);
        }
        Ok(Ipv4Addr(u32::from_be_bytes(octets)))
    }
}

/// An IPv4 address and a port.
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
#[cfg_attr(test, derive(Debug))]
pub struct SocketAddrV4 {
    ip: Ipv4Addr,
    port: u16,
}

pub type SocketAddr = SocketAddrV4;

impl SocketAddrV4 {
    pub const fn new(ip: Ipv4Addr, port: u16) -> SocketAddrV4 {
        SocketAddrV4 { ip, port }
    }

    pub const fn ip(&self) -> &Ipv4Addr {
        &self.ip
    }

    pub const fn port(&self) -> u16 {
        self.port
    }

    /// `new` in words: None for a port past 65,535 or below 0, rather
    /// than the port it would be cut to.
    pub fn new_w(ip: Ipv4Addr, port: Word) -> Option<SocketAddrV4> {
        let port = port.to_u32()?.try_into().ok()?;
        Some(SocketAddrV4 { ip, port })
    }

    pub fn port_w(&self) -> Word {
        Word::new(self.port.into())
    }
}

impl fmt::Display for SocketAddrV4 {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}:{}", self.ip, self.port)
    }
}

impl FromStr for SocketAddrV4 {
    type Err = AddrParseError;

    fn from_str(s: &str) -> Result<SocketAddrV4, AddrParseError> {
        let (ip, port) = s.rsplit_once(':').ok_or(AddrParseError)?;
        Ok(SocketAddrV4 {
            ip: ip.parse()?,
            port: port.parse().map_err(|_| AddrParseError)?,
        })
    }
}

/// What names a socket address: one, an address and a port, or a host
/// name and a port (`("example.org", 80)`, `"example.org:80"`), the
/// name looked up. Unlike std's it gives one address, a name's first.
pub trait ToSocketAddrs {
    fn to_socket_addr(&self) -> io::Result<SocketAddrV4>;
}

impl ToSocketAddrs for SocketAddrV4 {
    fn to_socket_addr(&self) -> io::Result<SocketAddrV4> {
        Ok(*self)
    }
}

impl ToSocketAddrs for (Ipv4Addr, u16) {
    fn to_socket_addr(&self) -> io::Result<SocketAddrV4> {
        Ok(SocketAddrV4::new(self.0, self.1))
    }
}

impl ToSocketAddrs for (&str, u16) {
    fn to_socket_addr(&self) -> io::Result<SocketAddrV4> {
        Ok(SocketAddrV4::new(host_address(self.0)?, self.1))
    }
}

impl ToSocketAddrs for str {
    fn to_socket_addr(&self) -> io::Result<SocketAddrV4> {
        let (host, port) = self.rsplit_once(':').ok_or(BAD_ADDRESS)?;
        let port = port.parse().map_err(|_| BAD_ADDRESS)?;
        (host, port).to_socket_addr()
    }
}

impl ToSocketAddrs for String {
    fn to_socket_addr(&self) -> io::Result<SocketAddrV4> {
        self.as_str().to_socket_addr()
    }
}

impl<T: ToSocketAddrs + ?Sized> ToSocketAddrs for &T {
    fn to_socket_addr(&self) -> io::Result<SocketAddrV4> {
        (**self).to_socket_addr()
    }
}

const BAD_ADDRESS: io::Error = io::Error::new(ErrorKind::InvalidInput, "invalid socket address");

/// Which way to shut a connection.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub enum Shutdown {
    /// Nothing changes: the IP server cannot refuse what comes.
    Read,
    /// No more writing: the other end reads its end.
    Write,
    Both,
}

/// A TCP connection.
#[cfg_attr(test, derive(Debug))]
pub struct TcpStream {
    fd: OwnedFd,
    peer: SocketAddrV4,
    // The time limits last set, in ticks, 0 for none: IO_TIMEOUT sets
    // both at once, so each set sends the other as it stands. Atomics,
    // not Cells, as threads share a stream (Arc<TcpStream>); two threads
    // setting at once may leave the connection with either's other limit.
    read_limit: AtomicU32,
    write_limit: AtomicU32,
}

impl TcpStream {
    /// Open a connection (IP_CONNECT), waiting for the handshake.
    pub fn connect<A: ToSocketAddrs>(addr: A) -> io::Result<TcpStream> {
        let peer = addr.to_socket_addr()?;
        let fd = IP.callu(sys::IP_CONNECT, &[peer.ip.0, peer.port as u32])?;
        Ok(TcpStream::new(OwnedFd::from_raw(fd), peer))
    }

    fn new(fd: OwnedFd, peer: SocketAddrV4) -> TcpStream {
        TcpStream {
            fd,
            peer,
            read_limit: AtomicU32::new(0),
            write_limit: AtomicU32::new(0),
        }
    }

    pub fn peer_addr(&self) -> io::Result<SocketAddrV4> {
        Ok(self.peer)
    }

    pub fn shutdown(&self, how: Shutdown) -> io::Result<()> {
        match how {
            Shutdown::Read => Ok(()),
            Shutdown::Write | Shutdown::Both => self.fd.iocall(sys::IO_SHUTDOWN, 0, 0).map(|_| ()),
        }
    }

    pub fn as_fd(&self) -> &OwnedFd {
        &self.fd
    }

    pub fn into_fd(self) -> OwnedFd {
        self.fd
    }

    /// The connection a descriptor names, such as one a parent passed as
    /// standard input (an inetd-style server, sbin/sshd -i). Its peer is
    /// not known: peer_addr says 0.0.0.0:0.
    pub fn from_fd(fd: OwnedFd) -> TcpStream {
        TcpStream::new(fd, SocketAddrV4::new(Ipv4Addr::UNSPECIFIED, 0))
    }

    /// A read that waits this long with no data fails with TimedOut,
    /// and leaves the connection as it was; None waits for ever, and
    /// `Some(Duration::ZERO)` is InvalidInput, as std's. The limit is the
    /// connection's (IO_TIMEOUT), so every descriptor and thread on it
    /// shares it; a stream from `from_fd` starts out knowing none.
    pub fn set_read_timeout(&self, d: Option<Duration>) -> io::Result<()> {
        let ticks = ticks_of(d)?;
        self.limits(ticks, self.write_limit.load(Ordering::Relaxed))?;
        self.read_limit.store(ticks, Ordering::Relaxed);
        Ok(())
    }

    /// A write that waits this long with none of it going in stops: Ok
    /// with how much went in, or TimedOut if none did. The wait starts
    /// again each time some goes in. Otherwise as `set_read_timeout`.
    pub fn set_write_timeout(&self, d: Option<Duration>) -> io::Result<()> {
        let ticks = ticks_of(d)?;
        self.limits(self.read_limit.load(Ordering::Relaxed), ticks)?;
        self.write_limit.store(ticks, Ordering::Relaxed);
        Ok(())
    }

    pub fn read_timeout(&self) -> io::Result<Option<Duration>> {
        Ok(duration_of(self.read_limit.load(Ordering::Relaxed)))
    }

    pub fn write_timeout(&self) -> io::Result<Option<Duration>> {
        Ok(duration_of(self.write_limit.load(Ordering::Relaxed)))
    }

    /// IO_TIMEOUT: both limits, in ticks.
    fn limits(&self, read: u32, write: u32) -> io::Result<()> {
        // Each is at most i32::MAX (ticks_of).
        self.fd.iocall(sys::IO_TIMEOUT, read as i32, write as i32).map(|_| ())
    }
}

/// A time limit in ticks (microseconds), rounded up, for IO_TIMEOUT: 0
/// for None. Zero is InvalidInput, as std's, and so is one past
/// i32::MAX ticks (about 35 minutes), the most a call's word takes here.
pub(crate) fn ticks_of(d: Option<Duration>) -> io::Result<u32> {
    let Some(d) = d else { return Ok(0) };
    let invalid = io::Error::from_raw(sys::E_INVAL);
    if d.is_zero() {
        return Err(invalid);
    }
    // In u64, not as_micros' u128, whose division is a helper to carry,
    // and bounded first rather than checked_mul, whose overflow
    // intrinsic detrytus ll does not take.
    let secs = d.as_secs();
    if secs > i32::MAX as u64 / 1_000_000 {
        return Err(invalid);
    }
    let micros = secs * 1_000_000 + d.subsec_nanos().div_ceil(1_000) as u64;
    if micros > i32::MAX as u64 {
        return Err(invalid);
    }
    Ok(micros as u32)
}

/// The limit `ticks` stands for: None for 0.
fn duration_of(ticks: u32) -> Option<Duration> {
    (ticks != 0).then(|| Duration::from_micros(ticks as u64))
}

impl Read for TcpStream {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.fd.read(buf)
    }
}

impl Write for TcpStream {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.fd.write(buf)
    }
}

impl Read for &TcpStream {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.fd.read(buf)
    }
}

impl Write for &TcpStream {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.fd.write(buf)
    }
}

/// Taking TCP connections on a port. Dropping it stops.
#[cfg_attr(test, derive(Debug))]
pub struct TcpListener {
    port: u16,
}

impl TcpListener {
    /// Listen on the port of `addr` (IP_LISTEN), in place of any port
    /// this process listened on, with the default limit
    /// (`bind_with_limit` with 0). Its address part is ignored: the
    /// machine has one.
    pub fn bind<A: ToSocketAddrs>(addr: A) -> io::Result<TcpListener> {
        TcpListener::bind_with_limit(addr, 0)
    }

    /// `bind`, with `limit` as the most connections the port may hold at
    /// once, accepted or not. ipd reserves that many entries for the
    /// port, so no other port can take them: 0 is the default, and
    /// `StorageFull` means the limits of all listeners would pass what
    /// ipd may reserve.
    pub fn bind_with_limit<A: ToSocketAddrs>(addr: A, limit: u32) -> io::Result<TcpListener> {
        let port = addr.to_socket_addr()?.port;
        if port == 0 {
            return Err(io::Error::from_raw(sys::E_INVAL));
        }
        IP.call(sys::IP_LISTEN, &[port as i32, limit as i32])?;
        Ok(TcpListener { port })
    }

    /// `bind_with_limit` in words: a limit no u32 holds is E_INVAL.
    pub fn bind_with_limit_w<A: ToSocketAddrs>(addr: A, limit: Word) -> io::Result<TcpListener> {
        let limit = limit.to_u32().ok_or(io::Error::from_raw_w(word::E_INVAL))?;
        TcpListener::bind_with_limit(addr, limit)
    }

    /// Wait for a connection (IP_ACCEPT): it and where it comes from.
    pub fn accept(&self) -> io::Result<(TcpStream, SocketAddrV4)> {
        let fd = IP.call(sys::IP_ACCEPT, &[])?;
        let peer = SocketAddrV4::new(Ipv4Addr(sys::more(0) as u32), sys::more(1) as u16);
        Ok((TcpStream::new(OwnedFd::from_raw(fd), peer), peer))
    }

    /// The connections as they come.
    pub fn incoming(&self) -> Incoming<'_> {
        Incoming { listener: self }
    }

    pub fn local_addr(&self) -> io::Result<SocketAddrV4> {
        Ok(SocketAddrV4::new(local_address()?, self.port))
    }
}

impl Drop for TcpListener {
    fn drop(&mut self) {
        let _ = IP.call(sys::IP_LISTEN, &[0, 0]);
    }
}

pub struct Incoming<'a> {
    listener: &'a TcpListener,
}

impl Iterator for Incoming<'_> {
    type Item = io::Result<TcpStream>;

    fn next(&mut self) -> Option<io::Result<TcpStream>> {
        Some(self.listener.accept().map(|(stream, _)| stream))
    }
}

/// The most data a datagram carries (include/layout.s).
pub const DATAGRAM_MAX: usize = sys::DATAGRAM_MAX as usize;
/// A datagram as the IP server takes it: the address and port first.
const HEADER: usize = 6;

/// A UDP port of this process's.
#[cfg_attr(test, derive(Debug))]
pub struct UdpSocket {
    port: u16,
    timeout: i32,
}

impl UdpSocket {
    /// Take the port of `addr` (IP_BIND), or a free one with port 0, in
    /// place of any UDP port this process had.
    pub fn bind<A: ToSocketAddrs>(addr: A) -> io::Result<UdpSocket> {
        let port = IP.call(sys::IP_BIND, &[addr.to_socket_addr()?.port as i32])?;
        Ok(UdpSocket {
            port: port as u16,
            timeout: 0,
        })
    }

    pub fn local_addr(&self) -> io::Result<SocketAddrV4> {
        Ok(SocketAddrV4::new(local_address()?, self.port))
    }

    /// Wait at most this many ticks in `recv_from` (TimedOut after), or
    /// for ever with None. std's takes a Duration; the machine counts
    /// time in ticks of its time CSR.
    pub fn set_read_timeout_ticks(&mut self, ticks: Option<u32>) -> io::Result<()> {
        self.timeout = match ticks {
            None => 0,
            Some(0) => return Err(io::Error::from_raw(sys::E_INVAL)),
            Some(t) => i32::try_from(t).map_err(|_| io::Error::from_raw(sys::E_INVAL))?,
        };
        Ok(())
    }

    /// `set_read_timeout_ticks` in words: past an i32 is E_INVAL, as there.
    pub fn set_read_timeout_ticks_w(&mut self, ticks: Option<Word>) -> io::Result<()> {
        let inval = || io::Error::from_raw_w(word::E_INVAL);
        let ticks = ticks.map(|t| t.to_u32().ok_or_else(inval)).transpose()?;
        self.set_read_timeout_ticks(ticks)
    }

    /// Send `buf` (at most DATAGRAM_MAX bytes) to `addr`: how many bytes.
    pub fn send_to<A: ToSocketAddrs>(&self, buf: &[u8], addr: A) -> io::Result<usize> {
        let to = addr.to_socket_addr()?;
        if buf.len() > DATAGRAM_MAX {
            return Err(io::Error::from_raw(sys::E_INVAL));
        }
        let mut out = [0u8; HEADER + DATAGRAM_MAX];
        out[..4].copy_from_slice(&to.ip.octets());
        out[4..6].copy_from_slice(&to.port.to_be_bytes());
        out[HEADER..HEADER + buf.len()].copy_from_slice(buf);
        IP.call(
            sys::IP_SEND,
            &[out.as_ptr() as i32, (HEADER + buf.len()) as i32],
        )?;
        Ok(buf.len())
    }

    /// The next datagram to this port, into `buf`: how many bytes, and
    /// where it came from. One longer than `buf` is cut short.
    pub fn recv_from(&self, buf: &mut [u8]) -> io::Result<(usize, SocketAddrV4)> {
        let mut got = [0u8; HEADER + DATAGRAM_MAX];
        let n = IP.call(
            sys::IP_RECEIVE,
            &[got.as_mut_ptr() as i32, got.len() as i32, self.timeout],
        )? as usize;
        if n < HEADER {
            return Err(io::Error::from_raw(sys::E_IO));
        }
        let from = SocketAddrV4::new(
            Ipv4Addr(u32::from_be_bytes([got[0], got[1], got[2], got[3]])),
            u16::from_be_bytes([got[4], got[5]]),
        );
        let len = (n - HEADER).min(buf.len());
        buf[..len].copy_from_slice(&got[HEADER..HEADER + len]);
        Ok((len, from))
    }
}

/// The interface's Ethernet address, from the network server
/// (NT_ADDRESS), as six octets.
pub fn mac_address() -> io::Result<[u8; 6]> {
    sys::NET.call(sys::NT_ADDRESS, &[])?;
    let (hi, lo) = (sys::more(0) as u32, sys::more(1) as u32);
    let [_, a, b, c] = hi.to_be_bytes();
    let [_, d, e, f] = lo.to_be_bytes();
    Ok([a, b, c, d, e, f])
}

/// The machine's own address (IP_ADDRESS).
pub fn local_address() -> io::Result<Ipv4Addr> {
    Ok(config()?.address)
}

/// How the IP server is set up: what `ifconfig` says and sets.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct IpConfig {
    /// The machine's address,
    pub address: Ipv4Addr,
    /// the length of its network's prefix, 0 to 32,
    pub prefix: u8,
    /// and where packets for other networks go, if anywhere.
    pub gateway: Option<Ipv4Addr>,
}

/// The IP server's address, prefix length and gateway (IP_ADDRESS).
pub fn config() -> io::Result<IpConfig> {
    IP.call(sys::IP_ADDRESS, &[])?;
    let gateway = Ipv4Addr(sys::more(2) as u32);
    Ok(IpConfig {
        address: Ipv4Addr(sys::more(0) as u32),
        prefix: sys::more(1) as u8,
        gateway: (!gateway.is_unspecified()).then_some(gateway),
    })
}

/// Give the IP server a new address, prefix length and gateway
/// (IP_CONFIG): InvalidInput for one it refuses.
pub fn set_config(config: IpConfig) -> io::Result<()> {
    let gateway = config.gateway.unwrap_or(Ipv4Addr::UNSPECIFIED);
    let args = [config.address.0, config.prefix as u32, gateway.0];
    IP.callu(sys::IP_CONFIG, &args).map(|_| ())
}

/// Send an ICMP echo request numbered `seq` to `to` and wait up to
/// `wait` ticks for its reply (IP_PING): the ticks it took. TimedOut
/// when none came, ResourceBusy while another ping is under way.
pub fn ping(to: Ipv4Addr, seq: u16, wait: u32) -> io::Result<u32> {
    IP.callu(sys::IP_PING, &[to.0, seq as u32, wait]).map(|t| t as u32)
}

/// `ping` in words: a number past 65,535 or a wait no u32 holds is
/// E_INVAL, rather than the one it would be cut to.
pub fn ping_w(to: Ipv4Addr, seq: Word, wait: Word) -> io::Result<Word> {
    let seq = seq.to_u32().and_then(|s| s.try_into().ok());
    match (seq, wait.to_u32()) {
        (Some(seq), Some(wait)) => ping(to, seq, wait).map(|t| Word::new(t.into())),
        _ => Err(io::Error::from_raw_w(word::E_INVAL)),
    }
}

// --- names ----------------------------------------------------------------------

const DNS_PORT: u16 = 53;
const DNS_WAIT: u32 = 200_000; // ticks to wait for each answer,
const DNS_TRIES: usize = 3; // and how many times to ask
const DNS_MAX: usize = 512; // octets DNS over UDP carries

const NO_SUCH_HOST: io::Error = io::Error::new(ErrorKind::NotFound, "no such host");
const NO_ANSWER: io::Error = io::Error::new(ErrorKind::TimedOut, "the name server did not answer");
const NO_SERVER: io::Error = io::Error::new(ErrorKind::HostUnreachable, "no name server");
const NOT_A_NAME: io::Error = io::Error::new(ErrorKind::InvalidInput, "not a host name");
const SERVER_FAILED: io::Error = io::Error::new(ErrorKind::Other, "the name server failed");

/// The address `host` gives: a.b.c.d as it stands, else the first
/// address of the name. Digits and dots alone that make no address are
/// no name either: no top-level domain is a number.
pub fn host_address(host: &str) -> io::Result<Ipv4Addr> {
    if let Ok(ip) = host.parse() {
        return Ok(ip);
    }
    if host.bytes().all(|c| c.is_ascii_digit() || c == b'.') {
        return Err(NOT_A_NAME);
    }
    Ok(lookup_host(host)?[0])
}

/// The name server resolvers ask (IP_NAMESERVER), None if there is none.
pub fn nameserver() -> io::Result<Option<Ipv4Addr>> {
    let pid = IP.pid()?;
    let r = sys::call(sys::SYS_CALL, &[pid, sys::IP_NAMESERVER, sys::NS_KEEP]);
    // An address of 2^31 or more comes back below 0 as an i32; only the
    // few numbers just below 0 are errors.
    if (sys::E_RESET..0).contains(&r) {
        return Err(io::Error::from_raw(r));
    }
    Ok((r != 0).then_some(Ipv4Addr(r as u32)))
}

/// Make `server` the name server resolvers ask, or have none
/// (IP_NAMESERVER).
pub fn set_nameserver(server: Option<Ipv4Addr>) -> io::Result<()> {
    let pid = IP.pid()?;
    let to = server.unwrap_or(Ipv4Addr::UNSPECIFIED).0;
    let r = sys::callu(sys::SYS_CALL, &[pid as u32, sys::IP_NAMESERVER as u32, to]);
    // What comes back is the old address, which may look negative.
    if (sys::E_RESET..0).contains(&r) {
        return Err(io::Error::from_raw(r));
    }
    Ok(())
}

/// The IPv4 addresses of `name`, from the IP server's name server: at
/// least one. NotFound if it has none.
pub fn lookup_host(name: &str) -> io::Result<Vec<Ipv4Addr>> {
    let server = nameserver()?.ok_or(NO_SERVER)?;
    lookup_host_at(name, server)
}

/// The same, asking the name server at `server`.
pub fn lookup_host_at(name: &str, server: Ipv4Addr) -> io::Result<Vec<Ipv4Addr>> {
    let mut socket = UdpSocket::bind((Ipv4Addr::UNSPECIFIED, 0))?;
    let query = dns_query(name, socket.port)?;
    socket.set_read_timeout_ticks(Some(DNS_WAIT))?;
    let mut got = [0u8; DNS_MAX];
    for _ in 0..DNS_TRIES {
        match socket.send_to(&query, (server, DNS_PORT)) {
            // No ARP answer for the server: it is not there to answer.
            Err(e) if e.kind() == ErrorKind::TimedOut => return Err(NO_ANSWER),
            Err(e) => return Err(e),
            Ok(_) => {}
        }
        loop {
            match socket.recv_from(&mut got) {
                Ok((n, from)) if from == SocketAddrV4::new(server, DNS_PORT) => {
                    if let Some(answer) = dns_answer(&query, &got[..n]) {
                        return answer;
                    }
                }
                Ok(_) => {}
                Err(e) if e.kind() == ErrorKind::TimedOut => break,
                Err(e) => return Err(e),
            }
        }
    }
    Err(NO_ANSWER)
}

/// A query for `name`'s A records, recursion desired, numbered `id`.
fn dns_query(name: &str, id: u16) -> io::Result<Vec<u8>> {
    let name = name.strip_suffix('.').unwrap_or(name);
    if name.is_empty() || name.len() > 253 {
        return Err(NOT_A_NAME);
    }
    let mut q = Vec::with_capacity(18 + name.len());
    q.extend_from_slice(&id.to_be_bytes());
    q.extend_from_slice(&[1, 0, 0, 1, 0, 0, 0, 0, 0, 0]); // one question
    for label in name.split('.') {
        if label.is_empty() || label.len() > 63 {
            return Err(NOT_A_NAME);
        }
        q.push(label.len() as u8);
        q.extend_from_slice(label.as_bytes());
    }
    q.extend_from_slice(&[0, 0, 1, 0, 1]); // the root, type A, class IN
    Ok(q)
}

/// What the message `m` says to `query`: None if it answers something
/// else.
fn dns_answer(query: &[u8], m: &[u8]) -> Option<io::Result<Vec<Ipv4Addr>>> {
    let octets = |i: usize| u16::from_be_bytes([m[i], m[i + 1]]) as usize;
    if m.len() < 12 || m[..2] != query[..2] || m[2] < 128 {
        return None;
    }
    Some((|| {
        match m[3] % 16 {
            0 => {}
            3 => return Err(NO_SUCH_HOST),
            _ => return Err(SERVER_FAILED),
        }
        // Where the name at i ends: labels up to an empty one, or up to a
        // pointer to the rest of it elsewhere.
        let skip = |mut i: usize| -> io::Result<usize> {
            while i < m.len() {
                match m[i] {
                    0 => return Ok(i + 1),
                    192.. => return Ok(i + 2),
                    64.. => break,
                    len => i += 1 + len as usize,
                }
            }
            Err(SERVER_FAILED)
        };
        let mut i = 12;
        for _ in 0..octets(4) {
            i = skip(i)? + 4; // its type and class
        }
        let mut found = Vec::new();
        for _ in 0..octets(6) {
            i = skip(i)?;
            if i + 10 > m.len() {
                return Err(SERVER_FAILED);
            }
            let (kind, class, len) = (octets(i), octets(i + 2), octets(i + 8));
            i += 10;
            if i + len > m.len() {
                return Err(SERVER_FAILED);
            }
            if kind == 1 && class == 1 && len == 4 {
                found.push(Ipv4Addr(u32::from_be_bytes([
                    m[i],
                    m[i + 1],
                    m[i + 2],
                    m[i + 3],
                ])));
            }
            i += len;
        }
        if found.is_empty() {
            Err(NO_SUCH_HOST)
        } else {
            Ok(found)
        }
    })())
}

#[cfg(test)]
mod tests {
    use super::*;
    use core::time::Duration;

    fn kind(d: Duration) -> ErrorKind {
        ticks_of(Some(d)).unwrap_err().kind()
    }

    #[test]
    fn none_is_no_limit() {
        assert_eq!(ticks_of(None).unwrap(), 0);
    }

    #[test]
    fn rounds_up_to_whole_ticks() {
        assert_eq!(ticks_of(Some(Duration::from_nanos(1))).unwrap(), 1);
        assert_eq!(ticks_of(Some(Duration::from_micros(1500))).unwrap(), 1500);
        assert_eq!(ticks_of(Some(Duration::from_secs(10))).unwrap(), 10_000_000);
    }

    #[test]
    fn zero_and_too_long_are_invalid() {
        assert_eq!(kind(Duration::ZERO), ErrorKind::InvalidInput);
        let over = Duration::from_micros(i32::MAX as u64 + 1);
        assert_eq!(kind(over), ErrorKind::InvalidInput);
        let most = Duration::from_micros(i32::MAX as u64);
        assert_eq!(ticks_of(Some(most)).unwrap(), i32::MAX as u32);
        // Rounded up past the most.
        assert_eq!(kind(most + Duration::from_nanos(1)), ErrorKind::InvalidInput);
        assert_eq!(kind(Duration::MAX), ErrorKind::InvalidInput);
    }
}
