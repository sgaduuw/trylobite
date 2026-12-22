// spin: loop forever without a system call, a runaway to try Ctrl-C
// on. Only the timer takes the hart away from it.

pub fn run(argc: Word, argv: Word) -> Word {
    loop {}
}
