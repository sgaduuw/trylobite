// OpenSSH's own private key file, `openssh-key-v1`, unencrypted (OpenSSH's
// PROTOCOL.key), as `ssh-keygen -t ed25519 -N ''` writes it.

use crypto;
use fault::Fault;
use keys;
use keys::Key;
use trystd::random;
use wire::Message;
use wire::Reader;

// How long the lines of the Base64 are.
const LINE: Word = 70;

// The key a file's `text` holds and its comment.
pub fn read(text: [Tryte]) -> Result[(Key, Vec[Tryte]), Fault] {
    let begin = "-----BEGIN OPENSSH PRIVATE KEY-----";
    let start = find(text, begin).ok_or(bad())? + begin.len();
    let n = find(text[start..], "-----END OPENSSH PRIVATE KEY-----").ok_or(bad())?;
    // One tryte of a file that is no octet makes it no Base64.
    let mut body = Vec::of(text[start..start + n]);
    body.retain(fn(t) t != ' ' && t != '\n' && t as Word != 13 && t != '\t');
    if body[..].any(fn(t) t < 0 || t > 127) {
        return Err(Fault::malformed());
    }
    let mut data = crypto::unbase64(body[..]);
    crypto::wipe(inout body[..]);
    let got = parse(data[..]);
    crypto::wipe(inout data[..]);
    got
}

fn parse(data: [Tryte]) -> Result[(Key, Vec[Tryte]), Fault] {
    let magic = "openssh-key-v1\0";
    if data.len() == 0 {
        return Err(Fault::malformed());
    }
    if data.len() < magic.len() || !data[..magic.len()].same(magic) {
        return Err(bad());
    }
    let mut r = Reader::new(data, magic.len());
    let cipher = r.is_string("none")?;
    let kdf = r.is_string("none")?;
    let _options = r.string()?;
    if !cipher || !kdf {
        return Err(Fault::because("key is encrypted with a passphrase (not supported)"));
    }
    if r.u32()? != 1 {
        return Err(bad());
    }
    let public = keys::parse_public_blob(r.string()?.of(data)).ok_or(bad())?;
    let secret = r.string()?;
    let mut p = Reader::new(data[..secret.end], secret.start);
    // The same number twice, for one encrypted to show the right passphrase.
    if p.u32()? != p.u32()? || !p.is_string("ssh-ed25519")? {
        return Err(bad());
    }
    let again = p.is_string(public[..])?;
    let mut pair: [Tryte; 64] = [0; 64];
    p.fixed(inout pair[..])?;
    let comment = Vec::of(p.string()?.of(data));
    let mut seed: [Tryte; 32] = [0; 32];
    for i in 0..32 {
        seed[i] = pair[i];
    }
    let key = Key::of(seed);
    let same = again && key.public() == public && pair[32..].same(public[..]);
    crypto::wipe(inout pair[..]);
    crypto::wipe(inout seed[..]);
    if same { Ok((key, comment)) } else { Err(bad()) }
}

fn bad() -> Fault { Fault::because("not an ssh-ed25519 key") }

// `key` as such a file, which OpenSSH's own ssh reads. `comment` is octets.
pub fn write(key: Key, comment: [Tryte]) -> Vec[Tryte] {
    let mut check: [Tryte; 4] = [0; 4];
    random::fill(inout check[..]);
    let mut pair = key.pair();
    let mut secret = Message::new();
    secret.raw(check[..]);
    secret.raw(check[..]);
    secret.string("ssh-ed25519");
    secret.string(key.public()[..]);
    secret.string(pair[..]);
    secret.string(comment);
    let mut pad: Tryte = 1;
    while secret.octets.len() % 8 != 0 {
        secret.octet(pad);
        pad += 1;
    }
    let mut m = Message::new();
    m.raw("openssh-key-v1\0");
    m.string("none");
    m.string("none");
    m.string("");
    m.u32(1);
    m.string(keys::public_blob(key.public())[..]);
    m.string(secret.octets[..]);
    let mut body = crypto::base64(m.octets[..]);
    let mut out = Vec::of("-----BEGIN OPENSSH PRIVATE KEY-----\n");
    let mut at = 0;
    while at < body.len() {
        let end = (at + LINE).min(body.len());
        out.append(body[at..end]);
        out.push('\n');
        at = end;
    }
    out.append("-----END OPENSSH PRIVATE KEY-----\n");
    crypto::wipe(inout pair[..]);
    crypto::wipe(inout secret.octets[..]);
    crypto::wipe(inout m.octets[..]);
    crypto::wipe(inout body[..]);
    out
}

// Where `what` first is in `text`.
fn find(text: [Tryte], what: [Tryte]) -> Option[Word] {
    let mut at = 0;
    while at + what.len() <= text.len() {
        if text[at..at + what.len()].same(what) {
            return Some(at);
        }
        at += 1;
    }
    None
}
