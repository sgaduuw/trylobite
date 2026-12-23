// tstheap WHAT: the heap and the print forms in the guest
// (tests/test_tryst_programs.py): `free` takes and gives back more than
// the test machine's memory, `full` takes until there is none, and `say`
// prints on both outputs.

use trystd::env;

// 27 blocks of a page, taken and dropped until they come to more than
// the 243 pages of the test machine.
fn free() -> Word {
    let row: [Word; 243] = [7; 243];
    let mut seen = 0;
    for round in 0..12 {
        let mut all: Vec[Vec[Word]] = Vec::new();
        for i in 0..27 {
            let mut v = Vec::of(row[..]);
            while v.len() < 6561 {
                v.append(row[..]);
            }
            v[6560] = i;
            all.push(v);
        }
        for v in all[..] {
            seen += v[6560] + v[0];
        }
    }
    println("{}", seen);
    0
}

fn full() -> Word {
    let row: [Word; 243] = [7; 243];
    let mut v: Vec[Word] = Vec::new();
    loop {
        v.append(row[..]);
    }
}

fn say() -> Word {
    println("{:>5}|{}", -42, format("{}{}", "hé ", 7));
    eprintln("to the errors");
    0
}

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    if env::is(args.at(1), "free") {
        return free();
    }
    if env::is(args.at(1), "full") { full() } else { say() }
}
