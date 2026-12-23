// The program's arguments and environment, as spawnw lays them out
// (include/layout.s, ARG_MAX and ENV_MAX). argv is the address of argc
// words, each the address of a string ended by a 0; the command as typed
// is argument 0. The environment is strings, each ended by a 0, one after
// the other, and an empty one after the last. Both live as long as the
// program does and nothing writes them again, which is why a view of one
// is sound.

use sys::length;

// lib/tryst-start.s: the environment's address.
extern fn tst_environ() -> Word;

pub struct Args { argv: Word, n: Word }

// The arguments `run` was called with: argc and argv are to be its own,
// as nothing here can check them. Tryst has no `unsafe fn` to say so.
pub fn args(argc: Word, argv: Word) -> Args {
    Args { argv: argv, n: argc }
}

impl Args {
    pub fn count(self) -> Word { self.n }

    // Argument `i`, without its 0.
    pub fn at(self, i: Word) -> [Tryte] from self {
        assert(i >= 0 && i < self.n);
        // SAFETY: i is below argc, and argv, as `args` was given it, is argc
        // words the kernel wrote, each the address of a string.
        unsafe {
            let s = *((self.argv + i * 3) as *const Word);
            builtin::slice(s as *const Tryte, length(s))
        }
    }
}

// The environment's entries, each NAME=value as the shell makes them,
// though a program may have started this one with others.
pub struct Vars { first: Word, n: Word }

pub fn vars() -> Vars {
    // SAFETY: it only reads the word the start code kept.
    let first = unsafe { tst_environ() };
    let mut count = 0;
    let mut s = first;
    loop {
        let n = length(s);
        if n == 0 {
            return Vars { first: first, n: count };
        }
        s += n + 1;
        count += 1;
    }
}

impl Vars {
    pub fn count(self) -> Word { self.n }

    // Entry `i`. It walks there from the first: an environment is short.
    pub fn at(self, i: Word) -> [Tryte] from self {
        assert(i >= 0 && i < self.n);
        let mut s = self.first;
        for k in 0..i {
            s += length(s) + 1;
        }
        // SAFETY: s is where entry i starts, as `vars` counted them.
        unsafe { builtin::slice(s as *const Tryte, length(s)) }
    }

    // The first entry whose name, all before its first =, is `name`.
    pub fn find(self, name: [Tryte]) -> Option[Word] {
        for i in 0..self.n {
            let entry = self.at(i);
            if entry[..name_length(entry)].same(name) {
                return Some(i);
            }
        }
        None
    }
}

fn name_length(entry: [Tryte]) -> Word {
    entry.position(fn(t) t == '=').unwrap_or(entry.len())
}

// What `entry` has after its first =: empty for one with none.
pub fn value(entry: [Tryte]) -> [Tryte] from entry {
    entry[(name_length(entry) + 1).min(entry.len())..]
}

// `s` as a number of one to `most` digits in `base`, at most 10. The
// caller's `most` keeps it within a word.
pub fn number(s: [Tryte], base: Word, most: Word) -> Option[Word] {
    if s.len() == 0 || s.len() > most {
        return None;
    }
    let mut n = 0;
    for t in s {
        let digit = t as Word - '0' as Word;
        if digit < 0 || digit >= base {
            return None;
        }
        n = n * base + digit;
    }
    Some(n)
}
