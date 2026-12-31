// Signing in (RFC 4252): with the user's key, then with passwords typed on
// the console.

use layout::E_NOENT;
use options::Options;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::io::STDERR;
use trystd::prompt;
use trystd::text;
use tryssh::crypto;
use tryssh::fault::Fault;
use tryssh::keys;
use tryssh::keys::Key;
use tryssh::msg::DISCONNECT_BY_APPLICATION;
use tryssh::msg::EXT_INFO;
use tryssh::msg::SERVICE_ACCEPT;
use tryssh::msg::SERVICE_REQUEST;
use tryssh::msg::USERAUTH_BANNER;
use tryssh::msg::USERAUTH_FAILURE;
use tryssh::msg::USERAUTH_REQUEST;
use tryssh::msg::USERAUTH_SUCCESS;
use tryssh::private;
use tryssh::transport::Receiver;
use tryssh::transport::Sender;
use tryssh::wire;
use tryssh::wire::Message;
use tryssh::wire::Reader;

// How often it asks for a password.
const PASSWORDS: Word = 3;

pub fn sign_in(o: Options, inout tx: Sender, inout rx: Receiver, id: [Tryte; 32]) -> Result[(), Fault] {
    let mut m = Message::of(SERVICE_REQUEST);
    m.string("ssh-userauth");
    tx.send(m.octets[..])?;
    if rx.next()? != SERVICE_ACCEPT {
        return Err(Fault::because("server refused user authentication"));
    }
    let user = wire::as_octets(o.user[..]);
    let mut passwords = true; // whether the server takes them
    if let Some(key) = identity(o.identity[..]) {
        tx.send(signed_request(user[..], key, id)[..])?;
        match reply(inout rx)? {
            None => return Ok(()),
            Some(methods) => passwords = wire::has_name(methods[..], "password"),
        }
    }
    if o.terminal && passwords {
        for _ in 0..PASSWORDS {
            let asked = format("{}@{}'s password: ", o.user, o.host);
            let mut typed = match prompt::ask_on(STDERR, asked[..], false) {
                Some(typed) => typed,
                None => break,
            };
            let mut password = text::utf8(typed[..]);
            crypto::wipe(inout typed[..]);
            let mut m = request(user[..], "password", false);
            m.string(password[..]);
            crypto::wipe(inout password[..]);
            let sent = tx.send(m.octets[..]);
            crypto::wipe(inout m.octets[..]);
            sent?;
            match reply(inout rx)? {
                None => return Ok(()),
                Some(methods) => {
                    if !wire::has_name(methods[..], "password") {
                        break;
                    }
                    io::eprint("Permission denied, please try again.");
                }
            }
        }
    }
    tx.disconnect(DISCONNECT_BY_APPLICATION, "no more authentication methods");
    Err(Fault::because("permission denied"))
}

// The key in the file `path`, if there is one; what is wrong with it is said,
// and it may go on without.
fn identity(path: [Tryte]) -> Option[Key] {
    match fs::read(path) {
        Ok(text) => {
            let mut text = text;
            let key = private::read(text[..]);
            crypto::wipe(inout text[..]);
            match key {
                Ok((key, _)) => Some(key),
                Err(why) => {
                    error::because("ssh", path, format("{}", why)[..]);
                    None
                }
            }
        }
        Err(e) => {
            if e != E_NOENT {
                error::complain("ssh", path, e);
            }
            None
        }
    }
}

// The start of a request for `method`, and its first boolean.
fn request(user: [Tryte], method: [Tryte], flag: bool) -> Message {
    let mut m = Message::of(USERAUTH_REQUEST);
    m.string(user);
    m.string("ssh-connection");
    m.string(method);
    m.flag(flag);
    m
}

// A publickey request with its signature (RFC 4252, 7), which is of the
// session's id and the request before it.
fn signed_request(user: [Tryte], key: Key, id: [Tryte; 32]) -> Vec[Tryte] {
    let mut m = request(user, "publickey", true);
    m.string("ssh-ed25519");
    m.string(keys::public_blob(key.public())[..]);
    let mut signed = Message::new();
    signed.string(id[..]);
    signed.raw(m.octets[..]);
    m.string(key.sign(signed.octets[..])[..]);
    m.octets
}

// The answer to a request: None for success, or the methods that may go on.
fn reply(inout rx: Receiver) -> Result[Option[Vec[Tryte]], Fault] {
    loop {
        let kind = rx.next()?;
        let mut r = Reader::new(rx.message(), 1);
        match kind {
            USERAUTH_SUCCESS => return Ok(None),
            USERAUTH_FAILURE => return Ok(Some(Vec::of(r.string()?.of(rx.message())))),
            USERAUTH_BANNER => {
                let _ = io::write_all(STDERR, r.string()?.of(rx.message()));
            }
            EXT_INFO => {}
            _ => return Err(Fault::because("unexpected message during authentication")),
        }
    }
}
