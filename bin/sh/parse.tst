// Parsing: tokens into the commands they make, as POSIX's shell grammar
// has them, kept reasonable.
//
// A list is and-or lists separated by ; & or newlines, & running the
// one before it in the background. An and-or list is pipelines joined by
// && and ||; a pipeline is commands joined by |, perhaps after a !. A
// command is simple (assignments, words and redirections), compound
// (if, while, until, for, case, { list; } and ( list ), each perhaps
// with redirections after it), or a function's definition, NAME() and
// a compound command. The reserved words (if then elif else fi while
// until do done for in case esac { } !) count only unquoted, where a
// command's name could stand.
//
// The tokens in what comes out are places in the text (lex.tst), which
// whoever runs it needs beside it.

use lex::Kind;
use lex::Tok;
use vars::is_name;

// An and-or list, and whether & ends it. A list is a Vec of these.
pub struct Item {
    pub first: Pipeline,
    pub rest: Vec[Next],
    pub background: bool,
}

// A pipeline after another, and whether && (or else ||) comes before it.
pub struct Next { pub and: bool, pub pipeline: Pipeline }

pub struct Pipeline {
    // ! before it: its status is negated.
    pub bang: bool,
    pub cmds: Vec[Command],
}

pub struct Command {
    pub node: Node,
    // A simple command's redirections, or those after a compound one.
    pub redirs: Vec[Redirect],
}

#[derive(Copy, Clone)]
pub struct Redirect {
    pub how: Tok,
    // The file; for >&N, the same as `how`, whose text is N.
    pub target: Tok,
}

pub enum Node {
    // Assignments and words, in order: the assignments are the words
    // before the first that is not one.
    Simple(Vec[Tok]),
    // The if and elif arms, then else's body, empty without one.
    If(Vec[Arm], Vec[Item]),
    // while or until (true): the condition, then the body.
    Loop(bool, Vec[Item], Vec[Item]),
    // for NAME [in WORD...]: without in, the positional parameters.
    For(Tok, Option[Vec[Tok]], Vec[Item]),
    // case WORD in PATTERN|PATTERN) LIST ;; ... esac
    Case(Tok, Vec[Choice]),
    // { list; } or ( list ): run in the shell either way.
    Group(Vec[Item]),
    // NAME() COMMAND: the command's tokens, parsed again at each call.
    Function(Tok, Vec[Tok]),
}

pub struct Arm { pub cond: Vec[Item], pub body: Vec[Item] }

pub struct Choice { pub patterns: Vec[Tok], pub body: Vec[Item] }

// Why tokens do not make a command.
pub enum Error {
    // They end before the command does: more lines may finish it.
    Incomplete,
    // They cannot make one: the line of the token at fault, and what the
    // shell says.
    Syntax(Word, Vec[Tryte]),
}

pub struct Parser { src: [Tryte], toks: Vec[Tok], at: Word }

// Over the tokens of `src`.
pub fn parser(src: [Tryte], sink toks: Vec[Tok]) -> Parser from src {
    Parser { src: src, toks: toks, at: 0 }
}

impl Parser {
    fn peek(self) -> Option[Tok] { self.ahead(0) }

    fn ahead(self, n: Word) -> Option[Tok] {
        if self.at + n < self.toks.len() { Some(self.toks[self.at + n]) } else { None }
    }

    // Whether the next token, or the one `n` after it, is of `kind`.
    fn at_kind(self, kind: Kind) -> bool { self.ahead_kind(0, kind) }

    fn ahead_kind(self, n: Word, kind: Kind) -> bool {
        self.ahead(n).is_some_and(fn(t) t.kind == kind)
    }

    // Whether the next token is the reserved word `w`.
    fn at_word(self, w: [Tryte]) -> bool {
        self.at < self.toks.len() && self.toks[self.at].is(self.src, w)
    }

    // Whether it ends a list where a command's name would stand.
    fn at_end_word(self) -> bool {
        self.at_word("then") || self.at_word("elif") || self.at_word("else")
            || self.at_word("fi") || self.at_word("do") || self.at_word("done")
            || self.at_word("esac") || self.at_word("}")
    }

    // Go past the next token if it is of `kind`: whether it was.
    fn pass(inout self, kind: Kind) -> bool {
        let is = self.at_kind(kind);
        if is {
            self.at += 1;
        }
        is
    }

    fn pass_word(inout self, w: [Tryte]) -> bool {
        let is = self.at_word(w);
        if is {
            self.at += 1;
        }
        is
    }

    // The next token, which is to be a word, or the error.
    fn word(inout self) -> Result[Tok, Error] {
        if !self.pass(Kind::Word) {
            return Err(self.unexpected());
        }
        Ok(self.toks[self.at - 1])
    }

    // The error for the token at hand: incomplete at the end.
    fn unexpected(self) -> Error {
        let t = match self.peek() {
            None => return Error::Incomplete,
            Some(t) => t,
        };
        let mut said = Vec::of("unexpected ");
        match t.kind {
            Kind::Newline => said.append("end of line"),
            Kind::In | Kind::Out | Kind::Append | Kind::Dup => said.append("redirection"),
            _ => said.append(t.text(self.src)),
        }
        Error::Syntax(t.line, said)
    }

    fn newlines(inout self) {
        while self.pass(Kind::Newline) {}
    }

    fn expect(inout self, w: [Tryte]) -> Result[(), Error] {
        self.newlines();
        if self.pass_word(w) { Ok(()) } else { Err(self.unexpected()) }
    }

    // The next command line: and-or lists up to a newline, or the end.
    // None once the tokens are used up.
    pub fn next_line(inout self) -> Result[Option[Vec[Item]], Error] {
        self.newlines();
        if self.peek().is_none() {
            return Ok(None);
        }
        let list = self.list(true)?;
        if self.peek().is_some() && !self.at_kind(Kind::Newline) {
            return Err(self.unexpected());
        }
        Ok(Some(list))
    }

    // A list: up to a word that ends one, a ) or ;;, or with `line` a
    // newline.
    fn list(inout self, line: bool) -> Result[Vec[Item], Error] {
        let mut items: Vec[Item] = Vec::new();
        loop {
            if !line {
                self.newlines();
            }
            if self.at_list_end() || self.at_kind(Kind::Newline) {
                return Ok(items);
            }
            let mut item = self.and_or()?;
            item.background = self.at_kind(Kind::Amp);
            let parted = self.pass(Kind::Amp) || self.pass(Kind::Semi)
                || (!line && self.pass(Kind::Newline));
            items.push(item);
            if self.at_list_end() || self.at_kind(Kind::Newline) {
                continue;
            }
            // Another command, if something parts it from the last.
            let more = self.at_kind(Kind::Word) || self.at_kind(Kind::LParen)
                || self.peek().is_some_and(fn(t) t.kind.redirects());
            if !parted || !more {
                return Err(self.unexpected());
            }
        }
    }

    fn at_list_end(self) -> bool {
        self.peek().is_none() || self.at_kind(Kind::RParen) || self.at_kind(Kind::DSemi)
            || self.at_end_word()
    }

    fn and_or(inout self) -> Result[Item, Error] {
        let first = self.pipeline()?;
        let mut rest: Vec[Next] = Vec::new();
        loop {
            let and = self.pass(Kind::AndIf);
            if !and && !self.pass(Kind::OrIf) {
                return Ok(Item { first: first, rest: rest, background: false });
            }
            self.newlines();
            rest.push(Next { and: and, pipeline: self.pipeline()? });
        }
    }

    fn pipeline(inout self) -> Result[Pipeline, Error] {
        let bang = self.pass_word("!");
        let mut cmds: Vec[Command] = Vec::new();
        loop {
            cmds.push(self.command()?);
            if !self.pass(Kind::Pipe) {
                return Ok(Pipeline { bang: bang, cmds: cmds });
            }
            self.newlines();
        }
    }

    pub fn command(inout self) -> Result[Command, Error] {
        let node = if self.pass(Kind::LParen) {
            let list = self.list(false)?;
            if !self.pass(Kind::RParen) {
                return Err(self.unexpected());
            }
            Node::Group(list)
        } else if self.pass_word("{") {
            let list = self.body()?;
            self.expect("}")?;
            Node::Group(list)
        } else if self.pass_word("if") {
            self.if_rest()?
        } else if self.pass_word("while") {
            self.loop_rest(false)?
        } else if self.pass_word("until") {
            self.loop_rest(true)?
        } else if self.pass_word("for") {
            self.for_rest()?
        } else if self.pass_word("case") {
            self.case_rest()?
        } else if self.at_kind(Kind::Word) && self.ahead_kind(1, Kind::LParen)
            && self.ahead_kind(2, Kind::RParen) {
            return self.function();
        } else {
            return self.simple();
        };
        let mut redirs: Vec[Redirect] = Vec::new();
        while self.peek().is_some_and(fn(t) t.kind.redirects()) {
            redirs.push(self.redirect()?);
        }
        Ok(Command { node: node, redirs: redirs })
    }

    // The list inside a compound command, which must hold a command.
    fn body(inout self) -> Result[Vec[Item], Error] {
        let list = self.list(false)?;
        if list.is_empty() { Err(self.unexpected()) } else { Ok(list) }
    }

    // NAME() COMMAND
    fn function(inout self) -> Result[Command, Error] {
        let name = self.toks[self.at];
        // Of the reserved words, those that could be names and that `command`
        // has not taken already.
        if !is_name(name.text(self.src)) || self.at_end_word() || self.at_word("in") {
            return Err(self.unexpected());
        }
        self.at += 3;
        self.newlines();
        let start = self.at;
        let body = self.command()?;
        if let Node::Simple(_) = body.node {
            let said = "a function's body is a compound command";
            return Err(Error::Syntax(name.line, Vec::of(said)));
        }
        Ok(Command {
            node: Node::Function(name, Vec::of(self.toks[start..self.at])),
            redirs: Vec::new(),
        })
    }

    fn redirect(inout self) -> Result[Redirect, Error] {
        let t = self.toks[self.at];
        self.at += 1;
        if t.kind == Kind::Dup {
            if t.start == t.end {
                return Err(Error::Syntax(t.line, Vec::of(">& needs a descriptor, 0 to 2")));
            }
            return Ok(Redirect { how: t, target: t });
        }
        if self.peek().is_none() {
            return Err(Error::Incomplete);
        }
        if !self.pass(Kind::Word) {
            return Err(Error::Syntax(t.line, Vec::of("which file?")));
        }
        Ok(Redirect { how: t, target: self.toks[self.at - 1] })
    }

    fn simple(inout self) -> Result[Command, Error] {
        let mut words: Vec[Tok] = Vec::new();
        let mut redirs: Vec[Redirect] = Vec::new();
        while let Some(t) = self.peek() {
            if t.kind.redirects() {
                redirs.push(self.redirect()?);
            } else if t.kind == Kind::Word {
                words.push(t);
                self.at += 1;
            } else {
                break;
            }
        }
        if words.is_empty() && redirs.is_empty() {
            return Err(self.unexpected());
        }
        Ok(Command { node: Node::Simple(words), redirs: redirs })
    }

    // Each of these is after the word that starts it.

    fn if_rest(inout self) -> Result[Node, Error] {
        let mut arms: Vec[Arm] = Vec::new();
        loop {
            let cond = self.body()?;
            self.expect("then")?;
            arms.push(Arm { cond: cond, body: self.body()? });
            if !self.pass_word("elif") {
                break;
            }
        }
        let other = if self.pass_word("else") { self.body()? } else { Vec::new() };
        self.expect("fi")?;
        Ok(Node::If(arms, other))
    }

    fn loop_rest(inout self, until: bool) -> Result[Node, Error] {
        let cond = self.body()?;
        Ok(Node::Loop(until, cond, self.do_body()?))
    }

    fn do_body(inout self) -> Result[Vec[Item], Error] {
        self.expect("do")?;
        let body = self.body()?;
        self.expect("done")?;
        Ok(body)
    }

    fn for_rest(inout self) -> Result[Node, Error] {
        if self.at_kind(Kind::Word) && !is_name(self.toks[self.at].text(self.src)) {
            return Err(self.unexpected());
        }
        let name = self.word()?;
        // An optional ; or newlines, then in WORDS, or do.
        self.pass(Kind::Semi);
        self.newlines();
        let mut words: Option[Vec[Tok]] = None;
        if self.pass_word("in") {
            let mut list: Vec[Tok] = Vec::new();
            while self.at_kind(Kind::Word) {
                list.push(self.word()?);
            }
            if !self.pass(Kind::Semi) && !self.pass(Kind::Newline) {
                return Err(self.unexpected());
            }
            words = Some(list);
        }
        Ok(Node::For(name, words, self.do_body()?))
    }

    fn case_rest(inout self) -> Result[Node, Error] {
        let word = self.word()?;
        self.expect("in")?;
        let mut choices: Vec[Choice] = Vec::new();
        loop {
            self.newlines();
            if self.pass_word("esac") {
                return Ok(Node::Case(word, choices));
            }
            self.pass(Kind::LParen);
            let mut patterns: Vec[Tok] = Vec::new();
            loop {
                patterns.push(self.word()?);
                if self.pass(Kind::RParen) {
                    break;
                }
                if !self.pass(Kind::Pipe) {
                    return Err(self.unexpected());
                }
            }
            choices.push(Choice { patterns: patterns, body: self.list(false)? });
            self.newlines();
            if !self.pass(Kind::DSemi) && !self.at_word("esac") {
                return Err(self.unexpected());
            }
        }
    }
}
