// The sends, or the receives, that wait for the device: one for each
// process at most, since a process has one call at a time. They are taken
// in process order after the last one taken, so that no process waits
// while another is served twice.

use layout::NPROC;

// What a send or a receive asks for.
#[derive(Copy, Clone)]
pub struct Call {
    pub length: Word, // the frame's, or the buffer's size: never 0
    pub buffer: Word, // the caller's frame, or its buffer
}

pub struct Queue {
    // Each process's waiting call: its length, 0 for none, and its buffer.
    lengths: [Word; NPROC],
    buffers: [Word; NPROC],
    // How many wait: with none there is nothing to look for.
    waiting: Word,
    // The slots a waiting call may be in. The IP server is most often the
    // only caller, and a look through all NPROC slots for its one call
    // would cost more than the rest of the server's work. The only call
    // waiting has them to itself; another widens them to take it in. They
    // never narrow while any waits: a slot in them that holds nothing
    // costs a look, never a call.
    lowest: Word,
    highest: Word,
    // Whose call was taken last.
    last: Word,
}

impl Queue {
    pub fn new() -> Queue {
        Queue {
            lengths: [0; NPROC],
            buffers: [0; NPROC],
            waiting: 0,
            lowest: 0,
            highest: 0,
            last: NPROC - 1,
        }
    }

    // Keep process `who`'s call.
    pub fn put(inout self, who: Word, call: Call) {
        if self.lengths[who] == 0 {
            self.waiting += 1;
        }
        self.lengths[who] = call.length;
        self.buffers[who] = call.buffer;
        if self.waiting == 1 {
            self.lowest = who;
            self.highest = who;
        } else if who < self.lowest {
            self.lowest = who;
        } else if who > self.highest {
            self.highest = who;
        }
    }

    // Process `who` has ended, and its waiting call, if it had one, with
    // it.
    pub fn forget(inout self, who: Word) {
        if self.lengths[who] != 0 {
            self.lengths[who] = 0;
            self.waiting -= 1;
        }
    }

    pub fn is_empty(self) -> bool {
        self.waiting == 0
    }

    // Take the next waiting call, and whose it is.
    pub fn next(inout self) -> Option[(Word, Call)] {
        if self.waiting == 0 {
            return None;
        }
        let mut who = self.last;
        for _ in self.lowest..self.highest + 1 {
            who += 1;
            if who < self.lowest || who > self.highest {
                who = self.lowest;
            }
            let length = self.lengths[who];
            if length != 0 {
                self.forget(who);
                self.last = who;
                return Some((who, Call { length: length, buffer: self.buffers[who] }));
            }
        }
        None
    }
}

#[test]
fn calls_are_taken_in_process_order_after_the_last() {
    let mut q = Queue::new();
    q.put(4, Call { length: 40, buffer: 400 });
    let (who, _) = q.next().unwrap();
    assert_eq(who, 4);
    q.put(0, Call { length: 70, buffer: 700 });
    q.put(NPROC - 1, Call { length: 60, buffer: 600 });
    q.put(5, Call { length: 50, buffer: 500 });
    let (who, call) = q.next().unwrap();
    assert_eq(who, 5);
    assert_eq(call.length, 50);
    assert_eq(call.buffer, 500);
    // Asked again at once: after those that have waited.
    q.put(5, Call { length: 51, buffer: 501 });
    let (who, call) = q.next().unwrap();
    assert_eq(who, NPROC - 1);
    assert_eq(call.length, 60);
    assert_eq(call.buffer, 600);
    let (who, _) = q.next().unwrap();
    assert_eq(who, 0);
    let (who, call) = q.next().unwrap();
    assert_eq(who, 5);
    assert_eq(call.length, 51);
    assert_eq(call.buffer, 501);
    assert(q.next().is_none());
}

#[test]
fn the_first_look_starts_at_process_0() {
    let mut q = Queue::new();
    q.put(1, Call { length: 14, buffer: 1 });
    q.put(0, Call { length: 14, buffer: 0 });
    let (who, _) = q.next().unwrap();
    assert_eq(who, 0);
}

#[test]
fn a_call_forgotten_is_not_taken() {
    let mut q = Queue::new();
    q.put(3, Call { length: 14, buffer: 0 });
    q.put(4, Call { length: 15, buffer: 0 });
    q.forget(3);
    q.forget(3); // none waits now: the count stays
    q.forget(9);
    assert(!q.is_empty());
    let (who, _) = q.next().unwrap();
    assert_eq(who, 4);
    assert(q.is_empty());
    assert(q.next().is_none());
}

#[test]
fn a_process_has_one_call_and_the_later_one_stands() {
    let mut q = Queue::new();
    q.put(3, Call { length: 14, buffer: 0 });
    q.put(3, Call { length: 15, buffer: 1 });
    let (_, call) = q.next().unwrap();
    assert_eq(call.length, 15);
    assert_eq(call.buffer, 1);
    assert(q.is_empty());
}

// Against a lap of every slot, over calls that come, go and are taken in
// no order: the slots looked at must always hold every waiting call.
#[test]
fn it_finds_what_a_lap_of_every_slot_would() {
    let mut q = Queue::new();
    let mut held: [Word; NPROC] = [0; NPROC];
    let mut last = NPROC - 1;
    let mut taken = 0;
    let mut seed = 7;
    for step in 1..400 {
        seed = (seed * 1103 + 377) % 65537;
        let who = seed % NPROC;
        let what = seed / NPROC % 5;
        if what < 2 {
            q.put(who, Call { length: step, buffer: 0 });
            held[who] = step;
        } else if what == 2 {
            q.forget(who);
            held[who] = 0;
        } else {
            let mut expected = -1;
            for k in 1..NPROC + 1 {
                let slot = (last + k) % NPROC;
                if held[slot] != 0 {
                    expected = slot;
                    break;
                }
            }
            match q.next() {
                Some((found, call)) => {
                    assert_eq(found, expected);
                    assert_eq(call.length, held[found]);
                    held[found] = 0;
                    last = found;
                    taken += 1;
                }
                None => assert_eq(expected, -1),
            }
        }
    }
    assert(taken > 50); // the test did take calls
}
