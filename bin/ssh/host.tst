// Whether the server is the one it was before: its key against
// ~/.ssh/known_hosts, where it is added the first time.

use layout::E_NOENT;
use options::Options;
use options::PORT;
use trystd::error;
use trystd::fs;
use trystd::io;
use tryssh::fault::Fault;
use tryssh::files;
use tryssh::keys;
use tryssh::wire;

// The name a host's key is kept under: HOST, or [HOST]:PORT off port 22, as
// OpenSSH's known_hosts has them.
fn name_of(o: Options) -> String {
    if o.port == PORT { String::of(o.host[..]) } else { format("[{}]:{}", o.host, o.port) }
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
    let mut known = false;
    let mut at = 0;
    while let Some(line) = keys::next_line(text[..], inout at) {
        // More than one word is another type of key with ours in its comment,
        // or a marker (@revoked).
        let names = line.before.of(text[..]);
        let one = names.position(fn(t) t == ' ' || t == '\t').is_none();
        if one && wire::has_name(names, name[..]) {
            if line.public == Some(key) {
                return Ok(());
            }
            // A damaged key was another one for all we know.
            known = true;
        }
    }
    let fingerprint = keys::fingerprint(key);
    if known {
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
