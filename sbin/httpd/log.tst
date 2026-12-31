// The log on standard error. Lines wait here for the logger, a thread of its
// own, so that a slow standard error holds up no request: a line that finds
// LINES_MAX waiting, or no memory, is left out, and counted.

use trystd::io;
use trystd::io::STDERR;
use trystd::sync::Condvar;
use trystd::sync::Mutex;

const LINES_MAX: Word = 256;

struct Waiting { text: Vec[Tryte], lines: Word, dropped: Word, closed: bool }

pub struct Log { waiting: Mutex[Waiting], more: Condvar }

impl Log {
    pub fn new() -> Log {
        let none = Waiting { text: Vec::new(), lines: 0, dropped: 0, closed: false };
        Log { waiting: Mutex::new(none), more: Condvar::new() }
    }

    // Log `line`, which has its newline. It never waits for the logger.
    pub fn line(self, line: [Tryte]) {
        self.waiting.with(fn(inout w) {
            if w.lines < LINES_MAX && w.text.try_reserve(line.len()) {
                w.text.append(line);
                w.lines += 1;
            } else {
                w.dropped += 1;
            }
        });
        self.more.notify_one();
    }

    // There will be no more lines.
    pub fn close(self) {
        self.waiting.with(fn(inout w) { w.closed = true; });
        self.more.notify_one();
    }

    // The logger: write the lines as they come, all that wait at once, until
    // it is closed and they are written. Those left out are said first.
    pub fn write_out(self) {
        let mut text: Vec[Tryte] = Vec::new();
        loop {
            let (dropped, closed): (Word, bool) = self.waiting.wait(self.more, fn(inout w) {
                if w.lines == 0 && w.dropped == 0 && !w.closed {
                    return None;
                }
                swap(inout w.text, inout text);
                w.lines = 0;
                Some((replace(inout w.dropped, 0), w.closed))
            });
            if dropped > 0 {
                io::eprint(format("httpd: {} log lines dropped", dropped)[..]);
            }
            // With standard error gone there is nowhere left to complain.
            let _ = io::write_all(STDERR, text[..]);
            // Given back: after a stall it may be large.
            text = Vec::new();
            if closed {
                return;
            }
        }
    }
}
