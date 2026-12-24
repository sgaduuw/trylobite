// /etc/init's text, taken a piece at a time. Each line of it says one
// thing:
//
//   pipe                     start this server, by the name it registers
//   /bin/x ARGS              start this program, with these arguments,
//                            words split at spaces
//   device NAME /bin/x ARGS  start this program, which serves /dev/NAME
//   login                    the console runs /bin/login, not the shell
//
// An empty line, or one that starts with #, says nothing. Only the words of
// lines that say something are kept, so the file may have any amount of
// comment.

pub const MOST: Word = 729; // trytes of words, and the 0 after each

// What a line says. A Word is where in `text` a word starts.
#[derive(Copy, Clone, Eq)]
pub enum Said {
    Nothing,
    Server(Word),
    Program { args: Word, n: Word, device: Option[Word] },
    NoDevice, // a device line without a name, or a path after it
    Login,
    TooLong(Word), // no room for this line's words: take no more
}

enum At { Start, Comment, Words }

pub struct Table {
    // The words, each ended by a 0, as the arguments of a program are
    // (FS_SPAWN), and one 0 more, for a word cut short at the end.
    pub text: [Tryte; MOST + 1],
    end: Word, // of the words
    line: Word, // where this line's start
    at: At, // where in a line the next code point is
}

impl Table {
    pub fn new() -> Table {
        Table { text: [0; MOST + 1], end: 0, line: 0, at: At::Start }
    }

    // Take `piece` of the file from `next` on, as far as the end of a line
    // that says something: that, or Nothing at the end of the piece.
    pub fn take(inout self, piece: [Tryte], inout next: Word) -> Said {
        while next < piece.len() {
            let code = piece[next];
            next += 1;
            match self.at {
                At::Start => {
                    if code == ' ' || code == '\n' {
                        continue;
                    }
                    if code == '#' {
                        self.at = At::Comment;
                        continue;
                    }
                    self.at = At::Words;
                    self.line = self.end;
                },
                At::Comment => {
                    if code == '\n' {
                        self.at = At::Start;
                    }
                    continue;
                },
                At::Words => {
                    if code == '\n' {
                        self.at = At::Start;
                        return self.line_said();
                    }
                    if code == ' ' && self.text[self.end - 1] == 0 {
                        continue; // one space ends a word; more say nothing
                    }
                },
            }
            if self.end >= MOST - 1 { // room for this and a 0 after
                return Said::TooLong(self.line);
            }
            self.put(if code == ' ' { 0 } else { code });
        }
        Said::Nothing
    }

    // The word at `at`, and all after it.
    pub fn word(self, at: Word) -> [Tryte] from self {
        self.text[at..]
    }

    // Whether the word at `at` is `name`, which ends with a 0 too.
    pub fn is(self, at: Word, name: [Tryte]) -> bool {
        let mut k = 0;
        while self.text[at + k] == name[k] {
            if name[k] == 0 {
                return true;
            }
            k += 1;
        }
        false
    }

    fn put(inout self, code: Tryte) {
        self.text[self.end] = code;
        self.end += 1;
    }

    fn line_said(inout self) -> Said {
        if self.text[self.end - 1] != 0 {
            self.put(0);
        }
        let first = self.line;
        if self.text[first] == '/' {
            return Said::Program { args: first, n: self.end - first, device: None };
        }
        if self.is(first, "device\0") {
            let name = self.after(first);
            let path = self.after(name);
            if self.text[path] != '/' { // 0 if there is none
                return Said::NoDevice;
            }
            return Said::Program { args: path, n: self.end - path, device: Some(name) };
        }
        if self.is(first, "login\0") { Said::Login } else { Said::Server(first) }
    }

    // Where the word after the one at `at` starts: the end if there is
    // none.
    fn after(self, at: Word) -> Word {
        let mut next = at;
        while next < self.end {
            next += 1;
            if self.text[next - 1] == 0 {
                break;
            }
        }
        next
    }
}

// What the first line of `text` that says something says.
fn taken(inout table: Table, text: [Tryte]) -> Said {
    let mut next = 0;
    table.take(text, inout next)
}

#[test]
fn a_line_says_one_thing() {
    let mut t = Table::new();
    assert(taken(inout t, "pipe\n") == Said::Server(0));
    assert(t.is(0, "pipe\0") && !t.is(0, "pip\0") && !t.is(0, "pipes\0"));
    let said = taken(inout t, "/bin/x  a b \n");
    assert(said == Said::Program { args: 5, n: 11, device: None });
    assert(t.text[5..16].same("/bin/x\0a\0b\0"));
    let said = taken(inout t, " device null /n\n");
    assert(said == Said::Program { args: 28, n: 3, device: Some(23) });
    assert(t.text[16..31].same("device\0null\0/n\0"));
    assert(taken(inout t, "login\n") == Said::Login);
    // A word that starts as another does is a server's name.
    assert(taken(inout t, "logins\n") == Said::Server(37));
    assert(taken(inout t, "devices x /n\n") == Said::Server(44));
}

#[test]
fn a_device_needs_a_name_and_a_path() {
    let mut t = Table::new();
    assert(taken(inout t, "device\n") == Said::NoDevice);
    assert(taken(inout t, "device \n") == Said::NoDevice);
    assert(taken(inout t, "device null\n") == Said::NoDevice);
    assert(taken(inout t, "device null bin/x\n") == Said::NoDevice);
    assert(taken(inout t, "device n /x\n") != Said::NoDevice);
}

#[test]
fn an_empty_line_or_a_comment_says_nothing_and_keeps_nothing() {
    let mut t = Table::new();
    assert(taken(inout t, "\n\n   \n# pipe\n  # /bin/x\n") == Said::Nothing);
    assert_eq(t.end, 0);
    assert(taken(inout t, "a #b\n") == Said::Server(0)); // not at its start
    assert(t.text[..5].same("a\0#b\0"));
}

// The same is said wherever the file is cut in pieces, and each line of a
// piece in turn.
#[test]
fn a_file_may_be_cut_anywhere() {
    let text = "# a\npipe\n\ndevice n  /x y\n /z\n";
    for size in 1..text.len() + 1 {
        let mut t = Table::new();
        let mut lines = 0;
        let mut start = 0;
        while start < text.len() {
            let piece = text[start..(start + size).min(text.len())];
            let mut next = 0;
            loop {
                let said = t.take(piece, inout next);
                if said == Said::Nothing {
                    break;
                }
                assert(said == match lines {
                    0 => Said::Server(0),
                    1 => Said::Program { args: 14, n: 5, device: Some(12) },
                    _ => Said::Program { args: 19, n: 3, device: None },
                });
                lines += 1;
            }
            assert_eq(next, piece.len());
            start += piece.len();
        }
        assert_eq(lines, 3);
    }
}

// The words may fill the table to its last tryte, and no further.
#[test]
fn words_fill_the_table_and_no_more() {
    for extra in 0..2 {
        let mut t = Table::new();
        for k in 0..MOST - 9 {
            assert(taken(inout t, "a") == Said::Nothing);
        }
        assert(taken(inout t, "\n") == Said::Server(0));
        assert_eq(t.end, MOST - 8);
        assert(taken(inout t, "///////") == Said::Nothing);
        if extra == 0 {
            let said = taken(inout t, "\n");
            assert(said == Said::Program { args: MOST - 8, n: 8, device: None });
            assert_eq(t.end, MOST);
            // With no room at all, the line left out has no word to name it.
            assert(taken(inout t, "b") == Said::TooLong(MOST));
            assert_eq(t.text[MOST], 0);
        } else {
            assert(taken(inout t, "/") == Said::TooLong(MOST - 8));
            assert(t.word(MOST - 8).same("///////\0\0"));
        }
    }
}
