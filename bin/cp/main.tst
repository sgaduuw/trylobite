// cp FROM TO, cp FROM... DIR: copy file FROM to TO, made or emptied
// first, or each FROM into directory DIR under its own last name, as
// Unix's cp does. Directories are not copied, nor a file onto itself;
// a new file gets the permissions of the one it copies.
// Exit with 0, or with 1 if anything fails (said on standard error).

use layout::E_ISDIR;
use layout::E_NAMETOOLONG;
use layout::PATH_MAX;
use layout::UMASK_MAX;
use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::io;

fn failed(name: [Tryte], e: Word) -> bool {
    error::complain("cp", name, e);
    false
}

// Copy `old` to `new`, saying why not on standard error.
fn copy(old: [Tryte], new: [Tryte]) -> bool {
    let what = match fs::stat(old) {
        Ok(s) => s,
        Err(e) => return failed(old, e),
    };
    if what.is_dir() {
        return failed(old, E_ISDIR);
    }
    let made = match fs::stat(new) {
        Ok(s) => {
            if s.ino == what.ino {
                error::because("cp", old, "is the same file");
                return false;
            }
            false
        }
        Err(_) => true,
    };
    let input = match fs::open(old) {
        Ok(f) => f,
        Err(e) => return failed(old, e),
    };
    // A new copy is made with the original's permissions, never wider than
    // it while data is written: a copy of a private file at the default
    // mode would be readable (at umask 0 writable) by anyone for the whole
    // copy, and a descriptor taken then outlives a chmod afterwards. The
    // mode of a file that is there already is ignored, and kept.
    let mode = what.mode % (UMASK_MAX + 1);
    let output = match fs::create_as(new, mode) {
        Ok(f) => f,
        Err(e) => return failed(new, e),
    };
    if let Err(e) = io::copy(input.fd(), output.fd()) {
        return failed(new, e);
    }
    // The umask took its share at creation, so give the copy the
    // original's permissions whole (a program stays one to run), less
    // setuid, setgid and sticky, as Unix's cp gives it.
    if made {
        if let Err(e) = fs::chmod(new, mode) {
            return failed(new, e);
        }
    }
    true
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let last = args.count() - 1;
    if last < 2 {
        io::eprint("usage: cp FROM TO, or cp FROM... DIR");
        return 1;
    }
    let to = args.at(last);
    let dir = fs::is_dir(to);
    if !dir && last > 2 {
        error::because("cp", to, "not a directory");
        return 1;
    }
    let mut status = 0;
    let mut buf: [Tryte; PATH_MAX] = [0; PATH_MAX];
    for i in 1..last {
        let done = if !dir {
            copy(args.at(i), to)
        } else {
            match fs::into(inout buf[..], to, args.at(i)) {
                Some(n) => copy(args.at(i), buf[..n]),
                None => failed(args.at(i), E_NAMETOOLONG),
            }
        };
        if !done {
            status = 1;
        }
    }
    status
}
