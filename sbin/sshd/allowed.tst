// What an authorized key may be used for: the options before its type in
// an authorized_keys line, as OpenSSH's sshd(8) has them, commas between
// them. A key whose line has an option that is damaged or not known here is
// not used at all: whoever wrote it meant to keep something out.
//
// - command="..." runs that in place of whatever the client asks for, which
//   the program has as SSH_ORIGINAL_COMMAND.
// - from="..." names the addresses the client may come from: patterns with
//   * and ?, or ADDRESS/PREFIX, commas between them. One that matches after
//   a ! keeps it out whatever else does. A host's name is matched by none,
//   as in OpenSSH, whose UseDNS is off.
// - expiry-time="YYYYMMDD[HHMM[SS]][Z]" is the last moment it signs in at,
//   in UTC, as there are no time zones here.
// - no-pty and restrict give no terminal; pty, after restrict, does again.
// - cert-authority says that the key signs others' certificates, which
//   sshd does not take, and so is not one to sign in with.
//
// The rest are about what sshd does not do anyway (forwarding, ~/.ssh/rc,
// keys on a token, and environment, which OpenSSH's PermitUserEnvironment
// leaves off).

use trystd::env;
use trystd::net::Address;
use trystd::pattern;
use trystd::time::Utc;
use tryssh::wire;

// What the client may do once in.
pub struct Allowed { pub command: Option[String], pub terminal: bool }

impl Allowed {
    // Whatever sshd does: for a password, and a key with no options.
    pub fn all() -> Allowed { Allowed { command: None, terminal: true } }

    // What `options` leave a client at `peer`, `now` being the time of day,
    // or why the key is not to be used.
    pub fn by(options: [Tryte], peer: Option[Address], now: Word) -> Result[Allowed, String] {
        let mut allowed = Allowed::all();
        let mut limited = false; // by a from
        let mut at = 0;
        while at < options.len() {
            let end = at + options[at..].position(fn(t) t == '=' || t == ',').unwrap_or(options.len() - at);
            let name = lower(options[at..end]);
            at = end;
            if at < options.len() && options[at] == '=' {
                at += 1;
                let value = quoted(options, inout at).ok_or(format("the value of {} is damaged", name[..]))?;
                if name[..].same("command") && allowed.command.is_none() {
                    allowed.command = Some(value);
                } else if name[..].same("from") && !limited {
                    limited = true;
                    if !is_from(value[..], peer)? {
                        return Err(String::of("not from this address"));
                    }
                } else if name[..].same("expiry-time") {
                    if has_passed(value[..], now)? {
                        return Err(String::of("expired"));
                    }
                } else if !wire::has_name(
                    "environment,permitopen,permitlisten,principals,tunnel",
                    name[..],
                ) {
                    return Err(format("option {} is not known, or there twice", name[..]));
                }
            } else if name[..].same("restrict") || name[..].same("no-pty") {
                allowed.terminal = false;
            } else if name[..].same("pty") {
                allowed.terminal = true;
            } else if name[..].same("cert-authority") {
                return Err(String::of("certificates are not supported"));
            } else if !is_no_matter(name[..]) {
                return Err(format("option {} is not known", name[..]));
            }
            if at < options.len() {
                // A comma, with another option after it.
                if options[at] != ',' || at + 1 == options.len() {
                    return Err(format("damaged after {}", name[..]));
                }
                at += 1;
            }
        }
        Ok(allowed)
    }
}

// Whether the flag `name`, or what it says no- to, is about what sshd does
// not do.
fn is_no_matter(name: [Tryte]) -> bool {
    let no = name.len() > 3 && name[..3].same("no-");
    wire::has_name(
        "port-forwarding,agent-forwarding,x11-forwarding,user-rc,touch-required,verify-required",
        name[if no { 3 } else { 0 }..],
    )
}

fn lower(s: [Tryte]) -> Vec[Tryte] {
    let mut out = Vec::of(s);
    for inout t in out[..] {
        if t >= 'A' && t <= 'Z' {
            t += 32;
        }
    }
    out
}

// The value in quotes at `at`, which is moved past it: \" in it is a quote,
// and any other \ itself. None if it has no quotes, or no last one.
fn quoted(text: [Tryte], inout at: Word) -> Option[String] {
    if at == text.len() || text[at] != '"' {
        return None;
    }
    let mut out = String::new();
    at += 1;
    while at < text.len() {
        if text[at] == '"' {
            at += 1;
            return Some(out);
        }
        if text[at] == '\\' && at + 1 < text.len() && text[at + 1] == '"' {
            at += 1;
        }
        out.append(text[at..at + 1]);
        at += 1;
    }
    None
}

// Whether `list`, a from's, lets a client at `peer` in: none whose address
// is not known.
fn is_from(list: [Tryte], peer: Option[Address]) -> Result[bool, String] {
    let mut found = false;
    let mut out = peer.is_none();
    let mut at = 0;
    while at <= list.len() {
        let end = at + list[at..].position(fn(t) t == ',').unwrap_or(list.len() - at);
        let not = at < end && list[at] == '!';
        let one = list[if not { at + 1 } else { at }..end];
        if let Some(peer) = peer {
            if matches(one, peer)? {
                found = true;
                out = out || not;
            }
        }
        at = end + 1;
    }
    Ok(found && !out)
}

fn matches(one: [Tryte], peer: Address) -> Result[bool, String] {
    // Either may be a ! gone wrong, which would keep nobody out: "*,!", or
    // "*, !10.0.0.2", whose ! is not at the start.
    if one.len() == 0 || one.any(fn(t) t == ' ' || t == '\t') {
        return Err(String::of("from has an empty entry, or a space"));
    }
    if one.any(fn(t) t == ':') {
        return Ok(false); // IPv6
    }
    if let Some(slash) = one.position(fn(t) t == '/') {
        let network = Address::parse(one[..slash]);
        let prefix = env::number(one[slash + 1..], 10, 2).filter(fn(n) n <= 32);
        if let (Some(network), Some(prefix)) = (network, prefix) {
            // With more of an address than its prefix it is a mistake.
            if network.masked(prefix) == network {
                return Ok(peer.masked(prefix) == network);
            }
        }
        return Err(format("from has {}, which is no network", one));
    }
    let mut plain: Vec[bool] = Vec::new();
    for t in one {
        plain.push(t != '*' && t != '?');
    }
    Ok(pattern::matches(one, plain[..], format("{}", peer)[..]))
}

// Whether `now` is past the moment `text` names.
fn has_passed(text: [Tryte], now: Word) -> Result[bool, String] {
    let bad = format("expiry-time {} is no time", text);
    let end = text.position(fn(t) t == 'Z' || t == 'z').unwrap_or(text.len());
    if end + 1 < text.len() {
        return Err(bad);
    }
    let digits = text[..end];
    if digits.len() != 8 && digits.len() != 12 && digits.len() != 14 {
        return Err(bad);
    }
    let date = env::number(digits[..8], 10, 8);
    let time = if digits.len() == 8 { Some(0) } else { env::number(digits[8..], 10, 6) };
    let (date, time) = match (date, time) {
        (Some(date), Some(time)) => (date, if digits.len() == 12 { time * 100 } else { time }),
        _ => return Err(bad),
    };
    let (month, day) = (date / 100 % 100, date % 100);
    if month < 1 || month > 12 || day < 1 || day > 31
        || time / 10000 > 23 || time / 100 % 100 > 59 || time % 100 > 59
    {
        return Err(bad);
    }
    let t = Utc::of(now);
    let today = t.year * 10000 + t.month * 100 + t.day;
    let clock = t.hour * 10000 + t.minute * 100 + t.second;
    Ok(today > date || (today == date && clock > time))
}
