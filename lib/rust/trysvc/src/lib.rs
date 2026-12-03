//! A service file of /etc/svc.d: the `key=value` lines `sbin/svcd` and
//! `bin/svctl` both read, and the names a service may have. One reader,
//! so that what svcd starts and what svctl reports cannot disagree
//! about a file (CONTEXT.md, svcd).
#![no_std]

extern crate alloc;

use alloc::vec::Vec;

/// What a service file says, borrowed from its text. The defaults (the
/// command is the service's name, the user `_NAME`) are the caller's,
/// since only it knows the name.
pub struct File<'a> {
    pub cmd: Option<&'a str>,
    pub user: Option<&'a str>,
    pub after: Vec<&'a str>,
    pub disabled: bool,
    /// Keys that are the service's own, in order: its environment.
    pub own: Vec<(&'a str, &'a str)>,
    /// `svc.` keys that are not svcd's, for the caller to say.
    pub unknown: Vec<&'a str>,
}

/// Read `text`, comments (`#`) and empty lines left out. The last of a
/// repeated key wins, as in a shell. The error is the caller's to say.
pub fn parse(text: &str) -> Result<File<'_>, &'static str> {
    let mut file = File { cmd: None, user: None, after: Vec::new(), disabled: false, own: Vec::new(), unknown: Vec::new() };
    for line in text.lines() {
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            return Err("a line with no =");
        };
        match key {
            "svc.cmd" => file.cmd = Some(value),
            "svc.user" => file.user = Some(value),
            "svc.after" => file.after = value.split(' ').filter(|w| !w.is_empty()).collect(),
            "svc.disabled" => match value {
                "0" => file.disabled = false,
                "1" => file.disabled = true,
                _ => return Err("svc.disabled is neither 0 nor 1"),
            },
            "" => return Err("a line with no key"),
            _ if key.starts_with("svc.") => file.unknown.push(key),
            _ => file.own.push((key, value)),
        }
    }
    Ok(file)
}

/// Whether `name` can be a service's file name: 1 to `NAME_MAX` code
/// points, none of `/`, NUL, newline or space (svcd's status lines are
/// space-separated words), and not a leading `.`, which keeps out `.`,
/// `..` and a half-written `.NAME.new` that a writer renames into place.
pub fn valid_name(name: &[u8]) -> bool {
    let Ok(name) = core::str::from_utf8(name) else {
        return false;
    };
    let points = name.chars().count();
    points >= 1
        && points <= trystd::sys::NAME_MAX as usize
        && !name.starts_with('.')
        && !name.contains(['/', '\0', '\n', ' '])
}

/// Ticks svcd gives a service to end after SIGTERM before it sends
/// SIGKILL: about 3 seconds, the time a daemon needs to close what it
/// has open. Here, not in svcd, because svctl waits GRACE and a little
/// more for a stop to show before it says it did not.
pub const GRACE: i64 = 3_000_000;
