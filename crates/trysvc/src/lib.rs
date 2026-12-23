//! A service file of /etc/svc.d: the `key=value` lines `sbin/svcd` and
//! `bin/svctl` both read, and the names a service may have. One reader,
//! so that what svcd starts and what svctl reports cannot disagree
//! about a file (docs/decisions/2026-12-03-svctl-and-svcds-control-channel.md).
#![no_std]

extern crate alloc;

use alloc::string::String;
use alloc::vec::Vec;
use trynum::DWord;

/// What a service file says, borrowed from its text. The defaults (the
/// command is the service's name, the user `_NAME`) are the caller's,
/// since only it knows the name.
pub struct File<'a> {
    pub cmd: Option<&'a str>,
    pub user: Option<&'a str>,
    pub after: Vec<&'a str>,
    pub disabled: bool,
    pub log: Log<'a>,
    /// Keys that are the service's own, in order: its environment.
    pub own: Vec<(&'a str, &'a str)>,
    /// `svc.` and `log.` keys that are not svcd's, for the caller to say.
    pub unknown: Vec<&'a str>,
}

/// The `log.` keys: what logd is to do with what the service writes.
/// Numbers as written, None where the file does not say: one that is none
/// is no reason to leave the service out, so it is the caller's to say.
#[derive(Default)]
pub struct Log<'a> {
    pub size: Option<&'a str>,
    pub keep: Option<&'a str>,
    pub age: Option<&'a str>,
    /// Whether the lines go to the console too.
    pub console: bool,
    /// No log: the console alone.
    pub disabled: bool,
}

/// Read `text`, comments (`#`) and empty lines left out. The last of a
/// repeated key wins, as in a shell. The error is the caller's to say. A
/// file this refuses is one svcd leaves out and svctl does not write, so
/// everything that makes a file bad by what it says (not by who owns it
/// or what user it names) is decided here: an `svc.cmd` of no words too.
pub fn parse(text: &str) -> Result<File<'_>, &'static str> {
    let mut file = File {
        cmd: None,
        user: None,
        after: Vec::new(),
        disabled: false,
        log: Log::default(),
        own: Vec::new(),
        unknown: Vec::new(),
    };
    for line in text.lines() {
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            return Err("a line with no =");
        };
        match key {
            "svc.cmd" if value.split(' ').all(str::is_empty) => return Err("svc.cmd names no program"),
            "svc.cmd" => file.cmd = Some(value),
            "svc.user" => file.user = Some(value),
            "svc.after" => file.after = value.split(' ').filter(|w| !w.is_empty()).collect(),
            "svc.disabled" => file.disabled = flag(value).ok_or("svc.disabled is neither 0 nor 1")?,
            "log.size" => file.log.size = Some(value),
            "log.keep" => file.log.keep = Some(value),
            "log.age" => file.log.age = Some(value),
            "log.console" => file.log.console = flag(value).ok_or("log.console is neither 0 nor 1")?,
            "log.disabled" => file.log.disabled = flag(value).ok_or("log.disabled is neither 0 nor 1")?,
            "" => return Err("a line with no key"),
            _ if key.starts_with("svc.") || key.starts_with("log.") => file.unknown.push(key),
            _ => file.own.push((key, value)),
        }
    }
    Ok(file)
}

fn flag(value: &str) -> Option<bool> {
    match value {
        "0" => Some(false),
        "1" => Some(true),
        _ => None,
    }
}

/// Whether `line` (with its newline, if it has one) is a `key=` line of
/// that key. Not trimmed, as `parse` reads it: an indented key is another.
fn has_key(line: &str, key: &str) -> bool {
    line.strip_prefix(key).is_some_and(|rest| rest.starts_with('='))
}

/// `text` with `key=value` in place of the first `key=` line and no
/// later one, or at its end if there is none; every other line is kept
/// byte for byte (a CRLF, a comment, a missing final newline). The line
/// that is put in ends in a newline, and one that had none is given one
/// so that what is appended does not join it. The caller checks `key`
/// and `value` (no `=` in the key, no newline in either).
pub fn set(text: &str, key: &str, value: &str) -> String {
    let mut out = String::with_capacity(text.len() + key.len() + value.len() + 2);
    let mut done = false;
    for line in text.split_inclusive('\n') {
        if !has_key(line, key) {
            out.push_str(line);
        } else if !done {
            done = true;
            push_pair(&mut out, key, value);
        }
    }
    if !done {
        if !out.is_empty() && !out.ends_with('\n') {
            out.push('\n');
        }
        push_pair(&mut out, key, value);
    }
    out
}

fn push_pair(out: &mut String, key: &str, value: &str) {
    out.push_str(key);
    out.push('=');
    out.push_str(value);
    out.push('\n');
}

/// `text` without any `key=` line, every other byte kept: what
/// tools/fs.py's `enable_text` does for `svc.disabled`.
pub fn unset(text: &str, key: &str) -> String {
    text.split_inclusive('\n').filter(|line| !has_key(line, key)).collect()
}

/// The value of the last `key=` line of `text`, as `parse` takes a
/// repeated key, or None. The value of a CRLF line ends before the CR.
pub fn value<'a>(text: &'a str, key: &str) -> Option<&'a str> {
    text.lines().rev().find_map(|line| line.strip_prefix(key)?.strip_prefix('='))
}

/// Whether `name` can be a service's file name: 1 to `NAME_MAX` code
/// points, none of `/`, NUL, newline or space (svcd's status lines are
/// space-separated words), and not a leading `.`, which keeps out `.`,
/// `..` and a half-written `.svctl.<pid>` that a writer renames into place.
pub fn valid_name(name: &[u8]) -> bool {
    let Ok(name) = core::str::from_utf8(name) else {
        return false;
    };
    let points = name.chars().count();
    points >= 1
        && points <= trystd::sys::index::NAME_MAX
        && !name.starts_with('.')
        && !name.contains(['/', '\0', '\n', ' '])
}

/// Ticks svcd gives a service to end after SIGTERM before it sends
/// SIGKILL: about 3 seconds, the time a daemon needs to close what it
/// has open. Here, not in svcd, because svctl waits GRACE and a little
/// more for a stop to show before it says it did not. A double word, as
/// `trystd::sys::ticks` gives the time.
pub const GRACE: DWord = DWord::new(3_000_000);
