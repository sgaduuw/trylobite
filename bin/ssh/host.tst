// Whether the server is the one it was before: its key against
// ~/.ssh/known_hosts, where it is added the first time.

use layout::E_NOENT;
use options::Options;
use options::PORT;
use trystd::error;
use trystd::fs;
use trystd::io;
use tryssh::crypto;
use tryssh::fault::Fault;
use tryssh::files;
use tryssh::keys;
use tryssh::patterns;

// The name a host's key is kept under: HOST in lower case, or [HOST]:PORT off
// port 22, as OpenSSH's known_hosts has them.
fn name_of(o: Options) -> String {
    let host = patterns::lower(o.host[..]);
    if o.port == PORT { String::of(host[..]) } else { format("[{}]:{}", host[..], o.port) }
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
    let name = name_of(o);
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
    while let Some((no_more, line)) = keys::next_known(text[..], inout at) {
        if !is_among(line.before.of(text[..]), name[..]) {
            continue;
        }
        // A damaged key was another one for all we know, or, revoked, this.
        if no_more {
            revoked = revoked || line.public.is_none() || line.public == Some(key);
        } else if line.public == Some(key) {
            same = true;
        } else {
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
