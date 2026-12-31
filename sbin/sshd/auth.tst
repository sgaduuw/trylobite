// The user authentication service (RFC 4252): which user of /etc/passwd
// the client is, once it has signed with one of their authorized keys or
// given their password.
//
// - A key (RFC 4252, 7) counts if its line is in the user's authorized
//   keys file, which must be the user's or root's and writable by no one
//   else, as OpenSSH's StrictModes has it, and if the line's options let
//   the client in (allowed.tst).
// - A password (8) is checked as login checks it, against /etc/shadow. A
//   user with no password cannot sign in with one, and root signs in by key
//   only (OpenSSH's PermitRootLogin prohibit-password). A name that is no
//   user's costs as long a check as one that is, and both fail alike.
//   Changing an expired password is not offered.

use allowed::Allowed;
use trystd::error;
use trystd::fs;
use trystd::net::Address;
use trystd::password;
use trystd::shadow;
use trystd::time;
use trystd::users;
use trystd::users::Row;
use trystd::users::Table;
use tryssh::fault::Fault;
use tryssh::files;
use tryssh::keys;
use tryssh::msg::DISCONNECT_NO_MORE_AUTH_METHODS;
use tryssh::msg::DISCONNECT_PROTOCOL_ERROR;
use tryssh::msg::DISCONNECT_SERVICE_NOT_AVAILABLE;
use tryssh::msg::SERVICE_ACCEPT;
use tryssh::msg::SERVICE_REQUEST;
use tryssh::msg::USERAUTH_FAILURE;
use tryssh::msg::USERAUTH_PK_OK;
use tryssh::msg::USERAUTH_REQUEST;
use tryssh::msg::USERAUTH_SUCCESS;
use tryssh::transport::Receiver;
use tryssh::transport::Sender;
use tryssh::wire::Message;
use tryssh::wire::Reader;

const ROOT: Word = 0;

// Tries at authentication before the connection is dropped.
const MAX_TRIES: Word = 6;

// Why the client is sent away: a DISCONNECT's code and its words.
pub struct Refusal { pub code: Word, pub why: String }

fn refuse(code: Word, why: [Tryte]) -> Refusal {
    Refusal { code: code, why: String::of(why) }
}

fn protocol(sink _why: Fault) -> Refusal { refuse(DISCONNECT_PROTOCOL_ERROR, "protocol error") }

// The line of `known` of the user who signed in to session `id` from `peer`,
// and what they may do.
pub fn sign_in(
    inout tx: Sender,
    inout rx: Receiver,
    id: [Tryte; 32],
    known: Table,
    authorized: [Tryte],
    peer: Option[Address],
) -> Result[(Row, Allowed), Refusal] {
    let asked = rx.next().map_err(protocol)?;
    let mut r = Reader::new(rx.message(), 1);
    if asked != SERVICE_REQUEST || !r.is_string("ssh-userauth").map_err(protocol)? {
        return Err(refuse(DISCONNECT_SERVICE_NOT_AVAILABLE, "only ssh-userauth"));
    }
    let mut m = Message::of(SERVICE_ACCEPT);
    m.string("ssh-userauth");
    tx.send(m.octets[..]).map_err(protocol)?;
    let mut tries = 0;
    loop {
        if rx.next().map_err(protocol)? != USERAUTH_REQUEST {
            return Err(refuse(DISCONNECT_PROTOCOL_ERROR, "expected an authentication request"));
        }
        let request = rx.message();
        let mut r = Reader::new(request, 1);
        // Each request names its user, who may not be the last's.
        let user = known.named(r.string().map_err(protocol)?.of(request));
        if !r.is_string("ssh-connection").map_err(protocol)? {
            return Err(refuse(DISCONNECT_SERVICE_NOT_AVAILABLE, "only ssh-connection"));
        }
        let method = r.string().map_err(protocol)?.of(request);
        let answer = if method.same("publickey") {
            by_key(inout tx, request, inout r, id, known, user, authorized, peer)
                .map_err(protocol)?
        } else if method.same("password") {
            by_password(request, inout r, known, user).map_err(protocol)?
        } else {
            Answer::No
        };
        match answer {
            Answer::Yes(user, allowed) => {
                tx.send([USERAUTH_SUCCESS][..]).map_err(protocol)?;
                return Ok((user, allowed));
            }
            Answer::Given => continue,
            Answer::No => {}
        }
        if !method.same("none") {
            tries += 1;
        }
        if tries >= MAX_TRIES {
            return Err(refuse(DISCONNECT_NO_MORE_AUTH_METHODS, "too many authentication failures"));
        }
        let mut m = Message::of(USERAUTH_FAILURE);
        m.string("publickey,password");
        m.flag(false);
        tx.send(m.octets[..]).map_err(protocol)?;
    }
}

// What a request comes to: the user is in, or not, or it was answered
// already and was no try.
enum Answer { Yes(Row, Allowed), No, Given }

// A publickey request, of which `r` has read the start: signed by an
// authorized key, or only asking whether the key would do, which it is told
// (PK_OK) if so.
fn by_key(
    inout tx: Sender,
    request: [Tryte],
    inout r: Reader,
    id: [Tryte; 32],
    known: Table,
    user: Option[Row],
    authorized: [Tryte],
    peer: Option[Address],
) -> Result[Answer, Fault] {
    let signed = r.flag()?;
    let ours = r.is_string("ssh-ed25519")?;
    let blob = r.string()?.of(request);
    if !ours {
        return Ok(Answer::No);
    }
    let (user, key) = match (user, keys::parse_public_blob(blob)) {
        (Some(user), Some(key)) => (user, key),
        _ => return Ok(Answer::No),
    };
    let allowed = match allowed_by(key, known, user, authorized, peer) {
        Some(allowed) => allowed,
        None => return Ok(Answer::No),
    };
    if !signed {
        let mut m = Message::of(USERAUTH_PK_OK);
        m.string("ssh-ed25519");
        m.string(blob);
        tx.send(m.octets[..])?;
        return Ok(Answer::Given);
    }
    let signature = r.string()?.of(request);
    // What is signed: the session's id and the request up to the signature.
    let mut m = Message::new();
    m.string(id[..]);
    m.octet(USERAUTH_REQUEST);
    m.string(known.field(user, users::NAME));
    m.string("ssh-connection");
    m.string("publickey");
    m.flag(true);
    m.string("ssh-ed25519");
    m.string(blob);
    Ok(if keys::verify(key, m.octets[..], signature) { Answer::Yes(user, allowed) } else { Answer::No })
}

// What `key` allows a client at `peer`, if it is in the authorized keys file
// of `user`, one that they or root own and no one else may write to: what the
// first line with it says whose options let them in.
fn allowed_by(
    key: [Tryte; 32],
    known: Table,
    user: Row,
    authorized: [Tryte],
    peer: Option[Address],
) -> Option[Allowed] {
    let name = known.field(user, users::NAME);
    let path = keys_file(authorized, known.field(user, users::HOME), name);
    let stat = match fs::stat(path[..]) {
        Ok(stat) => stat,
        Err(_) => return None,
    };
    let owned = stat.uid == ROOT || stat.uid == known.number(user, users::ID);
    // The group's write bit, 020, and the others', 002.
    if !owned || stat.mode / 16 % 2 == 1 || stat.mode / 2 % 2 == 1 {
        let why = format("not trusted: must be {}'s or root's and writable by no one else", name);
        error::because("sshd", path[..], why[..]);
        return None;
    }
    let text = fs::read(path[..]).unwrap_or_else(fn(_) Vec::new());
    let mut at = 0;
    while let Some(line) = keys::next_line(text[..], inout at) {
        if line.public == Some(key) {
            match Allowed::by(line.before.of(text[..]), peer, time::now()) {
                Ok(allowed) => return Some(allowed),
                Err(why) => {
                    // It may have some of the line, which is the user's and
                    // is not to tell root's terminal anything.
                    let mut why = Vec::of(format("key not used: {}", why)[..]);
                    for inout t in why[..] {
                        if t < ' ' || t > '~' {
                            t = '?';
                        }
                    }
                    error::because("sshd", path[..], why[..]);
                }
            }
        }
    }
    None
}

// `pattern` with %h the user's home (/ as nothing, so that root's are
// /.ssh/...) and %u their name.
fn keys_file(pattern: [Tryte], home: [Tryte], name: [Tryte]) -> String {
    let mut path = String::new();
    let mut at = 0;
    while at < pattern.len() {
        let two = pattern[at..(at + 2).min(pattern.len())];
        if two.same("%h") {
            path.append(files::trimmed(home));
            at += 2;
        } else if two.same("%u") {
            path.append(name);
            at += 2;
        } else {
            path.append(two[..1]);
            at += 1;
        }
    }
    path
}

// A password request: whether it is `user`'s. Root, a user with no password
// and a name that is no one's are never let in, but are made to wait as
// long as a wrong password would.
fn by_password(
    request: [Tryte],
    inout r: Reader,
    known: Table,
    user: Option[Row],
) -> Result[Answer, Fault] {
    let change = r.flag()?;
    let typed = r.string()?.of(request);
    let hash: Vec[Tryte] = match user {
        Some(user) => {
            if known.number(user, users::ID) == ROOT {
                Vec::new()
            } else {
                shadow::hash_of(known.field(user, users::NAME)).unwrap_or_else(fn(_) Vec::new())
            }
        }
        None => Vec::new(),
    };
    if hash.is_empty() {
        // One of as many rounds as a user's, with a salt and a key of zeros,
        // which no password a client sends will match; none would let it in.
        let _ = password::verify_octets(
            typed,
            "$pbkdf2-sha256$2000$AAAAAAAAAAAAAAAAAAAAAA$AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
        );
        return Ok(Answer::No);
    }
    let good = password::verify_octets(typed, hash[..]);
    // A new password with the old one is a change, which is not offered.
    Ok(match user {
        Some(user) => if good && !change { Answer::Yes(user, Allowed::all()) } else { Answer::No },
        None => Answer::No,
    })
}
