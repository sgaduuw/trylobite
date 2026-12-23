// The disk calls that wait while the disk works: one for each process at
// most, since a process has one call at a time. They are started in
// process order after the last one started, so that no process waits
// while another is served twice.

use layout::IO_READ;
use layout::NPROC;

// What a disk call asks for.
#[derive(Copy, Clone)]
pub struct Call {
    pub op: Word, // IO_READ or IO_WRITE
    pub block: Word,
    pub buffer: Word, // the centre of the caller's page-sized buffer
}

pub struct Queue {
    // Each process's waiting call: its operation, 0 for none (an IO_
    // operation is not 0), its block and its buffer.
    ops: [Word; NPROC],
    blocks: [Word; NPROC],
    buffers: [Word; NPROC],
    // How many wait, so that with none the server does not look through
    // all NPROC entries for one.
    waiting: Word,
    // Whose call was started last.
    last: Word,
}

impl Queue {
    pub fn new() -> Queue {
        Queue {
            ops: [0; NPROC],
            blocks: [0; NPROC],
            buffers: [0; NPROC],
            waiting: 0,
            last: NPROC - 1,
        }
    }

    // Keep process `who`'s call until the disk is free.
    pub fn put(inout self, who: Word, call: Call) {
        if self.ops[who] == 0 {
            self.waiting += 1;
        }
        self.ops[who] = call.op;
        self.blocks[who] = call.block;
        self.buffers[who] = call.buffer;
    }

    // Process `who` has ended, and its waiting call, if it had one, with
    // it.
    pub fn forget(inout self, who: Word) {
        if self.ops[who] != 0 {
            self.ops[who] = 0;
            self.waiting -= 1;
        }
    }

    // Process `who`'s call is started without having waited.
    pub fn started(inout self, who: Word) {
        self.last = who;
    }

    // Take the next waiting call, and whose it is.
    pub fn next(inout self) -> Option[(Word, Call)] {
        if self.waiting == 0 {
            return None;
        }
        let mut who = self.last;
        for _ in 0..NPROC {
            who += 1;
            if who == NPROC {
                who = 0;
            }
            let op = self.ops[who];
            if op != 0 {
                self.forget(who);
                self.last = who;
                return Some((who, Call { op: op, block: self.blocks[who], buffer: self.buffers[who] }));
            }
        }
        None
    }
}

#[test]
fn calls_are_taken_in_process_order_after_the_last() {
    let mut q = Queue::new();
    q.put(5, Call { op: IO_READ, block: 50, buffer: 500 });
    q.put(NPROC - 1, Call { op: IO_READ, block: 60, buffer: 600 });
    q.put(0, Call { op: IO_READ, block: 70, buffer: 700 });
    q.started(4);
    let (who, call) = q.next().unwrap();
    assert_eq(who, 5);
    assert_eq(call.op, IO_READ);
    assert_eq(call.block, 50);
    assert_eq(call.buffer, 500);
    // Asked again at once: after those that have waited.
    q.put(5, Call { op: IO_READ, block: 51, buffer: 501 });
    let (who, call) = q.next().unwrap();
    assert_eq(who, NPROC - 1);
    assert_eq(call.block, 60);
    let (who, call) = q.next().unwrap();
    assert_eq(who, 0);
    assert_eq(call.block, 70);
    let (who, call) = q.next().unwrap();
    assert_eq(who, 5);
    assert_eq(call.block, 51);
    assert(q.next().is_none());
}

#[test]
fn the_first_look_starts_at_process_0() {
    let mut q = Queue::new();
    q.put(1, Call { op: IO_READ, block: 1, buffer: 0 });
    q.put(0, Call { op: IO_READ, block: 0, buffer: 0 });
    let (who, _) = q.next().unwrap();
    assert_eq(who, 0);
}

#[test]
fn a_call_forgotten_is_not_taken() {
    let mut q = Queue::new();
    q.put(3, Call { op: IO_READ, block: 1, buffer: 0 });
    q.put(4, Call { op: IO_READ, block: 2, buffer: 0 });
    q.forget(3);
    q.forget(3); // none waits now: the count stays
    q.forget(9);
    assert_eq(q.waiting, 1);
    let (who, _) = q.next().unwrap();
    assert_eq(who, 4);
    assert(q.next().is_none());
}

#[test]
fn a_process_has_one_call_and_the_later_one_stands() {
    let mut q = Queue::new();
    q.put(3, Call { op: IO_READ, block: 1, buffer: 0 });
    q.put(3, Call { op: IO_READ, block: 2, buffer: 0 });
    assert_eq(q.waiting, 1);
    let (_, call) = q.next().unwrap();
    assert_eq(call.block, 2);
    assert(q.next().is_none());
}
