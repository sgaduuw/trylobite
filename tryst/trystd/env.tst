// The program's arguments and environment, as spawnw lays them out
// (include/layout.s, ARG_MAX and ENV_MAX). argv is the address of argc
// words, each the address of a string ended by a 0; the command as typed
// is argument 0. The environment is strings, each ended by a 0, one after
// the other, and an empty one after the last. Both live as long as the
// program does and nothing writes them again, which is why a view of one
// is sound.

use layout::E_INVAL;
use layout::SYS_ENVIRON;
use sys::length;
use sys::tst_sys;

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

// The environment of the programs this one starts, for one that changes
// it: the one it was started with, until the first `set` or `remove`. The
// kernel copies the block for each child, and is told of the new one while
// the old is still there. The block's last tryte is the empty string that
// ends it.
pub struct Environ { block: Vec[Tryte] }

impl Environ {
    // This program's own. An entry with no = gets one.
    pub fn new() -> Environ {
        let own = vars();
        let mut block: Vec[Tryte] = Vec::new();
        for i in 0..own.count() {
            let entry = own.at(i);
            add(inout block, entry[..name_length(entry)], value(entry));
        }
        block.push(0);
        Environ { block: block }
    }

    // None at all. That of this program goes to its children until the first
    // `set`, which is what tells the kernel.
    pub fn empty() -> Environ {
        Environ { block: Vec::of([0 as Tryte][..]) }
    }

    // Its entries, NAME=value, each ended by a 0.
    pub fn entries(self) -> [Tryte] from self { self.block[..self.block.len() - 1] }

    // A copy of what `name` is set to.
    pub fn get(self, name: [Tryte]) -> Option[Vec[Tryte]] {
        let mut at = 0;
        while at < self.entries().len() {
            let entry = entry_at(self.entries(), at);
            if entry[..name_length(entry)].same(name) {
                return Some(Vec::of(value(entry)));
            }
            at += entry.len() + 1;
        }
        None
    }

    // Give `name`, which has no = in it, the value `to`, where it is or else
    // at the end: E_INVAL for a 0 in either, and E_2BIG when it would pass
    // ENV_MAX. The environment is then as it was.
    pub fn set(inout self, name: [Tryte], to: [Tryte]) -> Result[(), Word] {
        if name.any(fn(t) t as Word == 0) || to.any(fn(t) t as Word == 0) {
            return Err(E_INVAL);
        }
        self.change(name, to, true)
    }

    // Take `name` out, if it is there.
    pub fn remove(inout self, name: [Tryte]) -> Result[(), Word] {
        self.change(name, "", false)
    }

    // The block again, with `name` set to `to` if `there`, else without it.
    fn change(inout self, name: [Tryte], to: [Tryte], there: bool) -> Result[(), Word] {
        let mut new: Vec[Tryte] = Vec::new();
        let mut left = there;
        let mut at = 0;
        while at < self.entries().len() {
            let entry = entry_at(self.entries(), at);
            if !entry[..name_length(entry)].same(name) {
                new.append(self.block[at..at + entry.len() + 1]);
            } else if left {
                add(inout new, name, to);
                left = false; // a name twice: the first is kept
            }
            at += entry.len() + 1;
        }
        if left {
            add(inout new, name, to);
        }
        new.push(0);
        // SAFETY: the kernel reads the block when a child starts: strings,
        // then an empty one, which stay where they are until the next change
        // or drop has told it of another block.
        let got = unsafe { tst_sys(SYS_ENVIRON, builtin::addr(new[0]) as Word, 0, 0, 0, 0) };
        if got < 0 {
            return Err(got);
        }
        self.block = new;
        Ok(())
    }
}

impl Drop for Environ {
    fn drop(inout self) {
        // SAFETY: the block this program started with, which lives as long as
        // it does. The kernel took it once, so it cannot refuse.
        unsafe { tst_sys(SYS_ENVIRON, tst_environ(), 0, 0, 0, 0) };
    }
}

fn entry_at(block: [Tryte], at: Word) -> [Tryte] from block {
    let end = block[at..].position(fn(t) t as Word == 0).unwrap_or(block.len() - at);
    block[at..at + end]
}

fn add(inout block: Vec[Tryte], name: [Tryte], to: [Tryte]) {
    block.append(name);
    block.push('=');
    block.append(to);
    block.push(0);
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
