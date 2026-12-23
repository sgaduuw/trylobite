// stat PATH...: what the file server knows of each PATH, as Unix's
// stat prints it: size, blocks, type, inode, links, permissions,
// owner, group, and the times it was last read, written and changed,
// and made (UTC). Exit with 0, or with 1 if a PATH is not there (said
// on standard error).

use trystd::env;
use trystd::error;
use trystd::fs;
use trystd::fs::Stat;
use trystd::fs::Time;
use trystd::io;
use trystd::io::Out;
use trystd::time::Utc;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if args.count() <= 1 {
        io::eprint("usage: stat PATH...");
        return 2;
    }
    let mut status = 0;
    for i in 1..args.count() {
        match fs::stat(args.at(i)) {
            Ok(s) => say(args.at(i), s),
            Err(e) => {
                error::complain("stat", args.at(i), e);
                status = 1;
            }
        }
    }
    status
}

fn say(path: [Tryte], s: Stat) {
    let mut out = Out::to(io::STDOUT);
    write(inout out, "  File: {}\n", path);
    write(inout out, "  Size: {}  Blocks: {}  ", s.size, s.blocks);
    out.str(if s.is_dir() {
        "directory\n"
    } else if s.is_device() {
        "character special file\n"
    } else {
        "regular file\n"
    });
    write(inout out, " Inode: {}  Links: {}\n", s.ino, s.links);
    let m = s.mode;
    write(inout out, "Access: (0{}{}{})", m / 64 % 8, m / 8 % 8, m % 8);
    write(inout out, "  Uid: {}  Gid: {}\n", s.uid, s.gid);
    time(inout out, "Access: ", s.atime);
    time(inout out, "Modify: ", s.mtime);
    time(inout out, "Change: ", s.ctime);
    time(inout out, " Birth: ", s.btime);
    // What cannot be written has nowhere to be said.
    let _ = out.flush();
}

fn time(inout out: Out, what: [Tryte], at: Time) {
    let t = Utc::of(at.secs);
    write(inout out, "{}{}-{:02}-{:02} ", what, t.year, t.month, t.day);
    write(inout out, "{:02}:{:02}:{:02}.{:09} +0000\n", t.hour, t.minute, t.second, at.nanos);
}
