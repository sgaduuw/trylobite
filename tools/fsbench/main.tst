// fsbench: the guest side of the file server's workloads, which
// tools/fsbench.py times (#201's, kept since #222):
//
//     fsbench create DIR N    make N empty files in DIR, n0000 and on
//     fsbench lookup DIR N    stat N of DIR/n0000 to DIR/n1999, chosen by
//                             a fixed sequence, so every run and every
//                             tree asks for the same names in the same order
//     fsbench                 nothing: the run the others are net of
//
// Each says how many it did, which tools/fsbench.py checks, and exits 1
// at the first call that fails.

use trystd::env;
use trystd::error;
use trystd::fs;

// How many names the lookups choose from: tools/fsbench.py's /many.
const MANY: Word = 2000;

pub fn run(argc: Word, argv: Word) -> Word {
    if argc < 4 {
        return 0; // the baseline: a program that exits at once
    }
    let args = env::args(argc, argv);
    let what = args.at(1);
    let create = what.same("create");
    let n = parse_word(args.at(3)).unwrap();
    let mut path = String::new();
    // A fixed linear congruential sequence: the same names on every run, with
    // no call to the machine's random source.
    let mut x = 201;
    for done in 0..n {
        x = (x * 1103515 + 12345) % 2000003;
        path.clear();
        write(inout path, "{}/n{:04}", args.at(2), if create { done } else { x % MANY });
        let did = if create {
            fs::create(path[..]).map(fn(_) ())
        } else {
            fs::stat(path[..]).map(fn(_) ())
        };
        if let Err(e) = did {
            error::complain("fsbench", path[..], e);
            return 1;
        }
    }
    println("{} {}", what, n);
    0
}
