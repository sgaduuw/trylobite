// The machine's own key, which a client knows it by.

use layout::E_NOENT;
use trystd::error;
use trystd::io;
use tryssh::fault::Fault;
use tryssh::files;
use tryssh::keys;
use tryssh::keys::Key;

// The host key at `path`, made there if there is none. What keeps it from
// being had is said.
pub fn load(path: [Tryte]) -> Option[Key] {
    match files::read_key(path) {
        Ok((key, _)) => Some(key),
        Err(Fault::Call(E_NOENT)) => make(path),
        Err(why) => {
            error::because("sshd", path, format("{}", why)[..]);
            None
        }
    }
}

fn make(path: [Tryte]) -> Option[Key] {
    let key = Key::generate();
    if let Err(e) = files::save_key(path, key, "root@trylobite") {
        error::complain("sshd", path, e);
        return None;
    }
    io::eprint(format("sshd: made host key {}", keys::fingerprint(key.public()))[..]);
    Some(key)
}
