// Ed25519 keys as SSH writes them (RFC 8709): the public key's blob, the
// signature's, `ssh-ed25519 AAAA... comment` lines (authorized_keys,
// known_hosts, a .pub file) and SHA256 fingerprints.

use crypto;
use patterns;
use trystd::random;
use trystd::text;
use trystd::text::Span;
use wire::Message;
use wire::Reader;

// A key pair. The public half is always the seed's, as each way of making
// one works it out.
pub struct Key { seed: [Tryte; 32], public: [Tryte; 32] }

impl Key {
    pub fn of(seed: [Tryte; 32]) -> Key {
        Key { seed: seed, public: crypto::ed25519_public(seed) }
    }

    // A new one from the machine's entropy source.
    pub fn generate() -> Key {
        let mut seed: [Tryte; 32] = [0; 32];
        random::fill(inout seed[..]);
        let key = Key::of(seed);
        crypto::wipe(inout seed[..]);
        key
    }

    pub fn public(self) -> [Tryte; 32] { self.public }

    // The secret and the public half, as a private key file has them.
    pub fn pair(self) -> [Tryte; 64] {
        let mut pair: [Tryte; 64] = [0; 64];
        for i in 0..32 {
            pair[i] = self.seed[i];
            pair[32 + i] = self.public[i];
        }
        pair
    }

    // `data` signed, as a signature blob: string "ssh-ed25519", string the
    // 64 octets.
    pub fn sign(self, data: [Tryte]) -> Vec[Tryte] {
        blob(crypto::ed25519_sign(self.seed, data)[..])
    }
}

impl Drop for Key {
    fn drop(inout self) { crypto::wipe(inout self.seed[..]); }
}

fn blob(octets: [Tryte]) -> Vec[Tryte] {
    let mut m = Message::new();
    m.string("ssh-ed25519");
    m.string(octets);
    m.octets
}

// A public key's blob: string "ssh-ed25519", string the 32 octets.
pub fn public_blob(public: [Tryte; 32]) -> Vec[Tryte] { blob(public[..]) }

// The key a blob holds: None for another type's. Whether it is a point of
// the curve only `verify` asks.
pub fn parse_public_blob(blob: [Tryte]) -> Option[[Tryte; 32]] {
    let mut public: [Tryte; 32] = [0; 32];
    if parse(blob, inout public[..]) { Some(public) } else { None }
}

fn parse(blob: [Tryte], inout into: [Tryte]) -> bool {
    let mut r = Reader::new(blob, 0);
    r.is_string("ssh-ed25519").unwrap_or(false) && r.fixed(inout into).is_ok()
}

// Whether `signature`, a blob, is `public`'s of `data`.
pub fn verify(public: [Tryte; 32], data: [Tryte], signature: [Tryte]) -> bool {
    let mut octets: [Tryte; 64] = [0; 64];
    parse(signature, inout octets[..]) && crypto::ed25519_verify(public, data, octets)
}

// A key's fingerprint as OpenSSH prints it: `SHA256:` and the hash of its
// blob in Base64 without padding.
pub fn fingerprint(public: [Tryte; 32]) -> String {
    let hash = crypto::base64(crypto::sha256(public_blob(public)[..])[..]);
    let end = hash[..].position(fn(t) t == '=').unwrap_or(hash.len());
    format("SHA256:{}", hash[..end])
}

// A public key line without its newline: `ssh-ed25519 AAAA... comment`.
pub fn public_line(public: [Tryte; 32], comment: [Tryte]) -> String {
    let blob = crypto::base64(public_blob(public)[..]);
    if comment.len() == 0 {
        return format("ssh-ed25519 {}", blob[..]);
    }
    format("ssh-ed25519 {} {}", blob[..], comment)
}

// A line with an ssh-ed25519 key: where in the text the one field before the
// key's type is, if there is one (an authorized_keys line's options), and what
// is after the key. A key that is damaged is None.
#[derive(Copy, Clone)]
pub struct Line { pub before: Span, pub public: Option[[Tryte; 32]], pub comment: Span }

// The next such line of `text` from `at` on, and `at` moved past it. Blank
// lines, comments and other types of key are passed over.
pub fn next_line(text: [Tryte], inout at: Word) -> Option[Line] {
    while let Some(line) = text::next_line(text, inout at) {
        if let Some(found) = key_in(text, line) {
            return Some(found);
        }
    }
    None
}

// A line of a known_hosts text: whether @revoked is before its host names,
// and the key, None for one that is not ssh-ed25519 or is damaged.
#[derive(Copy, Clone)]
pub struct Known { pub revoked: bool, pub names: Span, pub public: Option[[Tryte; 32]] }

// The next such line of `text` from `at` on, and `at` moved past it. Passed
// over are blank lines, comments, lines with no type of key or another marker
// (@cert-authority), and a revoked key of another type, which ssh takes from
// no host anyway.
pub fn next_known(text: [Tryte], inout at: Word) -> Option[Known] {
    while let Some(line) = text::next_line(text, inout at) {
        if let Some(found) = known_in(text, line) {
            return Some(found);
        }
    }
    None
}

fn known_in(text: [Tryte], line: Span) -> Option[Known] {
    let mut names = next_word(text, line.start, line.end)?;
    let revoked = names.of(text).same("@revoked");
    if revoked {
        names = next_word(text, names.end, line.end)?;
    } else if text[names.start] == '#' || text[names.start] == '@' {
        return None;
    }
    let kind = next_word(text, names.end, line.end)?;
    let ours = kind.of(text).same("ssh-ed25519");
    if !ours && (revoked || !is_type(kind.of(text))) {
        return None;
    }
    let public = if ours { public_after(text, kind, line.end).0 } else { None };
    Some(Known { revoked: revoked, names: names, public: public })
}

// Whether `kind` is like the name of a type of key: ssh-rsa, ssh-dss,
// ecdsa-sha2-nistp256, sk-ssh-ed25519@openssh.com and their like.
fn is_type(kind: [Tryte]) -> bool {
    patterns::takes("ssh-*,ecdsa-*,sk-*", fn(one) Ok(patterns::is_like(one, kind))).unwrap_or(false)
}

// The key after its type at `kind`, and where it ends.
fn public_after(text: [Tryte], kind: Span, end: Word) -> (Option[[Tryte; 32]], Word) {
    let key = next_word(text, kind.end, end).unwrap_or(Span { start: end, end: end });
    (parse_public_blob(crypto::unbase64(key.of(text))[..]), key.end)
}

fn key_in(text: [Tryte], line: Span) -> Option[Line] {
    let first = first_field(text, line)?;
    if text[first.start] == '#' {
        return None;
    }
    let mut kind = first;
    let mut before = Span { start: first.start, end: first.start };
    if !kind.of(text).same("ssh-ed25519") {
        before = first;
        kind = next_word(text, first.end, line.end)?;
        // Any further on, the type's name is another key's comment's.
        if !kind.of(text).same("ssh-ed25519") {
            return None;
        }
    }
    let (public, end) = public_after(text, kind, line.end);
    let comment = match next_word(text, end, line.end) {
        Some(word) => word.start,
        None => line.end,
    };
    Some(Line {
        before: before,
        public: public,
        comment: Span { start: comment, end: line.end },
    })
}

// The first field of `line`: a word, but for what is in quotes, where spaces
// are as any other and \" is no quote.
fn first_field(text: [Tryte], line: Span) -> Option[Span] {
    let start = next_word(text, line.start, line.end)?.start;
    let mut in_quotes = false;
    let mut at = start;
    while at < line.end && (in_quotes || !is_space(text[at])) {
        if text[at] == '\\' && at + 1 < line.end && text[at + 1] == '"' {
            at += 1;
        } else if text[at] == '"' {
            in_quotes = !in_quotes;
        }
        at += 1;
    }
    Some(Span { start: start, end: at })
}

// The next word from `at` on before `end`, of a line that may have tabs.
fn next_word(text: [Tryte], at: Word, end: Word) -> Option[Span] {
    let start = at + text[at..end].position(fn(t) !is_space(t))?;
    let n = text[start..end].position(is_space).unwrap_or(end - start);
    Some(Span { start: start, end: start + n })
}

fn is_space(t: Tryte) -> bool { t == ' ' || t == '\t' }
