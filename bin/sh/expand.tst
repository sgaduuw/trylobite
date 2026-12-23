// Expanding a word as typed into the arguments it stands for: its
// quoting undone, its parameters, commands and sums replaced by their
// values, and its patterns by the files they match.
//
// In '...' every character is itself. In "..." too, but that $ still
// expands, and \ makes the $, ", \ after it itself. Elsewhere \ makes
// the next character itself (and is itself at the end of the line).
// Quotes join with what touches them, and a word of quotes alone ("" or
// '') is an empty argument.
//
// $NAME and ${NAME} are the variable's value, nothing if it is not set;
// ${NAME:-WORD} is WORD if it is unset or empty, ${NAME-WORD} if it is
// unset, ${NAME:=WORD} also sets it, and ${#NAME} is its length. $? is
// the last command's status, $$ the shell's process number, $! the
// last background job's, $0 the shell's or script's name, $1 to $9
// (and ${10} on) the positional parameters, $# how many there are, and
// $@ and $* all of them ("$@" one argument each). $(LIST) is what LIST
// prints, less the newlines it ends with, and $((SUM)) the sum's value
// (arith.tst). A ~ starting a word, alone or before a /, is $HOME.
//
// Outside double quotes a value is split at spaces, tabs and newlines
// into several arguments, and one that is empty or all spaces makes
// none, as in a Unix shell. Then an argument holding an unquoted *, ?
// or [ is a pattern (glob.tst), replaced by the paths it matches, in
// order, or kept as it is when none does.

use arith::arith;
use glob;
use lex::at;
use lex::closing;
use lex::is_digit;
use number::number;
use script::substitute;
use shell::Shell;
use trystd::pattern;
use trystd::process;
use vars::is_name;
use vars::name_part;

// Characters, and for each whether it was quoted, so not a pattern's.
pub struct Field { pub text: Vec[Tryte], pub quoted: Vec[bool] }

impl Field {
    fn new() -> Field { Field { text: Vec::new(), quoted: Vec::new() } }
}

// What a word becomes, piece by piece: the arguments it has made, and the
// one at hand, which exists even if empty once something quoted, or a
// character, went into it.
struct Fields { done: Vec[Field], cur: Field, real: bool }

impl Fields {
    fn new() -> Fields { Fields { done: Vec::new(), cur: Field::new(), real: false } }

    fn push(inout self, c: Tryte, quoted: bool) {
        self.cur.text.push(c);
        self.cur.quoted.push(quoted);
        self.real = true;
    }

    // Add a value: `split`, which is one from outside quotes, at its blanks.
    fn add(inout self, value: [Tryte], quoted: bool, split: bool) {
        let mut at = 0;
        while at < value.len() {
            // Up to the next blank whole: a value can be long.
            let blank = value[at..].position(fn(c) split && (c == ' ' || c == '\t' || c == '\n'));
            let end = at + blank.unwrap_or(value.len() - at);
            if end > at {
                self.cur.text.append(value[at..end]);
                for _ in at..end {
                    self.cur.quoted.push(quoted);
                }
                self.real = true;
            }
            if blank.is_some() {
                self.end();
            }
            at = end + 1;
        }
    }

    fn end(inout self) {
        if self.real {
            self.done.push(replace(inout self.cur, Field::new()));
            self.real = false;
        }
    }
}

// What a $ came to.
enum Value {
    // Not an expansion: the $ is itself.
    Literal,
    Text(Vec[Tryte]),
    // $@ or $*: the positional parameters, each its own.
    Params,
}

// The arguments word `word` (as typed) stands for: none, one or more, added
// to `out`.
pub fn expand(inout sh: Shell, word: [Tryte], inout out: Vec[Vec[Tryte]]) {
    if word.same("\"$@\"") && sh.params.is_empty() {
        return; // "$@" with none is no argument at all
    }
    let mut f = Fields::new();
    expand_into(inout sh, word, inout f, true);
    f.end();
    for a in f.done[..] {
        if pattern::is_pattern(a.text[..], a.quoted[..]) {
            let found = glob::expand(a.text[..], a.quoted[..]);
            for path in found[..] {
                out.push(Vec::of(path[..]));
            }
            if !found.is_empty() {
                continue;
            }
        }
        out.push(Vec::of(a.text[..]));
    }
}

// The one argument `word` stands for, values unsplit and no patterns: what
// a variable's value is, or a case's word.
pub fn expand_one(inout sh: Shell, word: [Tryte]) -> Vec[Tryte] {
    expand_quoted(inout sh, word).text
}

// The same, with which characters were quoted: a case pattern.
pub fn expand_quoted(inout sh: Shell, word: [Tryte]) -> Field {
    let mut f = Fields::new();
    expand_into(inout sh, word, inout f, false);
    // Unsplit, it is one argument, but $@ may have ended several.
    let mut all = Field::new();
    for a in f.done[..] {
        all.text.append(a.text[..]);
        all.text.push(' ');
        all.quoted.append(a.quoted[..]);
        all.quoted.push(true);
    }
    all.text.append(f.cur.text[..]);
    all.quoted.append(f.cur.quoted[..]);
    all
}

fn expand_into(inout sh: Shell, word: [Tryte], inout f: Fields, split: bool) {
    let mut i = 0;
    if at(word, 0) == '~' && (word.len() == 1 || word[1] == '/') {
        f.add(sh.vars.get("HOME").unwrap_or(Vec::new())[..], true, false);
        f.real = true;
        i = 1;
    }
    let mut quote: Tryte = 0;
    while i < word.len() {
        let c = word[i];
        i += 1;
        if quote != 0 && c == quote {
            quote = 0;
        } else if quote == '\'' {
            f.push(c, true);
        } else if quote == 0 && (c == '\'' || c == '"') {
            quote = c;
            f.real = true;
        } else if c == '\\' && i < word.len() && (quote == 0 || kept(word[i])) {
            f.push(word[i], true);
            i += 1;
        } else if c == '$' {
            let (value, used) = dollar(inout sh, word[i..]);
            i += used;
            let quoted = quote != 0;
            match value {
                Value::Literal => f.push('$', true),
                Value::Text(v) => f.add(v[..], quoted, split && !quoted),
                Value::Params => {
                    for k in 0..sh.params.len() {
                        if k > 0 {
                            f.end(); // an argument each
                        }
                        f.add(sh.params[k][..], quoted, split && !quoted);
                    }
                }
            }
        } else {
            f.push(c, quote != 0 || c == '\\');
        }
    }
}

// Whether a \ inside double quotes makes `c` itself.
fn kept(c: Tryte) -> bool { c == '$' || c == '"' || c == '\\' || c == '`' }

// What the $ before `rest` stands for, and how much of `rest` it takes.
fn dollar(inout sh: Shell, rest: [Tryte]) -> (Value, Word) {
    let c = at(rest, 0);
    if c == '{' {
        return match rest.position(fn(c) c == '}') {
            Some(close) => (braced(inout sh, rest[1..close]), close + 1),
            None => (Value::Literal, 0), // the lexer has seen to this
        };
    }
    if c == '(' {
        return match closing(rest, 0) {
            Some(end) => (Value::Text(bracketed(inout sh, rest[..end])), end),
            None => (Value::Literal, 0),
        };
    }
    if c == '@' || c == '*' {
        return (Value::Params, 1);
    }
    if let Some(v) = special(sh, c) {
        return (Value::Text(v), 1);
    }
    let n = name_part(rest);
    if n == 0 {
        return (Value::Literal, 0);
    }
    (Value::Text(sh.vars.get(rest[..n]).unwrap_or(Vec::new())), n)
}

// $(...) or $((...)), brackets and all.
fn bracketed(inout sh: Shell, s: [Tryte]) -> Vec[Tryte] {
    let end = s.len();
    if s[1] == '(' && s[end - 2] == ')' {
        let sum = expand_one(inout sh, s[2..(end - 2).max(2)]);
        return Vec::of(arith(inout sh.vars, sum[..])[..]);
    }
    substitute(inout sh, s[1..end - 1])
}

// ${...}: NAME, NAME:-WORD, NAME-WORD, NAME:=WORD, NAME=WORD, NAME:+WORD,
// NAME+WORD or #NAME.
fn braced(inout sh: Shell, inner: [Tryte]) -> Value {
    if inner.len() > 1 && inner[0] == '#' {
        let n = match lookup(sh, inner[1..]) {
            Some(v) => v.len(),
            None => 0,
        };
        return Value::Text(number(n));
    }
    let n = name_part(inner).max(inner.len().min(1)); // one, for ${?} and ${#}
    let name = inner[..n];
    if name.same("@") || name.same("*") {
        return Value::Params;
    }
    let value = lookup(sh, name);
    if n == inner.len() {
        return Value::Text(value.unwrap_or(Vec::new()));
    }
    let or_empty = inner[n] == ':' && n + 1 < inner.len();
    let op = if or_empty { n + 1 } else { n };
    let word = inner[op + 1..];
    let missing = value.is_none_or(fn(v) or_empty && v.is_empty());
    match inner[op] {
        '-' => if missing { return Value::Text(expand_one(inout sh, word)); },
        '=' => if missing {
            let v = expand_one(inout sh, word);
            if is_name(name) {
                sh.vars.set(name, v[..]);
            }
            return Value::Text(v);
        },
        '+' => {
            return Value::Text(if missing { Vec::new() } else { expand_one(inout sh, word) });
        }
        _ => return Value::Literal, // not a form the shell knows
    }
    Value::Text(value.unwrap_or(Vec::new()))
}

// A variable's value, or a special or positional parameter's.
fn lookup(sh: Shell, name: [Tryte]) -> Option[Vec[Tryte]] {
    if name.len() == 1 {
        if let Some(v) = special(sh, name[0]) {
            return Some(v);
        }
    }
    if name.len() > 0 && name.all(fn(c) is_digit(c)) {
        let k = parse_word(name)?;
        if k < 1 || k > sh.params.len() {
            return None;
        }
        return Some(Vec::of(sh.params[k - 1][..]));
    }
    sh.vars.get(name)
}

// $?, $$, $!, $#, $0 and $1 to $9.
fn special(sh: Shell, c: Tryte) -> Option[Vec[Tryte]] {
    if c >= '1' && c <= '9' {
        let k = (c - '1') as Word;
        return Some(if k < sh.params.len() { Vec::of(sh.params[k][..]) } else { Vec::new() });
    }
    match c {
        '?' => Some(number(sh.status)),
        '$' => Some(number(process::id())),
        '!' => Some(match sh.last_bg {
            Some(pid) => number(pid),
            None => Vec::new(),
        }),
        '#' => Some(number(sh.params.len())),
        '0' => Some(Vec::of(sh.arg0[..])),
        _ => None,
    }
}

// Where the = of a word as typed is, if it assigns a variable: NAME=VALUE.
pub fn assignment(word: [Tryte]) -> Option[Word] {
    let eq = word.position(fn(c) c == '=')?;
    if is_name(word[..eq]) { Some(eq) } else { None }
}
