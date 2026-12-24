// A process init started and looks after: a server, a program or the
// shell.

pub const RETRIES: Word = 3; // starts again each may have

// In `pid`: no process, which no process number is. A call to one fails, as
// to any that is not there (E_NOPROC).
const DOWN: Word = -1;
const FINISHED: Word = -2; // it exited, not to be started again

#[derive(Copy, Clone)]
pub struct Child {
    pub pid: Word, // set once it has started
    tries: Word, // how often it has ended and was to start again
}

impl Child {
    pub fn new() -> Child {
        Child { pid: DOWN, tries: 0 }
    }

    pub fn is_up(self) -> bool {
        self.pid >= 0
    }

    pub fn given_up(self) -> bool {
        self.tries > RETRIES
    }

    // Whether it is down, and neither done nor given up on.
    pub fn may_start(self) -> bool {
        self.pid == DOWN && !self.given_up()
    }

    // It ended by itself, which uses up a start.
    pub fn ended(inout self) {
        self.pid = DOWN;
        self.tries += 1;
    }

    // Init ended it, which does not.
    pub fn stopped(inout self) {
        self.pid = DOWN;
    }

    pub fn finished(inout self) {
        self.pid = FINISHED;
    }

    // It cannot start: no use trying again.
    pub fn give_up(inout self) {
        self.tries = RETRIES + 1;
    }
}

#[test]
fn a_child_has_its_first_start_and_three_more() {
    let mut child = Child::new();
    let mut starts = 0;
    while child.may_start() {
        starts += 1;
        child.pid = 0; // a process number too
        assert(child.is_up() && !child.may_start());
        child.stopped(); // init's doing: costs nothing
        assert(child.may_start());
        child.pid = 7;
        child.ended();
        assert(!child.is_up());
    }
    assert_eq(starts, 1 + RETRIES);
    assert(child.given_up());
}

#[test]
fn one_that_finished_or_cannot_start_is_left_alone() {
    let mut child = Child::new();
    child.pid = 7;
    child.finished();
    assert(!child.is_up() && !child.may_start() && !child.given_up());
    let mut child = Child::new();
    child.give_up();
    assert(!child.is_up() && !child.may_start() && child.given_up());
}
