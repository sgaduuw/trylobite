// The connections that wait for a worker: main puts them in, the workers take
// them out.

use trystd::net::Connection;
use trystd::net::End;
use trystd::sync::Condvar;
use trystd::sync::Mutex;

pub struct Caller { pub stream: Connection, pub from_: End }

struct Line {
    callers: Vec[Caller], // the oldest first
    closed: bool,
    // Workers in `next`: asleep, or woken and not yet back with the lock.
    takers: Word,
}

pub struct Conns {
    line: Mutex[Line],
    most: Word,
    came: Condvar, // notified when one goes in, or it closes
    went: Condvar, // and when one comes out, or it closes
}

impl Conns {
    // Room for `most`.
    pub fn new(most: Word) -> Conns {
        Conns {
            line: Mutex::new(Line { callers: Vec::new(), closed: false, takers: 0 }),
            most: most,
            came: Condvar::new(),
            went: Condvar::new(),
        }
    }

    // Put `caller` in, waiting for room: false, and it is dropped, once the
    // line is closed.
    pub fn add(self, sink caller: Caller) -> bool {
        let mut it = Some(caller);
        let added: bool = self.line.wait(self.went, fn(inout l) {
            if l.closed {
                return Some(false);
            }
            if l.callers.len() == self.most {
                return None;
            }
            if let Some(caller) = it.take() {
                l.callers.push(caller);
            }
            Some(true)
        });
        self.came.notify_one();
        added
    }

    // Take the oldest, waiting for one: None once the line is closed and
    // empty.
    pub fn next(self) -> Option[Caller] {
        self.line.with(fn(inout l) { l.takers += 1; });
        let got: Option[Caller] = self.line.wait(self.came, fn(inout l) {
            if l.callers.is_empty() && !l.closed {
                return None;
            }
            l.takers -= 1;
            Some(if l.callers.is_empty() { None } else { Some(l.callers.remove(0)) })
        });
        self.went.notify_one();
        got
    }

    // Let no more in, and wake every thread that waits.
    pub fn close(self) {
        self.line.with(fn(inout l) { l.closed = true; });
        self.came.notify_all();
        self.went.notify_all();
    }

    // Whether a connection waits that no worker is about to take: more of them
    // than takers. One that a worker was woken for is still in line until that
    // worker runs, on one hart maybe not before another looks, so that there
    // is one in line does not say it (#317).
    pub fn has_waiting(self) -> bool { self.line.with(fn(inout l) l.callers.len() > l.takers) }
}
