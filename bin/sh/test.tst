// test EXPR, or [ EXPR ]: 0 if EXPR holds, 1 if not, 2 if it is not an
// expression. -e -f -d -s FILE: it exists, is a file, a directory, a file
// not empty; -z -n S: S is empty, not; S = T, S != T; N -eq M and -ne -lt
// -le -gt -ge, numbers; ! EXPR; EXPR -a EXPR, EXPR -o EXPR; a lone S: it
// is not empty.

use builtins::Args;
use layout::T_FILE;
use number::parse_dword;
use number::trim;
use shell::SYNTAX;
use shell::say;
use trystd::fs;
use trystd::fs::Stat;

pub fn test(args: Args) -> Word {
    let mut end = args.count();
    if args.at(0).same("[") {
        end -= 1;
        if end == 0 || !args.at(end).same("]") {
            say("[: no ] at the end");
            return SYNTAX;
        }
    }
    let mut t = Test { words: args.words[1..end], at: 0, bad: false };
    let holds = t.or();
    if t.bad || t.at != end - 1 {
        say("test: not an expression");
        return SYNTAX;
    }
    if holds { 0 } else { 1 }
}

struct Test { words: [Vec[Tryte]], at: Word, bad: bool }

impl Test {
    // Whether the word at hand is `w`.
    fn is(self, w: [Tryte]) -> bool {
        self.at < self.words.len() && self.words[self.at][..].same(w)
    }

    // How many words are left.
    fn left(self) -> Word { self.words.len() - self.at }

    // All of it is worked out, whichever side settles it: it is to be an
    // expression to its end.
    fn or(inout self) -> bool {
        let mut r = self.and();
        while self.is("-o") {
            self.at += 1;
            let also = self.and();
            r = r || also;
        }
        r
    }

    fn and(inout self) -> bool {
        let mut r = self.not();
        while self.is("-a") {
            self.at += 1;
            let also = self.not();
            r = r && also;
        }
        r
    }

    fn not(inout self) -> bool {
        if self.is("!") && self.left() > 1 {
            self.at += 1;
            return !self.not();
        }
        self.primary()
    }

    fn primary(inout self) -> bool {
        if self.left() == 0 {
            return false; // nothing: false
        }
        // An operator between two words, else one before a word, else a word.
        if self.left() > 2 {
            if let Some(r) = self.binary() {
                self.at += 3;
                return r;
            }
        }
        if self.left() > 1 {
            if let Some(r) = self.unary() {
                self.at += 2;
                return r;
            }
        }
        self.at += 1;
        !self.words[self.at - 1].is_empty()
    }

    fn binary(inout self) -> Option[bool] {
        let a = self.words[self.at][..];
        let op = self.words[self.at + 1][..];
        let b = self.words[self.at + 2][..];
        if op.same("=") || op.same("==") {
            return Some(a.same(b));
        }
        if op.same("!=") {
            return Some(!a.same(b));
        }
        let eq = op.same("-eq");
        let ne = op.same("-ne");
        let lt = op.same("-lt");
        let le = op.same("-le");
        let gt = op.same("-gt");
        if !(eq || ne || lt || le || gt || op.same("-ge")) {
            return None;
        }
        match (parse_dword(trim(a)), parse_dword(trim(b))) {
            (Some(x), Some(y)) => Some(if x == y {
                eq || !(ne || lt || gt)
            } else if x < y {
                ne || lt || le
            } else {
                ne || !(eq || lt || le)
            }),
            _ => {
                say("test: not a number");
                self.bad = true;
                Some(false)
            }
        }
    }

    fn unary(self) -> Option[bool] {
        let op = self.words[self.at][..];
        let b = self.words[self.at + 1][..];
        if op.len() != 2 || op[0] != '-' {
            return None;
        }
        match op[1] {
            'z' => Some(b.len() == 0),
            'n' => Some(b.len() > 0),
            'e' => Some(stat(b).is_some()),
            'f' => Some(stat(b).is_some_and(fn(s) s.kind == T_FILE)),
            'd' => Some(fs::is_dir(b)),
            's' => Some(stat(b).is_some_and(fn(s) s.size > 0)),
            _ => None,
        }
    }
}

fn stat(path: [Tryte]) -> Option[Stat] {
    match fs::stat(path) {
        Ok(s) => Some(s),
        Err(_) => None,
    }
}
