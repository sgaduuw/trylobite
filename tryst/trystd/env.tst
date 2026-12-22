// The program's arguments, as spawnw lays them out (include/layout.s,
// ARG_MAX): argv is the address of argc words, each the address of a
// string ended by a 0. The command as typed is argument 0.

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

// Tryte `i` of the string at `s`, which must be one `at` gave, with `i`
// no further than its 0.
pub fn tryte(s: Word, i: Word) -> Tryte {
    // SAFETY: the caller's promise above: inside an argument's string.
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
