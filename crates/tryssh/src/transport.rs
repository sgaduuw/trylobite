//! SSH's transport layer (RFC 4253): the version lines, binary packets,
//! the key exchange and the cipher that protects every packet after it.
//!
//! One suite, OpenSSH's default and the smallest modern one:
//!
//! - key exchange `curve25519-sha256` (RFC 8731): X25519, then SHA-256
//!   of everything the two sides said, the exchange hash, which the
//!   server signs with its host key, `ssh-ed25519` (RFC 8709);
//! - cipher `chacha20-poly1305@openssh.com` (OpenSSH's
//!   PROTOCOL.chacha20poly1305), which needs no separate MAC;
//! - no compression; and OpenSSH's strict key exchange
//!   (`kex-strict-*-v00@openssh.com`), which closes the Terrapin attack
//!   by restarting the sequence numbers at each NEWKEYS and refusing any
//!   other message during the first exchange.
//!
//! A peer that asks to exchange keys again (OpenSSH does after a
//! gigabyte) is told goodbye: rekeying is not done yet.

use alloc::sync::Arc;
use alloc::vec::Vec;
use trycrypto::chacha20::ChaCha20Legacy;
use trycrypto::chacha20::cipher::{KeyIvInit, StreamCipher, StreamCipherSeek};
use trycrypto::ed25519_dalek::{SigningKey, VerifyingKey};
use trycrypto::poly1305::Poly1305;
use trycrypto::poly1305::universal_hash::KeyInit;
use trycrypto::sha2::{Digest, Sha256};
use trycrypto::subtle::ConstantTimeEq;
use trycrypto::x25519_dalek::{X25519_BASEPOINT_BYTES, x25519};
use trystd::io::{self, Read, Write};
use trynum::B32;
use trystd::net::TcpStream;

use crate::keys;
use crate::msg::*;
use crate::wire::{MALFORMED, Reader, Writer, has_name};

/// Our version line, without its CR LF.
pub const VERSION: &[u8] = b"SSH-2.0-trylobite_0.1";

const KEX: &[u8] = b"curve25519-sha256";
const KEX_OLD: &[u8] = b"curve25519-sha256@libssh.org";
const STRICT_C: &[u8] = b"kex-strict-c-v00@openssh.com";
const STRICT_S: &[u8] = b"kex-strict-s-v00@openssh.com";
const CIPHER: &[u8] = b"chacha20-poly1305@openssh.com";
// Never used, since the cipher authenticates, but a list must name one.
const MACS: &[u8] = b"hmac-sha2-256";
const NONE: &[u8] = b"none";

/// The longest packet taken: RFC 4253 asks for 35,000 bytes at least.
const MAX_PACKET: usize = 65_536;
const TAG: usize = 16;

/// A protocol failure, said in words.
pub fn error(why: &'static str) -> io::Error {
    io::Error::new(io::ErrorKind::InvalidData, why)
}

/// One direction's chacha20-poly1305@openssh.com: its 64 bytes of key,
/// the first 32 for the payload and the authenticator's key, the second
/// for the length.
struct Cipher {
    main: [u8; 32],
    header: [u8; 32],
}

impl Cipher {
    fn new(key: &[u8; 64]) -> Cipher {
        let mut c = Cipher { main: [0; 32], header: [0; 32] };
        c.main.copy_from_slice(&key[..32]);
        c.header.copy_from_slice(&key[32..]);
        c
    }

    /// ChaCha20 with the main key for packet `seq`, and the Poly1305 key
    /// its first block makes; the stream is left at block 1.
    fn main_stream(&self, seq: B32) -> (ChaCha20Legacy, [u8; 32]) {
        let mut c = ChaCha20Legacy::new(&self.main.into(), &nonce(seq).into());
        let mut poly_key = [0u8; 32];
        c.apply_keystream(&mut poly_key);
        c.seek(64usize);
        (c, poly_key)
    }

    fn length(&self, seq: B32, bytes: &mut [u8]) {
        ChaCha20Legacy::new(&self.header.into(), &nonce(seq).into()).apply_keystream(bytes);
    }
}

/// The nonce for packet `seq`: its number as a big-endian uint64.
fn nonce(seq: B32) -> [u8; 8] {
    let mut n = [0u8; 8];
    n[4..].copy_from_slice(&seq.to_be_bytes());
    n
}

impl Drop for Cipher {
    fn drop(&mut self) {
        self.main.fill(0);
        self.header.fill(0);
    }
}

/// Our half of the connection: packets out.
pub struct Sender {
    stream: Arc<TcpStream>,
    seq: B32,
    cipher: Option<Cipher>,
}

impl Sender {
    /// Send one message.
    pub fn send(&mut self, payload: &[u8]) -> io::Result<()> {
        // The padding makes the encrypted part (all of it before keys)
        // a whole number of 8-byte blocks, with 4 bytes at least.
        let covered = payload.len() + if self.cipher.is_some() { 1 } else { 5 };
        let mut pad = 8 - covered % 8;
        if pad < 4 {
            pad += 8;
        }
        let length = 1 + payload.len() + pad;
        let mut packet = Vec::with_capacity(4 + length + TAG);
        packet.extend_from_slice(&crate::wire::b32(length).to_be_bytes());
        packet.push(pad as u8);
        packet.extend_from_slice(payload);
        let mut padding = [0u8; 16];
        trystd::random::fill(&mut padding[..pad]);
        packet.extend_from_slice(&padding[..pad]);
        if let Some(c) = &self.cipher {
            c.length(self.seq, &mut packet[..4]);
            let (mut stream, poly_key) = c.main_stream(self.seq);
            stream.apply_keystream(&mut packet[4..]);
            let tag = Poly1305::new(&poly_key.into()).compute_unpadded(&packet);
            packet.extend_from_slice(&tag);
        }
        self.seq = self.seq.wrapping_add(B32::from_u32(1));
        (&*self.stream).write_all(&packet)
    }
}

/// The peer's half: packets in.
pub struct Receiver {
    stream: Arc<TcpStream>,
    seq: B32,
    cipher: Option<Cipher>,
    buf: Vec<u8>,
    at: usize,
}

impl Receiver {
    /// Have `n` bytes unread in the buffer.
    fn fill(&mut self, n: usize) -> io::Result<()> {
        if self.at > 0 && self.at == self.buf.len() {
            self.buf.clear();
            self.at = 0;
        }
        let mut chunk = [0u8; 2048];
        while self.buf.len() - self.at < n {
            let got = (&*self.stream).read(&mut chunk)?;
            if got == 0 {
                return Err(io::Error::new(io::ErrorKind::UnexpectedEof, "connection closed"));
            }
            self.buf.extend_from_slice(&chunk[..got]);
        }
        Ok(())
    }

    fn take(&mut self, n: usize) -> io::Result<Vec<u8>> {
        self.fill(n)?;
        let out = self.buf[self.at..self.at + n].to_vec();
        self.at += n;
        Ok(out)
    }

    /// The peer's version line, without CR LF; lines before it that do
    /// not start "SSH-" are passed over, as RFC 4253 allows a server.
    fn version(&mut self) -> io::Result<Vec<u8>> {
        for _ in 0..64 {
            let mut line = Vec::new();
            loop {
                let b = self.take(1)?[0];
                if b == b'\n' {
                    break;
                }
                if line.len() < 255 {
                    line.push(b);
                }
            }
            if line.last() == Some(&b'\r') {
                line.pop();
            }
            if line.starts_with(b"SSH-") {
                if !line.starts_with(b"SSH-2.0-") && !line.starts_with(b"SSH-1.99-") {
                    return Err(error("peer does not speak SSH 2"));
                }
                return Ok(line);
            }
        }
        Err(error("no SSH version line"))
    }

    /// The next packet's payload, whatever it is.
    pub fn packet(&mut self) -> io::Result<Vec<u8>> {
        let mut head = self.take(4)?;
        let enc = head.clone();
        if let Some(c) = &self.cipher {
            c.length(self.seq, &mut head);
        }
        let length = B32::from_be_bytes([head[0], head[1], head[2], head[3]]).to_usize();
        if !(5..=MAX_PACKET).contains(&length) {
            return Err(error("bad packet length"));
        }
        let mut body = self.take(length + if self.cipher.is_some() { TAG } else { 0 })?;
        if let Some(c) = &self.cipher {
            let (mut stream, poly_key) = c.main_stream(self.seq);
            let tag = body.split_off(length);
            let mut signed = enc;
            signed.extend_from_slice(&body);
            let want = Poly1305::new(&poly_key.into()).compute_unpadded(&signed);
            if !bool::from(want[..].ct_eq(&tag[..])) {
                return Err(error("packet authentication failed"));
            }
            stream.apply_keystream(&mut body);
        }
        self.seq = self.seq.wrapping_add(B32::from_u32(1));
        let pad = body[0] as usize;
        if pad + 1 > body.len() {
            return Err(MALFORMED);
        }
        Ok(body[1..body.len() - pad].to_vec())
    }

    /// The sequence number of the packet `packet` (or `next`) gave last,
    /// as RFC 4253 11.4's SSH_MSG_UNIMPLEMENTED names it: counted from
    /// the last NEWKEYS, which restarts the numbers.
    pub fn last_seq(&self) -> B32 {
        self.seq.wrapping_sub(B32::from_u32(1))
    }

    /// The next message that matters: IGNORE, DEBUG and UNIMPLEMENTED
    /// are dropped, DISCONNECT is an error, and another KEXINIT (a
    /// rekey) too.
    pub fn next(&mut self) -> io::Result<Vec<u8>> {
        loop {
            let p = self.packet()?;
            match p.first().copied() {
                None => return Err(MALFORMED),
                Some(IGNORE | DEBUG | UNIMPLEMENTED) => {}
                Some(DISCONNECT) => return Err(error("disconnected by peer")),
                Some(KEXINIT) => return Err(error("peer wants to exchange keys again (not supported)")),
                Some(_) => return Ok(p),
            }
        }
    }
}

/// A connection after its key exchange: both halves, and the session id
/// (the first exchange hash), which user authentication signs.
pub struct Session {
    pub tx: Sender,
    pub rx: Receiver,
    pub id: [u8; 32],
}

/// Which end we are.
#[derive(Clone, Copy, PartialEq)]
enum Role {
    Client,
    Server,
}

fn kexinit(role: Role) -> Vec<u8> {
    let mut w = Writer::msg(KEXINIT);
    w.raw(&trystd::random::array::<16>());
    let mut kex = Vec::new();
    for name in [KEX, KEX_OLD, if role == Role::Client { STRICT_C } else { STRICT_S }] {
        if !kex.is_empty() {
            kex.push(b',');
        }
        kex.extend_from_slice(name);
    }
    w.string(&kex).string(keys::ED25519);
    w.string(CIPHER).string(CIPHER).string(MACS).string(MACS).string(NONE).string(NONE);
    w.string(b"").string(b"").bool(false).u32(B32::default());
    w.0
}

/// Check the peer's KEXINIT agrees with ours: whether it does strict
/// key exchange.
fn agree(theirs: &[u8], role: Role) -> io::Result<bool> {
    // After the message type, 16 bytes of cookie.
    let mut r = Reader::new(theirs.get(17..).ok_or(MALFORMED)?);
    let kex = r.string()?;
    let host = r.string()?;
    let (c2s, s2c) = (r.string()?, r.string()?);
    let (_mac1, _mac2) = (r.string()?, r.string()?);
    let (comp1, comp2) = (r.string()?, r.string()?);
    if !has_name(kex, KEX) && !has_name(kex, KEX_OLD) {
        return Err(error("no common key exchange (we do curve25519-sha256)"));
    }
    if !has_name(host, keys::ED25519) {
        return Err(error("no common host key type (we do ssh-ed25519)"));
    }
    if !has_name(c2s, CIPHER) || !has_name(s2c, CIPHER) {
        return Err(error("no common cipher (we do chacha20-poly1305@openssh.com)"));
    }
    if !has_name(comp1, NONE) || !has_name(comp2, NONE) {
        return Err(error("no common compression (we do none)"));
    }
    Ok(has_name(kex, if role == Role::Client { STRICT_S } else { STRICT_C }))
}

/// HASH(K || H || letter || session id), and the hash of that with K and
/// H for the second 32 bytes: 64 bytes of key (RFC 4253, 7.2).
fn derive(k: &[u8], h: &[u8; 32], letter: u8, id: &[u8; 32]) -> [u8; 64] {
    let mut out = [0u8; 64];
    let first = Sha256::new().chain_update(k).chain_update(h).chain_update([letter]).chain_update(id).finalize();
    out[..32].copy_from_slice(&first);
    let second = Sha256::new().chain_update(k).chain_update(h).chain_update(&out[..32]).finalize();
    out[32..].copy_from_slice(&second);
    out
}

/// The exchange's first message during strict key exchange: only the
/// one expected.
fn expect(rx: &mut Receiver, kind: u8, strict: bool) -> io::Result<Vec<u8>> {
    loop {
        let p = rx.packet()?;
        match p.first().copied() {
            Some(k) if k == kind => return Ok(p),
            Some(IGNORE | DEBUG) if !strict => {}
            Some(DISCONNECT) => return Err(error("disconnected by peer during key exchange")),
            _ => return Err(error("unexpected message during key exchange")),
        }
    }
}

fn handshake(stream: Arc<TcpStream>, role: Role, host_key: Option<&SigningKey>) -> io::Result<(Session, Vec<u8>)> {
    let mut line = VERSION.to_vec();
    line.extend_from_slice(b"\r\n");
    (&*stream).write_all(&line)?;
    let mut tx = Sender { stream: stream.clone(), seq: B32::default(), cipher: None };
    let mut rx = Receiver { stream, seq: B32::default(), cipher: None, buf: Vec::new(), at: 0 };
    let theirs_version = rx.version()?;
    let ours = kexinit(role);
    tx.send(&ours)?;
    let theirs = rx.packet()?;
    if theirs.first() != Some(&KEXINIT) {
        return Err(error("peer did not start with KEXINIT"));
    }
    let strict = agree(&theirs, role)?;
    let mut secret = trycrypto::secret();
    let public = x25519(secret, X25519_BASEPOINT_BYTES);
    let (k_s, q_c, q_s, peer_q, sig);
    if role == Role::Client {
        let mut w = Writer::msg(KEX_ECDH_INIT);
        w.string(&public);
        tx.send(&w.0)?;
        let reply = expect(&mut rx, KEX_ECDH_REPLY, strict)?;
        let mut r = Reader::new(&reply[1..]);
        k_s = r.string()?.to_vec();
        peer_q = r.fixed::<32>()?;
        sig = r.string()?.to_vec();
        (q_c, q_s) = (public, peer_q);
    } else {
        let init = expect(&mut rx, KEX_ECDH_INIT, strict)?;
        peer_q = Reader::new(&init[1..]).fixed::<32>()?;
        k_s = keys::public_blob(&host_key.ok_or(MALFORMED)?.verifying_key());
        sig = Vec::new();
        (q_c, q_s) = (peer_q, public);
    }
    let shared = x25519(secret, peer_q);
    secret.fill(0);
    if shared.iter().all(|&b| b == 0) {
        return Err(error("peer's key exchange value is of low order"));
    }
    let mut k = Writer::new();
    k.mpint(&shared);
    let (v_c, v_s, i_c, i_s) = match role {
        Role::Client => (VERSION, &theirs_version[..], &ours[..], &theirs[..]),
        Role::Server => (&theirs_version[..], VERSION, &theirs[..], &ours[..]),
    };
    let mut hashed = Writer::new();
    hashed.string(v_c).string(v_s).string(i_c).string(i_s).string(&k_s).string(&q_c).string(&q_s);
    hashed.raw(&k.0);
    let h: [u8; 32] = Sha256::digest(&hashed.0).into();
    if role == Role::Client {
        let host = keys::parse_public_blob(&k_s)?;
        if !keys::verify(&host, &h, &sig) {
            return Err(error("host key signature does not verify"));
        }
    } else {
        let mut w = Writer::msg(KEX_ECDH_REPLY);
        w.string(&k_s).string(&q_s).string(&keys::sign(host_key.ok_or(MALFORMED)?, &h));
        tx.send(&w.0)?;
    }
    tx.send(&[NEWKEYS])?;
    let (out_letter, in_letter) = if role == Role::Client { (b'C', b'D') } else { (b'D', b'C') };
    let mut key = derive(&k.0, &h, out_letter, &h);
    tx.cipher = Some(Cipher::new(&key));
    if strict {
        tx.seq = B32::default();
    }
    expect(&mut rx, NEWKEYS, strict)?;
    key = derive(&k.0, &h, in_letter, &h);
    rx.cipher = Some(Cipher::new(&key));
    key.fill(0);
    k.0.fill(0);
    if strict {
        rx.seq = B32::default();
    }
    Ok((Session { tx, rx, id: h }, k_s))
}

/// Open a connection as its client: the session, and the host key the
/// server proved it holds, for the caller to check against known_hosts.
pub fn client(stream: Arc<TcpStream>) -> io::Result<(Session, VerifyingKey)> {
    let (session, blob) = handshake(stream, Role::Client, None)?;
    let host = keys::parse_public_blob(&blob)?;
    Ok((session, host))
}

/// Take a connection as its server, proving we hold `host_key`.
pub fn server(stream: Arc<TcpStream>, host_key: &SigningKey) -> io::Result<Session> {
    Ok(handshake(stream, Role::Server, Some(host_key))?.0)
}

/// Say goodbye with a reason (RFC 4253, 11.1), as well as we can.
pub fn disconnect(tx: &mut Sender, code: B32, why: &str) {
    let mut w = Writer::msg(DISCONNECT);
    w.u32(code).string(why.as_bytes()).string(b"");
    let _ = tx.send(&w.0);
}
