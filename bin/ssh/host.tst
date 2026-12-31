// Whether the server is the one it was before: its key against
// ~/.ssh/known_hosts, where it is added the first time.

use options::Options;
use options::PORT;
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
    let text = fs::read(path[..]).unwrap_or_else(fn(_) Vec::new());
    let mut known = false;
    let mut at = 0;
    while let Some(line) = keys::next_line(text[..], inout at) {
        if wire::has_name(line.before.of(text[..]), name[..]) {
            if line.public == key {
                return Ok(());
            }
            known = true;
        }
    }
    let fingerprint = keys::fingerprint(key);
    if known {
        io::eprint(format("ssh: the key of {} has changed, to {}", name, fingerprint)[..]);
        io::eprint(format("ssh: someone may be pretending to be it; the old key is in {}", path)[..]);
        return Err(Fault::because("host key changed"));
    }
    let line = format("{} {}\n", name, keys::public_line(key, ""));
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
