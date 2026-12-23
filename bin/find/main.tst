// find [PATH]... [-name PATTERN] [-type f|d] [-maxdepth N]: say the path
// of every file and directory under each PATH (the current directory
// when none is given), PATH itself included, that passes every test
// given, as Unix's find does with -print:
//
//   -name PATTERN  the last name matches PATTERN: `*` is any run of
//                  characters, `?` any one, `[abc]`, `[a-z]` and `[!a]`
//                  one of a set; quote it so the shell passes it whole
//                  (a character past 9,841 is two trytes, and counts as
//                  two here)
//   -type f|d      a file, or a directory
//   -maxdepth N    no deeper than N directories below PATH (0 is PATH)
//
// A directory's entries come in the order the directory holds them, and
// each is said before what it holds. Exit with 0, or with 1 if a path
// cannot be read (said on standard error, and the walk goes on) or
// output fails, and 2 for an expression find does not know.
//
// A directory is not kept open while the walk is below it, so a deep
// tree takes no descriptor per level: its names are read first, and the
// directory closed. The paths still to visit wait on the heap, not in a
// recursion, so a deep tree needs no deep stack.

use trystd::env;
use trystd::env::Args;
use trystd::error;
use trystd::fs;
use trystd::fs::Dir;
use trystd::io;
use trystd::io::Out;
use trystd::pattern;

// A path to visit, and how far below its PATH it is.
struct Place { path: String, depth: Word }

// The tests other than -name: whether to say directories or files only,
// and how deep to go, None for one not given.
#[derive(Copy, Clone)]
struct Tests { dirs: Option[bool], depth: Option[Word] }

struct Find { out: Out, failed: bool }

impl Find {
    // Say `e` of `path`, after what was found before it.
    fn fail(inout self, path: [Tryte], e: Word) {
        self.failed = true;
        if self.out.flush().is_ok() {
            error::complain("find", path, e);
        }
    }

    // Test and say each path under `start`, a directory before what it
    // holds. `name` is the pattern its last name is to match. Once output
    // has failed the walk ends, and so do those after it.
    fn walk(inout self, start: [Tryte], name: [Tryte], tests: Tests) {
        let mut quoted: Vec[bool] = Vec::new();
        for _ in name {
            quoted.push(false);
        }
        let mut todo: Vec[Place] = Vec::new();
        todo.push(Place { path: String::of(start), depth: 0 });
        while let Some(at) = todo.pop() {
            if self.out.failed() {
                return;
            }
            let path = at.path.as_str();
            let dir = match fs::stat(path) {
                Ok(s) => s.is_dir(),
                Err(e) => {
                    self.fail(path, e);
                    continue;
                }
            };
            if tests.dirs.is_none_or(fn(d) d == dir)
                && pattern::matches(name, quoted[..], last_name(path))
            {
                self.out.str(path);
                self.out.put('\n');
            }
            if !dir || tests.depth.is_some_and(fn(d) at.depth >= d) {
                continue;
            }
            let held = todo.len();
            match children(at, inout todo) {
                // The last comes off first, so the first has to be last.
                Ok(_) => todo[held..].reverse(),
                Err(e) => {
                    todo.truncate(held);
                    self.fail(path, e);
                }
            }
        }
        let _ = self.out.flush();
    }
}

// Add what the directory `at` holds to `todo`.
fn children(at: Place, inout todo: Vec[Place]) -> Result[(), Word] {
    let path = at.path.as_str();
    let mut dir = Dir::open(path)?;
    let mut name = String::new();
    while dir.next(inout name)? {
        let mut child = String::of(path);
        if path[path.len() - 1] != '/' {
            child.push('/');
        }
        child.append(name.as_str());
        todo.push(Place { path: child, depth: at.depth + 1 });
    }
    Ok(())
}

// The last name of `path`, without slashes: empty for the root.
fn last_name(path: [Tryte]) -> [Tryte] from path {
    let end = path.rposition(fn(t) t != '/').unwrap_or(-1) + 1;
    let start = path[..end].rposition(fn(t) t == '/').unwrap_or(-1) + 1;
    path[start..end]
}

fn usage() -> Word {
    io::eprint("usage: find [PATH]... [-name PATTERN] [-type f|d] [-maxdepth N]");
    2
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    // The paths are the arguments up to the first test.
    let mut first = 1;
    while first < args.count() && !(args.at(first).len() > 0 && args.at(first)[0] == '-') {
        first += 1;
    }
    let mut tests = Tests { dirs: None, depth: None };
    let mut name = 0; // the argument that is the pattern, 0 for none
    let mut i = first;
    while i < args.count() {
        if i + 1 == args.count() {
            return usage();
        }
        let test = args.at(i);
        let value = args.at(i + 1);
        if test.same("-name") {
            name = i + 1;
        } else if test.same("-type") && (value.same("f") || value.same("d")) {
            tests.dirs = Some(value.same("d"));
        } else if test.same("-maxdepth") {
            tests.depth = env::number(value, 10, 4);
            if tests.depth.is_none() {
                return usage();
            }
        } else {
            return usage();
        }
        i += 2;
    }
    if name == 0 { find(args, first, "*", tests) } else { find(args, first, args.at(name), tests) }
}

// Walk each path, the arguments from 1 to before `first`: the exit code.
fn find(args: Args, first: Word, name: [Tryte], tests: Tests) -> Word {
    let mut find = Find { out: Out::to(io::STDOUT), failed: false };
    if first == 1 {
        find.walk(".", name, tests);
    }
    for k in 1..first {
        find.walk(args.at(k), name, tests);
    }
    if find.out.failed() || find.failed { 1 } else { 0 }
}
