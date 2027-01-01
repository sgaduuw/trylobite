// lateopen: queue lines, send logd (process 4) SIGTERM, then open a log
// again and again, and write to the first descriptor too: how many of each
// were taken (tests/test_logd.py).

use layout::SIGTERM;
use trystd::io;
use trystd::log;
use trystd::signal;

fn takes(fd: Word, line: [Tryte]) -> bool {
    io::write_some(fd, line) == Ok(line.len())
}

pub fn run(_argc: Word, _argv: Word) -> Word {
    let old = log::open("old").unwrap();
    let mut lines: Vec[Tryte] = Vec::new();
    for i in 0..60 * 80 {
        lines.push(if i % 80 == 79 { '\n' } else { 'b' });
    }
    assert(takes(old.fd(), lines[..]));
    signal::kill(4, SIGTERM).unwrap();
    let mut took = 0;
    let mut stray = 0;
    for _ in 0..200 {
        // Not on past a refusal: init starts another logd, which takes opens.
        let late = match log::open("late") {
            Ok(late) => late.into_fd(), // open from now on: logd has one more
            Err(_) => break,
        };
        if takes(late, "late\n") {
            took += 1;
        }
        if takes(old.fd(), "stray\n") {
            stray += 1;
        }
    }
    println("took {} stray {}", took, stray);
    0
}
