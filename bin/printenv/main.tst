// printenv [NAME...]: the environment this program was started with,
// as the shell's export gave it: every NAME=VALUE line, or with names,
// each one's value alone. Exits with 1 if a name is not set, as Unix's
// printenv does, or if output fails.

use trystd::env;
use trystd::io;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let vars = env::vars();
    let mut out = io::Out::to(io::STDOUT);
    let mut status = 0;
    if args.count() == 1 {
        for i in 0..vars.count() {
            let entry = vars.at(i);
            out.str(entry);
            // A name alone is one with an empty value.
            if !entry.any(fn(t) t == '=') {
                out.put('=');
            }
            if out.line().is_err() {
                return 1;
            }
        }
    }
    for i in 1..args.count() {
        match vars.find(args.at(i)) {
            Some(k) => {
                out.str(env::value(vars.at(k)));
                if out.line().is_err() {
                    return 1;
                }
            }
            None => status = 1,
        }
    }
    status
}
