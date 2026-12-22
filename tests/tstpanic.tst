// tstpanic: read past an array's end, by as many as it has arguments, so
// that the program panics (tests/test_tryst_programs.py).

pub fn run(argc: Word, argv: Word) -> Word {
    let few: [Word; 1] = [0];
    few[argc]
}
