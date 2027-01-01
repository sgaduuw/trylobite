// asm FILE -o OUT: assemble FILE, detrytus assembly, into the program OUT,
// which can be run. Exit with 0, or with 1 if anything fails (said on
// standard error), or as any program does that runs out of memory; OUT is
// then as it was. What is wrong with the source is
// said as `detrytus asm` says it, whose assembler this is (tryst/asm in the
// detrytus repository).

mod disk;
mod program;

use disk::Disk;
use layout::E_NOENT;
use layout::UMASK_MAX;
use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;
use trystd::process;

// Write `all` to a file beside `out` and give it that name, so that `out`
// is never half a program.
fn replace(out: [Tryte], all: [Tryte]) -> Result[(), Word] {
    let dir = out.rposition(fn(t) t == '/').unwrap_or(-1) + 1;
    let new = format("{}.asm.{}", out[..dir], process::id());
    // One there already was left by an asm that was killed: ids begin again
    // at each boot. Opened, it would keep its mode and owner.
    if let Err(e) = fs::remove(new[..]) {
        if e != E_NOENT {
            return Err(e);
        }
    }
    let done = write(new[..], all).and_then(fn(_) fs::rename(new[..], out));
    if done.is_err() {
        let _ = fs::remove(new[..]);
    }
    done
}

fn write(new: [Tryte], all: [Tryte]) -> Result[(), Word] {
    let file = fs::create_as(new, UMASK_MAX)?; // one to run
    io::write_all(file.fd(), all)
}

fn assemble(file: [Tryte], out: [Tryte]) -> bool {
    let text = match disk::read(file) {
        Ok(text) => text,
        Err(e) => {
            error::complain("asm", file, e);
            return false;
        }
    };
    let mut files = Disk {};
    // No file's name has a tryte below 0, so one that was read is Tryst's
    // text as it is.
    let image = match asm::assemble(inout files, text, file) {
        Ok(image) => image,
        Err(fault) => {
            io::eprint(disk::trytes(format("asm: {}", fault)[..])[..]);
            return false;
        }
    };
    let all = match program::file(image) {
        Ok(all) => all,
        Err(why) => {
            error::because("asm", file, why[..]);
            return false;
        }
    };
    if let Err(e) = replace(out, all[..]) {
        error::complain("asm", out, e);
        return false;
    }
    true
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut file = 0; // which argument each is
    let mut out = 0;
    let mut i = 1;
    while i < args.count() {
        let arg = args.at(i);
        if arg.same("-o") && out == 0 && i + 1 < args.count() {
            i += 1;
            out = i;
        } else if file == 0 && (arg.len() == 0 || arg[0] != '-') {
            file = i;
        } else {
            file = 0;
            break;
        }
        i += 1;
    }
    if file == 0 {
        io::eprint("usage: asm FILE -o OUT");
        return 1;
    }
    if out == 0 {
        io::eprint("asm: no -o OUT, the program to write");
        return 1;
    }
    if assemble(args.at(file), args.at(out)) { 0 } else { 1 }
}
