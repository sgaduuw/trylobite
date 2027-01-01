// svcsay WORD...: a service that says things, for tests/test_svcd_log.py.
// In order:
//   out:TEXT   TEXT and a newline on standard output
//   err:TEXT   the same on standard error
//   many:N     lines `line 1` to `line N`, 20 characters each, on standard
//              error
//   fds        the descriptors it was started with, on standard error
//   env        its environment, on standard error
//   sleep:T    wait T ticks
//   crash      end as killed by a signal, as a fault would

use layout::NDESC;
use layout::SIGKILL;
use trystd::env;
use trystd::fd;
use trystd::io;
use trystd::process;
use trystd::signal;
use trystd::time;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    for i in 1..args.count() {
        let arg = args.at(i);
        let end = arg.position(fn(t) t == ':').unwrap_or(arg.len());
        let what = arg[..end];
        let rest = arg[(end + 1).min(arg.len())..];
        if what.same("out") {
            println("{}", rest);
        } else if what.same("err") {
            eprintln("{}", rest);
        } else if what.same("many") {
            for n in 1..parse_word(rest).unwrap() + 1 {
                let mut line = format("line {}", n);
                while line.len() < 20 {
                    line.append(".");
                }
                eprintln("{}", line);
            }
        } else if what.same("fds") {
            let mut line = String::of("fds");
            for d in 0..NDESC {
                if fd::is_open(d) {
                    write(inout line, " {}", d);
                }
            }
            eprintln("{}", line);
        } else if what.same("env") {
            let mut line = String::of("env");
            let vars = env::vars();
            for v in 0..vars.count() {
                write(inout line, " {}", vars.at(v));
            }
            line.append("\n");
            io::write_all(io::STDERR, line[..]).unwrap();
        } else if what.same("sleep") {
            time::sleep_until(time::ticks() + parse_word(rest).unwrap() as DWord);
        } else if what.same("crash") {
            let _ = signal::kill(process::id(), SIGKILL);
        } else {
            return 1;
        }
    }
    0
}
