// Arithmetic, $((SUM)): whole numbers of a double word (54 trits, about
// ±2.9 × 10^25) with C's operators and precedence: unary - + ! ~, then
// * / %, + -, << >>, < <= > >=, == !=, &, ^, |, &&, ||, and
// parentheses. The trit operators work on trits, not bits (#223): & |
// and ^ are Kleene AND, OR and exclusive or trit by trit, ~ is Kleene
// NOT (negation), and << >> shift by trits, so 7 << 2 is 63
// (docs/kernel.md, The shell). A name is its variable's value, read as
// a number, 0 if it is unset or empty; NAME = SUM sets it. Division by
// 0 is an error, and so is anything that is not a sum: the shell says
// so and the value is 0.

use lex::at;
use lex::is_digit;
use number::parse_dword;
use number::trim;
use trystd::io::Out;
use trystd::io::STDERR;
use vars::Vars;
use vars::name_part;
use vars::starts_name;

// A double word's trits: a shift by as many or more leaves nothing.
const TRITS: DWord = 54;

// Where the reading is in the sum's text, and the first thing wrong with
// it: empty while it is all right.
struct Sum { text: [Tryte], at: Word, wrong: Vec[Tryte] }

// The value of `text`, its $ expansions done already, in decimal.
pub fn arith(inout vars: Vars, text: [Tryte]) -> String {
    let mut s = Sum { text: text, at: 0, wrong: Vec::new() };
    let v = assign(inout vars, inout s);
    s.blanks();
    if s.at < text.len() {
        s.fault("not a sum");
    }
    if s.wrong.is_empty() {
        return format("{}", v);
    }
    let mut o = Out::to(STDERR);
    write(inout o, "sh: $(({})): {}", text, s.wrong[..]);
    let _ = o.line();
    String::of("0")
}

// NAME = SUM, or a sum.
fn assign(inout vars: Vars, inout s: Sum) -> DWord {
    s.blanks();
    let start = s.at;
    let end = start + s.name();
    s.at = end;
    s.blanks();
    if end > start && s.peek() == '=' && at(s.text, s.at + 1) != '=' {
        s.at += 1;
        let v = assign(inout vars, inout s);
        vars.set(s.text[start..end], format("{}", v)[..]);
        return v;
    }
    s.at = start;
    binary(inout vars, inout s, 1)
}

// Operators of precedence `least` and above, left to right. && and || work
// out both their sides, assignments and all.
fn binary(inout vars: Vars, inout s: Sum, least: Word) -> DWord {
    let mut left = unary(inout vars, inout s);
    loop {
        s.blanks();
        let op = s.peek();
        let (rank, len) = operator(op, at(s.text, s.at + 1));
        if rank < least {
            return left;
        }
        let second: Tryte = if len == 2 { s.text[s.at + 1] } else { 0 };
        s.at += len;
        let right = binary(inout vars, inout s, rank + 1);
        left = match (op, second) {
            ('*', _) => left * right,
            ('/', _) | ('%', _) => {
                if right == 0 {
                    s.fault("division by 0");
                    0
                } else if op == '/' {
                    left / right
                } else {
                    left % right
                }
            }
            ('+', _) => left + right,
            ('-', _) => left - right,
            ('<', '<') => shift(left, right),
            ('>', '>') => shift(left, -right),
            ('<', '=') => truth(left <= right),
            ('<', _) => truth(left < right),
            ('>', '=') => truth(left >= right),
            ('>', _) => truth(left > right),
            ('=', _) => truth(left == right),
            ('!', _) => truth(left != right),
            ('&', '&') => truth(left != 0 && right != 0),
            ('&', _) => left & right,
            // Kleene exclusive or: either, and not both.
            ('^', _) => (left | right) & -(left & right),
            ('|', '|') => truth(left != 0 || right != 0),
            _ => left | right,
        };
    }
}

// The precedence and length of the binary operator that starts with `c`,
// `next` after it: 0 and 0 for none.
fn operator(c: Tryte, next: Tryte) -> (Word, Word) {
    match (c, next) {
        ('|', '|') => (1, 2),
        ('&', '&') => (2, 2),
        ('|', _) => (3, 1),
        ('^', _) => (4, 1),
        ('&', _) => (5, 1),
        ('=', '=') | ('!', '=') => (6, 2),
        ('<', '=') | ('>', '=') => (7, 2),
        ('<', '<') | ('>', '>') => (8, 2),
        ('<', _) | ('>', _) => (7, 1),
        ('+', _) | ('-', _) => (9, 1),
        ('*', _) | ('/', _) | ('%', _) => (10, 1),
        _ => (0, 0),
    }
}

fn unary(inout vars: Vars, inout s: Sum) -> DWord {
    s.blanks();
    let c = s.peek();
    match c {
        // Kleene NOT negates each trit, and so the number.
        '-' | '~' => {
            s.at += 1;
            return -unary(inout vars, inout s);
        }
        '+' => {
            s.at += 1;
            return unary(inout vars, inout s);
        }
        '!' => {
            s.at += 1;
            return truth(unary(inout vars, inout s) == 0);
        }
        '(' => {
            s.at += 1;
            let v = assign(inout vars, inout s);
            s.blanks();
            if s.peek() == ')' {
                s.at += 1;
            } else {
                s.fault("a ( is not closed");
            }
            return v;
        }
        _ => {}
    }
    if is_digit(c) {
        let mut v: DWord = 0;
        while is_digit(s.peek()) {
            v = v * 10 + (s.peek() - '0') as DWord;
            s.at += 1;
        }
        return v;
    }
    let n = s.name();
    if n == 0 {
        s.fault("not a sum");
        return 0;
    }
    let held = vars.get(s.text[s.at..s.at + n]).unwrap_or(Vec::new());
    s.at += n;
    let value = trim(held[..]);
    if value.len() == 0 {
        return 0;
    }
    match parse_dword(value) {
        Some(v) => v,
        None => {
            s.fault("a variable is not a number");
            0
        }
    }
}

// 1 for true, 0 for false, as C's comparisons give.
fn truth(b: bool) -> DWord {
    if b { 1 } else { 0 }
}

// `v` shifted left by `n` trits, right for a negative `n`.
fn shift(v: DWord, n: DWord) -> DWord {
    v << (n.max(-TRITS).min(TRITS) as Word)
}

impl Sum {
    fn peek(self) -> Tryte { at(self.text, self.at) }

    fn blanks(inout self) {
        while self.peek() == ' ' || self.peek() == '\t' || self.peek() == '\n' {
            self.at += 1;
        }
    }

    // How long the name here is, 0 for none.
    fn name(self) -> Word {
        if starts_name(self.peek()) { name_part(self.text[self.at..]) } else { 0 }
    }

    // Keep the first thing found wrong.
    fn fault(inout self, why: [Tryte]) {
        if self.wrong.is_empty() {
            self.wrong.append(why);
        }
    }
}
