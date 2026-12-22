// printenv [NAME...]: the environment this program was started with,
// as the shell's export gave it: every NAME=VALUE line, or with names,
// each one's value alone. Exits with 1 if a name is not set, as Unix's
// printenv does, or if output fails.

use trystd::env;
use trystd::io;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut out = io::out(io::STDOUT);
    let mut status = 0;
    if args.count == 1 {
        let mut entry = env::first_var();
        while env::tryte(entry, 0) as Word != 0 {
            out.arg(entry);
            if !has_value(entry) {
                out.put('=');
            }
            if out.line().is_err() {
                return 1;
            }
            entry = env::next_var(entry);
        }
    }
    for i in 1..args.count {
        match env::var(args.at(i)) {
            Some(value) => {
                out.arg(value);
                if out.line().is_err() {
                    return 1;
                }
            }
            None => status = 1,
        }
    }
    status
}

// Whether `entry` has an =: a name alone is one with an empty value.
fn has_value(entry: Word) -> bool {
    for i in 0..env::length(entry) {
        if env::tryte(entry, i) == '=' {
            return true;
        }
    }
    false
}
