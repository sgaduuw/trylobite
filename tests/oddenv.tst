// oddenv [NAME]...: run printenv with these arguments in an environment
// no shell makes, for tests/test_tryst_programs.py: a name with no =, an
// empty name, and a name twice. Exit as printenv does.

use layout::SYS_ENVIRON;
use trystd::env;
use trystd::process;
use trystd::process::End;

// lib/tryst-sys.s.
extern fn tst_sys(n: Word, a: Word, b: Word, c: Word, d: Word, e: Word) -> Word;

pub fn run(argc: Word, argv: Word) -> Word {
    let block = "A\0=x\0B=1\0B=2\0\0";
    // SAFETY: the kernel reads the block now and at each spawn, and it is a
    // string of the program's own, there as long as the program is.
    let set = unsafe { tst_sys(SYS_ENVIRON, builtin::addr(block[0]) as Word, 0, 0, 0, 0) };
    assert(set == 0);
    let args = env::args(argc, argv);
    let mut command = String::of("/bin/printenv\0");
    for i in 1..args.count() {
        command.append(args.at(i));
        command.push(0);
    }
    match process::wait(process::start(command[..]).unwrap(), false) {
        Ok(End::Exited(code)) => code,
        _ => 1,
    }
}
