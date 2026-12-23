// Starting other programs, as crates/trystd's process has it, as much as
// the programs need.

use env;
use fs;
use layout::E_NAMETOOLONG;
use layout::E_NOENT;
use layout::E_NOTDIR;
use layout::PATH_MAX;
use layout::SYS_WAIT;
use layout::WAIT_EXITED;
use sys::tst_sys2;

// Run a program with this one's descriptors and environment, and wait for
// it to end: whether it gave 0. `args` is its arguments, each ended by a
// 0. The first is the program: a path if it has a slash, else the first
// file of that name in the directories $PATH lists (/bin:/sbin if it is
// not set). Err if it could not be started.
pub fn run(args: [Tryte]) -> Result[bool, Word] {
    let pid = start(args)?;
    let mut more: [Word; 2] = [0; 2];
    // SAFETY: the call names no memory, and the rest of its answer goes to
    // both words of more, which is this call's alone.
    let how = unsafe { tst_sys2(SYS_WAIT, pid, 0, 0, builtin::addr_mut(more[0]) as Word) };
    if how < 0 { Err(how) } else { Ok(how == WAIT_EXITED && more[0] == 0) }
}

fn start(args: [Tryte]) -> Result[Word, Word] {
    let name = args[..args.position(fn(t) t as Word == 0).unwrap_or(args.len())];
    if name.position(fn(t) t == '/').is_some() {
        return fs::spawn(name, args);
    }
    let vars = env::vars();
    match vars.find("PATH") {
        Some(i) => search(env::value(vars.at(i)), name, args),
        None => search("/bin:/sbin", name, args),
    }
}

// Start `name` from the first of `dirs`, which have a : between them, that
// has it. An empty one is the current directory.
fn search(dirs: [Tryte], name: [Tryte], args: [Tryte]) -> Result[Word, Word] {
    let mut path: [Tryte; PATH_MAX] = [0; PATH_MAX];
    let mut last = E_NOENT;
    let mut at = 0;
    while at <= dirs.len() {
        let end = at + dirs[at..].position(fn(t) t == ':').unwrap_or(dirs.len() - at);
        let made = if end == at {
            fs::into(inout path[..], ".", name)
        } else {
            fs::into(inout path[..], dirs[at..end], name)
        };
        let got = match made {
            Some(n) => fs::spawn(path[..n], args),
            None => Err(E_NAMETOOLONG),
        };
        match got {
            Ok(pid) => return Ok(pid),
            Err(e) => {
                if e != E_NOENT && e != E_NOTDIR && e != E_NAMETOOLONG {
                    return Err(e);
                }
                last = e;
            }
        }
        at = end + 1;
    }
    Err(last)
}
