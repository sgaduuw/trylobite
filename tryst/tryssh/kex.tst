// The key exchange that starts a connection (RFC 4253, 7 and 8). One
// suite, OpenSSH's default and the smallest modern one:
//
// - `curve25519-sha256` (RFC 8731): X25519, then SHA-256 of everything the
//   two sides said, the exchange hash, which the server signs with its host
//   key, `ssh-ed25519` (RFC 8709);
// - the cipher `chacha20-poly1305@openssh.com` (cipher.tst), which needs no
//   separate MAC, and no compression;
// - OpenSSH's strict key exchange (`kex-strict-*-v00@openssh.com`), which
//   closes the Terrapin attack by restarting the sequence numbers at NEWKEYS
//   and refusing any other message during the exchange.

use cipher::Cipher;
use crypto;
use fault::Fault;
use keys;
use keys::Key;
use msg::DEBUG;
use msg::DISCONNECT;
use msg::IGNORE;
use msg::KEXINIT;
use msg::KEX_ECDH_INIT;
use msg::KEX_ECDH_REPLY;
use msg::NEWKEYS;
use transport::Receiver;
use transport::Sender;
use trystd::io;
use trystd::random;
use wire::Message;
use wire::Reader;
use wire::has_name;

// A connection after its key exchange: both halves, and the session id
// (the exchange hash), which user authentication signs.
pub struct Session { pub tx: Sender, pub rx: Receiver, pub id: [Tryte; 32] }

// Open a connection as its client: the session, and the public host key the
// server proved it holds, for the caller to check against known_hosts.
pub fn client(fd: Word) -> Result[(Session, [Tryte; 32]), Fault] {
    let mut x = Exchange::start(fd, true)?;
    let mut m = Message::of(KEX_ECDH_INIT);
    m.string(x.public[..]);
    x.tx.send(m.octets[..])?;
    x.expect(KEX_ECDH_REPLY)?;
    let reply = Vec::of(x.rx.message());
    let mut r = Reader::new(reply[..], 1);
    let blob = r.string()?;
    let mut theirs: [Tryte; 32] = [0; 32];
    r.fixed(inout theirs[..])?;
    let signature = r.string()?;
    let mut k = x.agree(theirs)?;
    let hash = x.hash(blob.of(reply[..]), x.public, theirs, k.octets[..]);
    let host = keys::parse_public_blob(blob.of(reply[..]))
        .ok_or(Fault::because("not an ssh-ed25519 key"))?;
    if !keys::verify(host, hash[..], signature.of(reply[..])) {
        return Err(Fault::because("host key signature does not verify"));
    }
    x.protect(k.octets[..], hash)?;
    crypto::wipe(inout k.octets[..]);
    Ok((Session { tx: x.tx, rx: x.rx, id: hash }, host))
}

// Take a connection as its server, proving we hold `key`.
pub fn server(fd: Word, key: Key) -> Result[Session, Fault] {
    let mut x = Exchange::start(fd, false)?;
    x.expect(KEX_ECDH_INIT)?;
    let mut theirs: [Tryte; 32] = [0; 32];
    first_string(x.rx.message(), inout theirs[..])?;
    let mut k = x.agree(theirs)?;
    let blob = keys::public_blob(key.public());
    let hash = x.hash(blob[..], theirs, x.public, k.octets[..]);
    let mut m = Message::of(KEX_ECDH_REPLY);
    m.string(blob[..]);
    m.string(x.public[..]);
    m.string(key.sign(hash[..])[..]);
    x.tx.send(m.octets[..])?;
    x.protect(k.octets[..], hash)?;
    crypto::wipe(inout k.octets[..]);
    Ok(Session { tx: x.tx, rx: x.rx, id: hash })
}

fn first_string(message: [Tryte], inout into: [Tryte]) -> Result[(), Fault] {
    let mut r = Reader::new(message, 1);
    r.fixed(inout into)
}

// One under way.
struct Exchange {
    tx: Sender,
    rx: Receiver,
    client: bool,
    // Both sides' version line and KEXINIT, the client's first.
    said: Message,
    strict: bool,
    secret: [Tryte; 32],
    public: [Tryte; 32],
}

impl Exchange {
    // Say who we are and what we do, and hear the same of the peer.
    fn start(fd: Word, client: bool) -> Result[Exchange, Fault] {
        let version = "SSH-2.0-trylobite_0.1";
        let mut line = Vec::of(version);
        line.append([13 as Tryte, '\n'][..]);
        io::write_all(fd, line[..]).map_err(fn(e) Fault::Call(e))?;
        let mut tx = Sender::new(fd);
        let mut rx = Receiver::new(fd);
        let their_version = rx.version()?;
        let ours = kexinit(client);
        tx.send(ours[..])?;
        if rx.packet()? != KEXINIT {
            return Err(Fault::because("peer did not start with KEXINIT"));
        }
        let strict = compare(rx.message(), client)?;
        let mut said = Message::new();
        if client {
            said.string(version);
            said.string(their_version[..]);
            said.string(ours[..]);
            said.string(rx.message());
        } else {
            said.string(their_version[..]);
            said.string(version);
            said.string(rx.message());
            said.string(ours[..]);
        }
        let mut secret: [Tryte; 32] = [0; 32];
        random::fill(inout secret[..]);
        Ok(Exchange {
            tx: tx,
            rx: rx,
            client: client,
            said: said,
            strict: strict,
            secret: secret,
            public: crypto::x25519_public(secret),
        })
    }

    // Wait for the message `kind`, the only one there may be if the exchange
    // is strict.
    fn expect(inout self, kind: Tryte) -> Result[(), Fault] {
        loop {
            let got = self.rx.packet()?;
            if got == kind {
                return Ok(());
            }
            if got == DISCONNECT {
                return Err(Fault::because("disconnected by peer during key exchange"));
            }
            if self.strict || got != IGNORE && got != DEBUG {
                return Err(Fault::because("unexpected message during key exchange"));
            }
        }
    }

    // The secret that our secret and the peer's public value make, as an
    // mpint. Ours is not needed again.
    fn agree(inout self, theirs: [Tryte; 32]) -> Result[Message, Fault] {
        let mut shared = crypto::x25519(self.secret, theirs);
        crypto::wipe(inout self.secret[..]);
        if shared[..].all(fn(t) t as Word == 0) {
            return Err(Fault::because("peer's key exchange value is of low order"));
        }
        let mut k = Message::new();
        k.mpint(shared[..]);
        crypto::wipe(inout shared[..]);
        Ok(k)
    }

    // The exchange hash: of what was said, the host key's blob, the client's
    // and the server's public value and the secret they made.
    fn hash(self, blob: [Tryte], client: [Tryte; 32], server: [Tryte; 32], k: [Tryte]) -> [Tryte; 32] {
        let mut m = Message::new();
        m.raw(self.said.octets[..]);
        m.string(blob);
        m.string(client[..]);
        m.string(server[..]);
        m.raw(k);
        let hash = crypto::sha256(m.octets[..]);
        crypto::wipe(inout m.octets[..]);
        hash
    }

    // Change to the new keys, each side once it has said so.
    fn protect(inout self, k: [Tryte], hash: [Tryte; 32]) -> Result[(), Fault] {
        self.tx.send([NEWKEYS][..])?;
        self.tx.protect(derive(k, hash, if self.client { 'C' } else { 'D' }), self.strict);
        self.expect(NEWKEYS)?;
        self.rx.protect(derive(k, hash, if self.client { 'D' } else { 'C' }), self.strict);
        Ok(())
    }
}

// Our KEXINIT: a cookie, the names of what we do, that no guess of the next
// message follows, and a zero.
fn kexinit(client: bool) -> Vec[Tryte] {
    let mut cookie: [Tryte; 16] = [0; 16];
    random::fill(inout cookie[..]);
    let mut m = Message::of(KEXINIT);
    m.raw(cookie[..]);
    m.string(
        if client {
            "curve25519-sha256,curve25519-sha256@libssh.org,kex-strict-c-v00@openssh.com"
        } else {
            "curve25519-sha256,curve25519-sha256@libssh.org,kex-strict-s-v00@openssh.com"
        },
    );
    m.string("ssh-ed25519");
    for _ in 0..2 {
        m.string("chacha20-poly1305@openssh.com");
    }
    // Never used, since the cipher authenticates, but a list has to name one.
    for _ in 0..2 {
        m.string("hmac-sha2-256");
    }
    for _ in 0..2 {
        m.string("none");
    }
    m.string("");
    m.string("");
    m.flag(false);
    m.u32(0);
    m.octets
}

// Check that the peer's KEXINIT agrees with ours: whether it does strict
// key exchange.
fn compare(theirs: [Tryte], client: bool) -> Result[bool, Fault] {
    if theirs.len() < 17 {
        return Err(Fault::malformed());
    }
    // After the type and the cookie.
    let mut r = Reader::new(theirs, 17);
    let kex = r.string()?.of(theirs);
    let host = r.string()?.of(theirs);
    let there = r.string()?.of(theirs);
    let back = r.string()?.of(theirs);
    let _mac_there = r.string()?;
    let _mac_back = r.string()?;
    let packed_there = r.string()?.of(theirs);
    let packed_back = r.string()?.of(theirs);
    if !has_name(kex, "curve25519-sha256") && !has_name(kex, "curve25519-sha256@libssh.org") {
        return Err(Fault::because("no common key exchange (we do curve25519-sha256)"));
    }
    if !has_name(host, "ssh-ed25519") {
        return Err(Fault::because("no common host key type (we do ssh-ed25519)"));
    }
    let cipher = "chacha20-poly1305@openssh.com";
    if !has_name(there, cipher) || !has_name(back, cipher) {
        return Err(Fault::because("no common cipher (we do chacha20-poly1305@openssh.com)"));
    }
    if !has_name(packed_there, "none") || !has_name(packed_back, "none") {
        return Err(Fault::because("no common compression (we do none)"));
    }
    Ok(has_name(kex, if client { "kex-strict-s-v00@openssh.com" } else { "kex-strict-c-v00@openssh.com" }))
}

// The cipher of one direction (RFC 4253, 7.2): its key's first 32 octets are
// HASH(K || H || letter || session id), H being the session id too in a first
// exchange, and the others the hash of K, H and those.
fn derive(k: [Tryte], hash: [Tryte; 32], letter: Tryte) -> Cipher {
    let mut m = Message::new();
    m.raw(k);
    m.raw(hash[..]);
    let n = m.octets.len();
    m.octet(letter);
    m.raw(hash[..]);
    let mut first = crypto::sha256(m.octets[..]);
    m.octets.truncate(n);
    m.raw(first[..]);
    let mut second = crypto::sha256(m.octets[..]);
    crypto::wipe(inout m.octets[..]);
    let mut key: [Tryte; 64] = [0; 64];
    for i in 0..32 {
        key[i] = first[i];
        key[32 + i] = second[i];
    }
    let cipher = Cipher::new(key);
    crypto::wipe(inout first[..]);
    crypto::wipe(inout second[..]);
    crypto::wipe(inout key[..]);
    cipher
}
