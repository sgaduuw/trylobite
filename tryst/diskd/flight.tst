// The command the disk is working on: whose it is, and what is to be done
// when it finishes.

use queue::Call;
use layout::IO_READ;

pub struct Flight {
    pub busy: bool, // there is one
    pub who: Word,
    // That process has ended since: the command is nobody's, though its
    // number may be another process's by now.
    pub gone: bool,
    pub op: Word,
    pub buffer: Word,
}

impl Flight {
    pub fn none() -> Flight {
        Flight { busy: false, who: 0, gone: false, op: 0, buffer: 0 }
    }

    pub fn begin(inout self, who: Word, call: Call) {
        self.busy = true;
        self.who = who;
        self.gone = false;
        self.op = call.op;
        self.buffer = call.buffer;
    }

    // Process `who` has ended.
    pub fn ended(inout self, who: Word) {
        if self.busy && who == self.who {
            self.gone = true;
        }
    }
}

#[test]
fn a_command_is_nobodys_once_its_process_ends() {
    let mut f = Flight::none();
    f.begin(7, Call { op: IO_READ, block: 1, buffer: 70 });
    f.ended(8); // another's end
    assert(f.busy && !f.gone);
    f.ended(7);
    assert(f.busy && f.gone); // the disk still works on it
    assert_eq(f.who, 7);
}

#[test]
fn a_process_with_the_number_of_one_that_ended_gets_its_own_answer() {
    let mut f = Flight::none();
    f.begin(7, Call { op: IO_READ, block: 1, buffer: 70 });
    f.ended(7);
    f.busy = false;
    f.begin(7, Call { op: IO_READ, block: 2, buffer: 71 });
    assert(!f.gone);
    assert_eq(f.op, IO_READ);
    assert_eq(f.buffer, 71);
}

#[test]
fn an_end_with_no_command_in_flight_marks_nothing() {
    let mut f = Flight::none();
    f.ended(0); // whose number Flight::none has
    assert(!f.gone);
}
