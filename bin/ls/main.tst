// ls [-l] [-a] [PATH]...: each entry of each directory PATH (or of the
// current directory), and each file PATH itself, as Unix's ls lists them,
// in name order (the file server's). Names that start with a dot are left
// out unless -a. Without -l, a file's size and name and a directory's name
// and a slash, as the shell's built-in ls; with -l, Unix's long form: type
// and permissions, links, owner, group, size, when it was last written
// (UTC, as ls --time-style=long-iso) and name. Exit with 0, or with 1 if a
// PATH cannot be listed (said on standard error).

use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::fs::Dir;
use trystd::fs::Stat;
use trystd::io;
use trystd::io::Out;
use trystd::time::Utc;

// What the options ask for, where the listing goes, and whether every PATH
// was listed so far.
struct Ls { long: bool, all: bool, out: Out, ok: bool }

// An argument that is options: a dash and more.
fn is_options(arg: [Tryte]) -> bool {
    arg.len() > 1 && arg[0] == '-'
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut ls = Ls { long: false, all: false, out: Out::to(io::STDOUT), ok: true };
    let mut paths = 0;
    for i in 1..args.count() {
        let arg = args.at(i);
        if !is_options(arg) {
            paths += 1;
            continue;
        }
        for f in arg[1..] {
            match f {
                'l' => ls.long = true,
                'a' => ls.all = true,
                _ => {
                    io::eprint("usage: ls [-l] [-a] [PATH...]");
                    return 2;
                }
            }
        }
    }
    if paths == 0 {
        ls.path(".", false);
    }
    for i in 1..args.count() {
        let arg = args.at(i);
        if !is_options(arg) {
            ls.path(arg, paths > 1);
        }
    }
    // Its own error has no PATH to be said of.
    let _ = ls.out.flush();
    if ls.ok { 0 } else { 1 }
}

impl Ls {
    // List `path`: a directory's entries, after a heading if there are
    // others, or the file.
    fn path(inout self, path: [Tryte], heading: bool) {
        match self.list(path, heading) {
            Ok(_) => {}
            Err(e) => self.fail(path, e),
        }
    }

    fn list(inout self, path: [Tryte], heading: bool) -> Result[(), Word] {
        let s = fs::stat(path)?;
        if !s.is_dir() {
            self.entry(path, s);
            return Ok(());
        }
        if heading {
            self.out.str(path);
            self.out.str(":\n");
        }
        let mut dir = Dir::open(path)?;
        if self.all {
            // Not there to look up in every directory: /dev has neither.
            let _ = self.inside(path, ".");
            let _ = self.inside(path, "..");
        }
        let mut name = String::new();
        while dir.next(inout name)? {
            if self.all || name.as_str()[0] != '.' {
                match self.inside(path, name.as_str()) {
                    Ok(_) => {}
                    Err(e) => self.fail(path, e),
                }
            }
        }
        Ok(())
    }

    // List the entry `name` of the directory at `path`.
    fn inside(inout self, path: [Tryte], name: [Tryte]) -> Result[(), Word] {
        let mut whole = String::of(path);
        if whole.as_str()[whole.len() - 1] != '/' {
            whole.push('/');
        }
        whole.append(name);
        self.entry(name, fs::stat(whole.as_str())?);
        Ok(())
    }

    fn entry(inout self, name: [Tryte], s: Stat) {
        if self.long {
            self.columns(s);
        } else if !s.is_dir() {
            write(inout self.out, "{} ", s.size);
        }
        self.out.str(name);
        self.out.str(if s.is_dir() { "/\n" } else { "\n" });
    }

    // The long form, up to the name.
    fn columns(inout self, s: Stat) {
        self.out.put(if s.is_dir() { 'd' } else if s.is_device() { 'c' } else { '-' });
        // setuid, setgid and sticky show in the x of owner, group and
        // others: s or t over an x, S or T where there is none.
        self.class(s.mode / 64, s.mode / 2048, 's', 'S');
        self.class(s.mode / 8, s.mode / 1024, 's', 'S');
        self.class(s.mode, s.mode / 512, 't', 'T');
        write(inout self.out, "{:>3} {:>4} {:>4}{:>8} ", s.links, s.uid, s.gid, s.size);
        let t = Utc::of(s.mtime.secs);
        write(inout self.out, "{}-{:02}-{:02} ", t.year, t.month, t.day);
        write(inout self.out, "{:02}:{:02} ", t.hour, t.minute);
    }

    // One class's rwx, its bits the last three of `bits`, with `over` or
    // `alone` for the x where `special` is odd.
    fn class(inout self, bits: Word, special: Word, over: Tryte, alone: Tryte) {
        self.out.put(if bits / 4 % 2 == 1 { 'r' } else { '-' });
        self.out.put(if bits / 2 % 2 == 1 { 'w' } else { '-' });
        let x = bits % 2 == 1;
        self.out.put(if special % 2 == 1 {
            if x { over } else { alone }
        } else if x {
            'x'
        } else {
            '-'
        });
    }

    // Say `e` of `path`, after what was listed before it.
    fn fail(inout self, path: [Tryte], e: Word) {
        let _ = self.out.flush();
        error::complain("ls", path, e);
        self.ok = false;
    }
}
