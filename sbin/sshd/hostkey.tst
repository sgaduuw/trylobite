// The machine's own key, which a client knows it by.

use layout::E_NOENT;
use trystd::error;
use trystd::fs;
use trystd::io;
use tryssh::crypto;
use tryssh::files;
use tryssh::keys;
use tryssh::keys::Key;
use tryssh::private;

// The host key at `path`, made there if there is none. What keeps it from
// being had is said.
pub fn load(path: [Tryte]) -> Option[Key] {
    match fs::read(path) {
        Ok(text) => {
            let mut text = text;
            let key = private::read(text[..]);
            crypto::wipe(inout text[..]);
            match key {
                Ok((key, _)) => Some(key),
                Err(why) => {
                    error::because("sshd", path, format("{}", why)[..]);
                    None
                }
            }
        }
        Err(e) => {
            if e != E_NOENT {
                error::complain("sshd", path, e);
                return None;
            }
            let key = Key::generate();
            if let Err(e) = files::save_key(path, key, "root@trylobite") {
                error::complain("sshd", path, e);
                return None;
            }
            io::eprint(format("sshd: made host key {}", keys::fingerprint(key.public()))[..]);
            Some(key)
        }
    }
}
