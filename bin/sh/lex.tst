// Lexing: text into words and operators.
//
// A word is characters up to an unquoted blank, newline or operator
// character (| & ; < > ( )). The operators are | || & && ; ;; ( ) and
// the redirections < > >> and >&N, which a single digit just before
// them (2> errors) makes about that descriptor. A newline is a token of
// its own, since it ends a command as ; does. A # starting a word, and
// all after it on its line, is a comment.
//
// A word keeps its quotes, backslashes and $ as typed: what they mean
// is worked out when the command runs (expand.tst), since a variable's
// value can change between lexing and running. The lexer only finds where
// each ends: in '...' every character is itself, in "..." too but that \
// keeps the character after it inside, and elsewhere \ keeps the next
// character in the word (and a \ before a newline joins the lines).
// ${...}, $(...) and $((...)) are part of the word whatever they hold, to
// the bracket that closes them.
//
// A token is a place in the text, not a copy of it, so what the parser
// makes of it goes with that text wherever it goes.

#[derive(Copy, Clone, Eq)]
pub enum Kind {
    Word,
    Newline,
    Pipe,   // |
    OrIf,   // ||
    Amp,    // &
    AndIf,  // &&
    Semi,   // ;
    DSemi,  // ;;
    LParen,
    RParen,
    // Redirections, of the token's fd.
    In,     // <
    Out,    // >
    Append, // >>
    Dup,    // >&N or <&N, a copy of descriptor N: the token's text is N
}

impl Kind {
    pub fn redirects(self) -> bool {
        match self {
            Kind::In | Kind::Out | Kind::Append | Kind::Dup => true,
            _ => false,
        }
    }
}

#[derive(Copy, Clone)]
pub struct Tok {
    pub kind: Kind,
    // Where it is in the text.
    pub start: Word,
    pub end: Word,
    // Spaces before it, so that `write` can give its text back as typed.
    pub gap: Word,
    // A redirection's descriptor.
    pub fd: Word,
    // The line it is on, from 1, for errors in scripts.
    pub line: Word,
}

impl Tok {
    // Its characters as typed, quotes and all, in the text it came from.
    pub fn text(self, src: [Tryte]) -> [Tryte] from src { src[self.start..self.end] }

    // Whether this is the plain word `w`: unquoted, so a reserved word
    // where one may stand.
    pub fn is(self, src: [Tryte], w: [Tryte]) -> bool {
        self.kind == Kind::Word && self.text(src).same(w)
    }
}

// src[i], or 0 past its end.
pub fn at(src: [Tryte], i: Word) -> Tryte {
    if i < src.len() { src[i] } else { 0 }
}

pub fn is_digit(c: Tryte) -> bool { c >= '0' && c <= '9' }

// Whether `c` ends a word, unquoted.
fn ends_word(c: Tryte) -> bool {
    match c {
        ' ' | '\t' | '\n' | '|' | '&' | ';' | '<' | '>' | '(' | ')' => true,
        _ => false,
    }
}

// The tokens of `src`; None if a quote, or a ${, $( or $((, is not closed,
// which more lines may do.
pub fn lex(src: [Tryte]) -> Option[Vec[Tok]] {
    let mut toks: Vec[Tok] = Vec::new();
    let mut i = 0;
    let mut line = 1;
    loop {
        let mut gap = 0;
        loop {
            if at(src, i) == ' ' || at(src, i) == '\t' {
                gap += 1;
                i += 1;
            } else if at(src, i) == '\\' && at(src, i + 1) == '\n' {
                i += 2; // a \ ending a line joins it to the next
                line += 1;
            } else {
                break;
            }
        }
        if i >= src.len() {
            return Some(toks);
        }
        if src[i] == '#' {
            while i < src.len() && src[i] != '\n' {
                i += 1;
            }
            continue;
        }
        let mut t = Tok { kind: Kind::Word, start: i, end: i, gap: gap, fd: -1, line: line };
        // A digit before < or > names the descriptor it redirects.
        if is_digit(src[i]) && (at(src, i + 1) == '<' || at(src, i + 1) == '>') {
            t.fd = (src[i] - '0') as Word;
            i += 1;
        }
        let op = src[i];
        let (kind, len) = operator(op, at(src, i + 1));
        t.kind = kind;
        i += len;
        t.end = i;
        match kind {
            Kind::Word => {
                i = word_end(src, i)?;
                t.end = i;
                line += src[t.start..i].count(fn(c) c == '\n');
            }
            Kind::Newline => line += 1,
            Kind::Dup => {
                t.start = i;
                if is_digit(at(src, i)) {
                    i += 1;
                }
                t.end = i;
            }
            _ => {}
        }
        if kind.redirects() && t.fd < 0 {
            // < is standard input's, > and >> are standard output's.
            t.fd = if op == '<' { 0 } else { 1 };
        }
        toks.push(t);
    }
}

// The operator that starts with `c`, `next` after it, and its length: a
// Word, of none, if it is no operator.
fn operator(c: Tryte, next: Tryte) -> (Kind, Word) {
    match c {
        '\n' => (Kind::Newline, 1),
        '|' => if next == '|' { (Kind::OrIf, 2) } else { (Kind::Pipe, 1) },
        '&' => if next == '&' { (Kind::AndIf, 2) } else { (Kind::Amp, 1) },
        ';' => if next == ';' { (Kind::DSemi, 2) } else { (Kind::Semi, 1) },
        '(' => (Kind::LParen, 1),
        ')' => (Kind::RParen, 1),
        '<' => if next == '&' { (Kind::Dup, 2) } else { (Kind::In, 1) },
        '>' => match next {
            '&' => (Kind::Dup, 2),
            '>' => (Kind::Append, 2),
            _ => (Kind::Out, 1),
        },
        _ => (Kind::Word, 0),
    }
}

// Where the word starting at `start` ends, past its last character.
fn word_end(src: [Tryte], start: Word) -> Option[Word] {
    let mut i = start;
    let mut quote: Tryte = 0;
    while i < src.len() {
        let c = src[i];
        if quote == '\'' {
            if c == '\'' {
                quote = 0;
            }
        } else if quote == 0 && ends_word(c) {
            break;
        } else if c == '\\' {
            i += 1; // the next character, if any, is kept
        } else if c == '"' {
            quote = if quote == '"' { 0 } else { c };
        } else if c == '\'' && quote == 0 {
            quote = c;
        } else if c == '$' && (at(src, i + 1) == '{' || at(src, i + 1) == '(') {
            i = closing(src, i + 1)?;
            continue;
        }
        i += 1;
    }
    if quote != 0 { None } else { Some(i.min(src.len())) }
}

// Past the bracket that closes the { or ( at `open`, skipping what is
// quoted or nested inside.
pub fn closing(src: [Tryte], open: Word) -> Option[Word] {
    let o = src[open];
    let close: Tryte = if o == '{' { '}' } else { ')' };
    let mut depth = 0;
    let mut quote: Tryte = 0;
    let mut i = open;
    while i < src.len() {
        let c = src[i];
        i += 1;
        if quote == '\'' {
            if c == '\'' {
                quote = 0;
            }
        } else if c == '\\' {
            i += 1;
        } else if c == '"' {
            quote = if quote == '"' { 0 } else { c };
        } else if quote != 0 {
            continue;
        } else if c == '\'' {
            quote = c;
        } else if c == o {
            depth += 1;
        } else if c == close {
            depth -= 1;
            if depth == 0 {
                return Some(i);
            }
        }
    }
    None
}
