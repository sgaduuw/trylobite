// The reads that wait for input, one for each thread at most, since a
// thread has one call at a time. `who` is a thread's slot, which for a
// process's first thread is the process's number.

use layout::NPROC;

#[derive(Copy, Clone)]
pub struct Read {
    pub most: Word, // code points it takes: 0 if there is no read
    pub buffer: Word, // where they go, one to a tryte: the caller's
    pub getc: bool, // no buffer: one code point, as the answer
}

pub struct Readers {
    pub reads: [Read; NPROC], // each slot's
    pub waiting: Word, // how many there are
}

impl Readers {
    pub fn new() -> Readers {
        Readers { reads: [Read { most: 0, buffer: 0, getc: false }; NPROC], waiting: 0 }
    }

    // Slot `who`'s read waits.
    pub fn hold(inout self, who: Word, read: Read) {
        self.end(who); // none, or one whose thread has ended since
        self.reads[who] = read;
        self.waiting += 1;
    }

    // Slot `who` waits no more: whether it did.
    pub fn end(inout self, who: Word) -> bool {
        if self.reads[who].most == 0 {
            return false;
        }
        self.reads[who].most = 0;
        self.waiting -= 1;
        true
    }
}

// `waiting` is right whatever comes twice or out of turn.
#[test]
fn the_count_is_of_the_reads_there_are() {
    let mut readers = Readers::new();
    let mut seed = 7;
    let mut most = 0;
    let mut ended = 0;
    let mut again = 0;
    for step in 0..60 {
        seed = (seed * 1103 + 377) % 65537;
        let who = seed % 7 * 40; // few, so that they meet
        let was = readers.reads[who].most != 0;
        if step % 5 < 3 {
            readers.hold(who, Read { most: 1 + step, buffer: 0, getc: false });
            assert_eq(readers.reads[who].most, 1 + step);
            if was {
                again += 1;
            }
        } else {
            assert_eq(readers.end(who), was);
            assert_eq(readers.reads[who].most, 0);
            if was {
                ended += 1;
            }
        }
        let mut n = 0;
        for k in 0..NPROC {
            if readers.reads[k].most != 0 {
                n += 1;
            }
        }
        assert_eq(readers.waiting, n);
        most = most.max(n);
    }
    assert(most > 3 && ended > 3 && again > 3);
}
