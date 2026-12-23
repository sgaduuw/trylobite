// The frame the device is sending: whose send it is.

pub struct Flight {
    pub busy: bool, // there is one
    pub who: Word,
    // That process has ended since: the send is nobody's, though its
    // number may be another process's by now.
    pub gone: bool,
}

impl Flight {
    pub fn none() -> Flight {
        Flight { busy: false, who: 0, gone: false }
    }

    pub fn begin(inout self, who: Word) {
        self.busy = true;
        self.who = who;
        self.gone = false;
    }

    // Process `who` has ended.
    pub fn ended(inout self, who: Word) {
        if self.busy && who == self.who {
            self.gone = true;
        }
    }
}

#[test]
fn a_send_is_nobodys_once_its_process_ends() {
    let mut f = Flight::none();
    f.begin(7);
    f.ended(8); // another's end
    assert(f.busy && !f.gone);
    f.ended(7);
    assert(f.busy && f.gone); // the device still sends it
    assert_eq(f.who, 7);
}

#[test]
fn a_process_with_the_number_of_one_that_ended_gets_its_own_answer() {
    let mut f = Flight::none();
    f.begin(7);
    f.ended(7);
    f.busy = false;
    f.begin(7);
    assert(!f.gone);
}
