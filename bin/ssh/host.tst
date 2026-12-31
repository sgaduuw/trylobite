// Whether the server is the one it was before: its key against
// ~/.ssh/known_hosts, where it is added the first time.

use layout::E_NOENT;
use options::Options;
use options::PORT;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::net::Address;
use tryssh::crypto;
use tryssh::fault::Fault;
use tryssh::files;
use tryssh::keys;
use tryssh::patterns;

// Whether `host` may be in known_hosts: with one of these it would be a pattern
// there, more names than one, or a line of its own, and stand for other hosts
// too.
pub fn is_name(host: [Tryte]) -> bool {
    !host.any(fn(t) t <= ' ' || t == 127 || "*?!,|@#[]'\"\\".any(fn(not) not == t))
}

// The one way to write `host`, or what is one host would be two: a name in
// lower case without the dot that may end it, and an address with no zeros
// before a number.
fn plain(host: [Tryte]) -> String {
    match Address::parse(host) {
        Some(address) => format("{}", address),
        None => {
            let n = host.len();
            let dot = n > 0 && host[n - 1] == '.';
            String::of(patterns::lower(host[..if dot { n - 1 } else { n }])[..])
        }
    }
}

// Whether `name` is among a line's `names`: patterns, or one name hashed
// (OpenSSH's HashKnownHosts), |1|SALT|HASH in Base64, the HMAC-SHA1 of it with
// the salt as the key.
fn is_among(names: [Tryte], name: [Tryte]) -> bool {
    if names.len() > 3 && names[..3].same("|1|") {
        let hashed = names[3..];
        return match hashed.position(fn(t) t == '|') {
            Some(n) => {
                let hash = crypto::unbase64(hashed[n + 1..]);
                hash[..].same(crypto::hmac_sha1(crypto::unbase64(hashed[..n])[..], name)[..])
            }
            None => false,
        };
    }
    patterns::takes(names, fn(one) Ok(patterns::is_like(patterns::lower(one)[..], name))).unwrap_or(false)
}

pub fn check(o: Options, key: [Tryte; 32]) -> Result[(), Fault] {
    let path = files::user_file("known_hosts");
    let host = plain(o.host[..]);
    // What its key is kept under, as in OpenSSH.
    let name = if o.port == PORT { String::of(host[..]) } else { format("[{}]:{}", host, o.port) };
    let text: Vec[Tryte] = match fs::read(path[..]) {
        Ok(text) => text,
        Err(E_NOENT) => Vec::new(),
        Err(e) => {
            // It may hold another key for this host.
            error::complain("ssh", path[..], e);
            return Err(Fault::because("cannot tell whether the host key changed"));
        }
    };
    let mut same = false;
    let mut other = false;
    let mut revoked = false;
    let mut at = 0;
    while let Some(line) = keys::next_known(text[..], inout at) {
        let names = line.names.of(text[..]);
        let named = is_among(names, name[..]);
        // A damaged key was another one for all we know, or, revoked, this.
        // One revoked for a host is so on all its ports.
        if line.revoked {
            revoked = revoked || (named || is_among(names, host[..]))
                && (line.public.is_none() || line.public == Some(key));
        } else if named && line.public == Some(key) {
            same = true;
        } else if named {
            other = true;
        }
    }
    let fingerprint = keys::fingerprint(key);
    if revoked {
        io::eprint(format("ssh: the key of {}, {}, is revoked in {}", name, fingerprint, path)[..]);
        return Err(Fault::because("host key revoked"));
    }
    if same {
        return Ok(());
    }
    if other {
        io::eprint(format("ssh: the key of {} has changed, to {}", name, fingerprint)[..]);
        io::eprint(format("ssh: someone may be pretending to be it; the old key is in {}", path)[..]);
        return Err(Fault::because("host key changed"));
    }
    // A last line without its newline is ended first, or the two would be one,
    // and its host's key forgotten.
    let mut line = format("{} {}\n", name, keys::public_line(key, ""));
    if text.last().is_some_and(fn(t) t != '\n') {
        line = format("\n{}", line);
    }
    if remember(path[..], line[..]).is_ok() {
        io::eprint(format("Warning: Permanently added '{}' (ED25519) to the list of known hosts.", name)[..]);
    } else {
        io::eprint(format("Warning: could not remember '{}' in {}", name, path)[..]);
    }
    io::eprint(format("Its key fingerprint is {}.", fingerprint)[..]);
    Ok(())
}

fn remember(path: [Tryte], line: [Tryte]) -> Result[(), Word] {
    files::make_parent(path)?;
    // 644 at most, as OpenSSH: anyone may read it, but one who could write
    // it could vouch for any host's key.
    let file = fs::append_as(path, 420)?;
    io::write_all(file.fd(), line)
}
