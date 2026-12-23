// The built-ins about variables: export, unset, env, set and read.

use builtins::Args;
use lex::is_digit;
use shell::FAILED;
use shell::SYNTAX;
use shell::say_of;
use trystd::io;
use trystd::io::Out;
use trystd::io::STDIN;
use trystd::io::STDOUT;
use vars::Vars;
use vars::is_name;
use vars::starts_name;

// export [NAME[=VALUE]...]: put each NAME in the environment of the
// programs the shell starts, giving it VALUE first if there is one; with
// none, list what is exported, as `export NAME=VALUE` lines.
pub fn export(inout vars: Vars, args: Args) -> Word {
    if args.count() == 1 {
        list(vars, "export ", true);
        return 0;
    }
    let mut status = 0;
    for k in 1..args.count() {
        let word = args.at(k);
        let n = word.position(fn(c) c == '=').unwrap_or(word.len());
        let name = word[..n];
        if !is_name(name) {
            say_of("export: not a name: ", name);
            status = FAILED;
        } else if !vars.export(name) || (n < word.len() && !vars.set(name, word[n + 1..])) {
            status = FAILED;
        }
    }
    status
}

// unset NAME...: forget each variable, and take it out of the environment.
pub fn unset(inout vars: Vars, args: Args) -> Word {
    for k in 1..args.count() {
        vars.unset(args.at(k));
    }
    0
}

// env: the environment the shell's programs get, a NAME=VALUE line each.
pub fn env(vars: Vars) -> Word {
    let mut out = Out::to(STDOUT);
    for c in vars.environ.entries() {
        out.put(if c == '\0' { '\n' } else { c });
    }
    let _ = out.flush();
    0
}

// set: every variable, exported or not, as NAME=VALUE lines that the shell
// would read back.
pub fn set(vars: Vars) -> Word {
    list(vars, "", false);
    0
}

fn list(vars: Vars, before: [Tryte], exported: bool) {
    let mut out = Out::to(STDOUT);
    for v in vars.list[..] {
        if v.exported || !exported {
            write(inout out, "{}{}=", before, v.name[..]);
            quoted(inout out, v.value[..]);
            let _ = out.line();
        }
    }
}

// `value` as the shell reads it back: as it is if it is plain, else in
// single quotes.
fn quoted(inout out: Out, value: [Tryte]) {
    if value.len() > 0 && value.all(fn(c) is_plain(c)) {
        out.str(value);
        return;
    }
    out.put('\'');
    for c in value {
        if c == '\'' {
            out.str("'\\''");
        } else {
            out.put(c);
        }
    }
    out.put('\'');
}

fn is_plain(c: Tryte) -> bool {
    starts_name(c) || is_digit(c) || "/.-:,+@%".any(fn(p) p == c)
}

// read [-r] NAME...: a line of standard input, split at blanks into the
// names, the last taking the rest; without -r, \ makes the next character
// itself and joins a line to the next. 1 at the end of input with nothing
// read.
pub fn read(inout vars: Vars, args: Args) -> Word {
    let raw = args.count() > 1 && args.at(1).same("-r");
    let first = if raw { 2 } else { 1 };
    // Each character, and whether it parts names: a blank that no \ made
    // itself.
    let mut line: Vec[Tryte] = Vec::new();
    let mut blank: Vec[bool] = Vec::new();
    let ended = read_line(raw, inout line, inout blank);
    let mut at = 0;
    let last = args.count().max(first + 1) - 1;
    for k in first..last + 1 {
        while at < line.len() && blank[at] {
            at += 1;
        }
        let mut end = at;
        if k < last {
            while end < line.len() && !blank[end] {
                end += 1;
            }
        } else {
            end = line.len();
            while end > at && blank[end - 1] {
                end -= 1;
            }
        }
        let name = args.at_or(k, "REPLY");
        if !is_name(name[..]) {
            say_of("read: not a name: ", name[..]);
            return SYNTAX;
        }
        if !vars.set(name[..], line[at..end]) {
            return FAILED;
        }
        at = end;
    }
    if ended && line.is_empty() { 1 } else { 0 }
}

// Read a line, a character at a time, so that what follows it is left for
// whoever reads next: whether the input ended before the line did.
fn read_line(raw: bool, inout line: Vec[Tryte], inout blank: Vec[bool]) -> bool {
    let mut escaped = false;
    loop {
        let mut c: [Tryte; 1] = [0; 1];
        if io::read(STDIN, inout c[..]) != Ok(1) {
            return true;
        }
        let c = c[0];
        if c == '\n' && !escaped {
            return false;
        }
        if c == '\\' && !raw && !escaped {
            escaped = true;
            continue;
        }
        if c != '\n' {
            line.push(c);
            blank.push(!escaped && (c == ' ' || c == '\t'));
        }
        escaped = false;
    }
}
