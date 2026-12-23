// xargs [COMMAND [ARG...]]: run COMMAND (echo if not given) with the
// ARGs and then the words of standard input, as Unix's xargs: as many
// words at a time as the kernel's ARG_MAX lets one command take, and as
// many times as it takes for all of them (once, with none, if there are
// none). The exit code is 0, 1 if standard input cannot be read, 123 if a
// command failed, or 127 if it could not be run.

use layout::ARG_MAX;
use trystd::env;
use trystd::error;
use trystd::io;
use trystd::process;

pub fn run(argc: Word, argv: Word) -> Word {
    let args = env::args(argc, argv);
    // The command's arguments as the kernel takes them, each ended by a 0.
    let mut block: Vec[Tryte] = Vec::new();
    for i in 1..args.count() {
        block.append(args.at(i));
        block.push(0);
    }
    if args.count() < 2 {
        block.append("echo\0");
    }
    let fixed = block.len();
    let mut input: Vec[Tryte] = Vec::new();
    if let Err(e) = io::read_to_end(io::STDIN, inout input) {
        error::failed("xargs", e);
        return 1;
    }
    let mut code = 0;
    let mut at = next_word(input[..], 0);
    loop {
        block.truncate(fixed);
        while at < input.len() {
            let end = at + input[at..].position(fn(t) is_space(t)).unwrap_or(input.len() - at);
            if block.len() + end - at + 1 > ARG_MAX && block.len() > fixed {
                break;
            }
            block.append(input[at..end]);
            block.push(0);
            at = next_word(input[..], end);
        }
        match process::run(block[..]) {
            Ok(well) => if !well { code = 123; },
            Err(e) => {
                error::complain("xargs", if args.count() < 2 { "echo" } else { args.at(1) }, e);
                return 127;
            }
        }
        if at == input.len() {
            return code;
        }
    }
}

// Where the first word of `s` from `at` on starts: its end for none.
fn next_word(s: [Tryte], at: Word) -> Word {
    at + s[at..].position(fn(t) !is_space(t)).unwrap_or(s.len() - at)
}

// A space, a tab, a newline, a form feed or a carriage return.
fn is_space(t: Tryte) -> bool {
    match t as Word {
        32 | 9 | 10 | 12 | 13 => true,
        _ => false,
    }
}
