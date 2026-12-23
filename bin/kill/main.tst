// kill [-SIGNAL] PID... and kill -l: send each process named a signal,
// SIGTERM unless one is given, by name (-INT, -SIGINT, -s INT) or
// number (-9), as Unix's kill does. Any process but init, as far as the
// kernel lets this user; a server that ends is started again by init. -l
// lists the signals. Exit with 0, with 1 if a process could not be
// signalled (said on standard error) or output fails, or with 2 for a bad
// signal or process number.

use layout::E_NOPROC;
use layout::E_PERM;
use layout::NSIG;
use layout::SIGTERM;
use trystd::env;
use trystd::error;
use trystd::io;
use trystd::io::Out;
use trystd::signal;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    let mut sig = SIGTERM;
    let mut first = 1;
    if args.count() > 1 {
        let option = args.at(1);
        if option.same("-l") {
            return list();
        }
        if option.same("-s") {
            sig = match if args.count() > 2 { signal_of(args.at(2)) } else { None } {
                Some(s) => s,
                None => return usage(),
            };
            first = 3;
        } else if option.len() > 1 && option[0] == '-' {
            sig = match signal_of(option[1..]) {
                Some(s) => s,
                None => {
                    error::because("kill", option, "no such signal");
                    return 2;
                }
            };
            first = 2;
        }
    }
    if first >= args.count() {
        return usage();
    }
    let mut code = 0;
    for i in first..args.count() {
        let pid = match env::number(args.at(i), 10, 6) {
            Some(n) => n,
            None => return usage(),
        };
        if let Err(e) = signal::kill(pid, sig) {
            match e {
                E_NOPROC => error::because("kill", args.at(i), "no such process"),
                E_PERM => error::because("kill", args.at(i), "not allowed"),
                _ => error::because("kill", args.at(i), "cannot signal it"),
            }
            code = 1;
        }
    }
    code
}

fn usage() -> Word {
    io::eprint("usage: kill [-SIGNAL] PID... | kill -l");
    2
}

// The signal `s` names, by number or name.
fn signal_of(s: [Tryte]) -> Option[Word] {
    match env::number(s, 10, 6) {
        Some(n) => if n < NSIG { Some(n) } else { None },
        None => signal::by_name(s),
    }
}

// Say every signal that has a name, by number.
fn list() -> Word {
    let mut out = Out::to(io::STDOUT);
    let mut name = String::new();
    for sig in 1..NSIG {
        name.clear();
        signal::say_name(sig, inout name);
        if name.len() > 0 {
            write(inout out, "{:>2} {}\n", sig, name);
        }
    }
    if out.flush().is_ok() { 0 } else { 1 }
}
