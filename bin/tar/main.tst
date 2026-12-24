// tar -c|-t|-x [-v] [-f ARCHIVE] [PATH]...: make an archive of files and
// directories, list one, or take the files out of one, as Unix's tar
// does. The letters may come together and without the dash (`tar cvf
// a.tar notes bin`); ARCHIVE `-`, or none, is standard output or input.
//
//   -c   archive each PATH, and all a directory holds, into ARCHIVE
//        (create.tst)
//   -t   say the name of each member of ARCHIVE (with -v, its type and size)
//   -x   make each member of ARCHIVE here, directories first as needed
//        and files made or emptied; with PATHs, only those and what
//        they hold (members.tst)
//   -v   with -c and -x, say each name as it goes (on standard error
//        when the archive is standard output)
//
// The archive is POSIX's ustar format (header.tst), a 512-tryte header
// before each member and its data in 512-tryte records, two empty records
// at the end: each tryte where a byte would be, so an archive of text files
// is a tar file any tar reads, once its trytes are written out as bytes.
// Each member keeps its mode, owner, group and modification time;
// taking it out restores the mode and the time (not the owner, as a
// Unix tar run by an ordinary user does), and a directory keeps a
// setgid bit it inherited from a setgid parent, as GNU tar's does. A
// name longer than 100 is split into the header's prefix. Members
// whose names climb out with `..` are not taken out, and a leading `/`
// is dropped, as GNU tar does. Exit with 0, or with 2 if anything
// failed (said on standard error).

mod create;
mod header;
mod members;
mod report;

use create::create;
use members::extract;
use members::list;
use report::Report;
use trystd::env;
use trystd::fs;
use trystd::io;

fn usage() -> Word {
    io::eprint("usage: tar -c|-t|-x [-v] [-f ARCHIVE] [PATH]...");
    2
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut mode: Tryte = 0;
    let mut verbose = false;
    let mut archive = String::of("-");
    let mut at = 1;
    // The first argument's letters need no dash; f takes the next argument.
    while at < args.count() && (at == 1 || args.at(at).len() > 1 && args.at(at)[0] == '-') {
        let letters = args.at(at);
        at += 1;
        for c in letters[letters.position(fn(c) c != '-').unwrap_or(letters.len())..] {
            if (c == 'c' || c == 't' || c == 'x') && (mode == 0 || mode == c) {
                mode = c;
            } else if c == 'v' {
                verbose = true;
            } else if c == 'f' && at < args.count() {
                archive = String::of(args.at(at));
                at += 1;
            } else {
                return usage();
            }
        }
    }
    if mode == 0 {
        return usage();
    }
    if mode == 'c' && at == args.count() {
        io::eprint("tar: refusing to make an empty archive");
        return 2;
    }

    let std = archive[..].same("-");
    let mut report = Report {
        names: if !verbose { None } else { Some(if std && mode == 'c' { io::STDERR } else { io::STDOUT }) },
        failed: false,
    };
    let fd = if std {
        if mode == 'c' { io::STDOUT } else { io::STDIN }
    } else {
        match if mode == 'c' { fs::create(archive[..]) } else { fs::open(archive[..]) } {
            Ok(f) => f.into_fd(),
            Err(e) => {
                report.complain(archive[..], e);
                return 2;
            }
        }
    };
    let done = if mode == 'c' {
        // The archive itself is left out of what it holds.
        let own: Option[Word] = if std {
            None
        } else {
            match fs::stat(archive[..]) {
                Ok(s) => Some(s.ino),
                Err(_) => None,
            }
        };
        create(inout report, fd, own, args, at)
    } else if mode == 't' {
        list(fd, verbose)
    } else {
        extract(inout report, fd, args, at)
    };
    if let Err(bad) = done {
        report.broken(archive[..], bad);
    }
    if report.failed { 2 } else { 0 }
}
