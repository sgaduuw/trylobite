// The program's arguments and environment, as spawnw lays them out
// (include/layout.s, ARG_MAX and ENV_MAX). argv is the address of argc
// words, each the address of a string ended by a 0; the command as typed
// is argument 0. The environment is NAME=value strings, each ended by a
// 0, one after the other, and an empty one after the last.

// lib/tryst-start.s: the environment's address.
extern fn tst_environ() -> Word;

pub struct Args { argv: Word, pub count: Word }

// The arguments `run` was called with.
pub fn args(argc: Word, argv: Word) -> Args {
    Args { argv: argv, count: argc }
}

impl Args {
    // Argument `i`'s address: a string ended by a 0, which lives as long
    // as the program does.
    pub fn at(self, i: Word) -> Word {
        assert(i >= 0 && i < self.count);
        // SAFETY: i is below argc, and argv is argc words the kernel wrote
        // above the stack, which nothing writes again.
        unsafe { *((self.argv + i * 3) as *const Word) }
    }
}

// Tryte `i` of the string at `s`, which must be an argument's or one of
// the environment's, or another ended by a 0, with `i` no further than
// that 0.
pub fn tryte(s: Word, i: Word) -> Tryte {
    // SAFETY: the caller's promise above: inside a string.
    unsafe { *((s + i) as *const Tryte) }
}

// How many trytes the string at `s` has before its 0.
pub fn length(s: Word) -> Word {
    let mut n = 0;
    while tryte(s, n) as Word != 0 {
        n += 1;
    }
    n
}

// Whether the string at `s` is `text`, which has no 0 in it.
pub fn is(s: Word, text: [Tryte]) -> bool {
    for i in 0..text.len() {
        // The string's 0 differs from every tryte of text, so this stops
        // there at the latest.
        if tryte(s, i) != text[i] {
            return false;
        }
    }
    tryte(s, text.len()) as Word == 0
}

// The string at `s` as a number of one to `most` digits in `base`, at
// most 10. The caller's `most` keeps it within a word.
pub fn number(s: Word, base: Word, most: Word) -> Option[Word] {
    let len = length(s);
    if len == 0 || len > most {
        return None;
    }
    let mut n = 0;
    for i in 0..len {
        let digit = tryte(s, i) as Word - '0' as Word;
        if digit < 0 || digit >= base {
            return None;
        }
        n = n * base + digit;
    }
    Some(n)
}

// The environment's first string: NAME=value, or an empty one at its end.
pub fn first_var() -> Word {
    // SAFETY: it only reads the word the start code kept.
    unsafe { tst_environ() }
}

// The string after `entry`, one of the environment's that is not empty.
pub fn next_var(entry: Word) -> Word {
    entry + length(entry) + 1
}

// The value of the variable whose name is the string at `name`: the first
// of that name, and empty for one with no =.
pub fn var(name: Word) -> Option[Word] {
    let mut entry = first_var();
    while tryte(entry, 0) as Word != 0 {
        match value_if(entry, name) {
            Some(v) => return Some(v),
            None => {}
        }
        entry = next_var(entry);
    }
    None
}

// The value in `entry`, if its name, all before its first =, is `name`.
fn value_if(entry: Word, name: Word) -> Option[Word] {
    let mut i = 0;
    loop {
        let e = tryte(entry, i);
        let c = tryte(name, i);
        if e == '=' || e as Word == 0 {
            if c as Word != 0 {
                return None;
            }
            return Some(if e == '=' { entry + i + 1 } else { entry + i });
        }
        if c != e {
            return None;
        }
        i += 1;
    }
}
