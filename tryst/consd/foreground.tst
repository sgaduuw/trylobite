// Who has the console: the process that Ctrl-C and Ctrl-Z are for, and
// its group, whose reads are not background reads.

use layout::CTRL_C;
use layout::CTRL_Z;
use layout::NO_FOREGROUND;
use layout::SIGINT;
use layout::SIGTSTP;

pub struct Foreground {
    pub process: Word, // NO_FOREGROUND if the console is nobody's
    pub namer: Word, // the process that named it, whose authority a kill uses
    pub group: Word, // its group: negative if there is none
    pub leads: bool, // it leads that group, and stands for all of it
    keys: bool, // Ctrl-C and Ctrl-Z are keys to it
}

impl Foreground {
    pub fn nobody() -> Foreground {
        Foreground {
            process: NO_FOREGROUND,
            namer: NO_FOREGROUND,
            group: NO_FOREGROUND,
            leads: false,
            keys: false,
        }
    }

    // `process`, of `group`, named by `namer`. Init's group, 0, holds the
    // servers and is never signalled whole, so init stands for itself.
    pub fn of(process: Word, group: Word, namer: Word, keys: bool) -> Foreground {
        Foreground {
            process: process,
            namer: namer,
            group: group,
            leads: group == process && group != 0,
            keys: keys,
        }
    }

    // Whether a key may be a signal for it, so that all input is looked at
    // as it comes, wanted or not.
    pub fn takes_signals(self) -> bool {
        self.process >= 0 && !self.keys
    }

    // The signal code point `code` sends it, or 0.
    pub fn signal(self, code: Word) -> Word {
        if !self.takes_signals() {
            0
        } else if code == CTRL_C {
            SIGINT
        } else if code == CTRL_Z {
            SIGTSTP
        } else {
            0
        }
    }

    // Whether the console is nobody's once process `who` has ended: it was
    // the process that named the foreground, or the foreground itself. But
    // a group's leader may end while the rest of the group goes on.
    pub fn ends_with(self, who: Word) -> bool {
        who == self.namer || (who == self.process && !self.leads)
    }
}

#[test]
fn a_foreground_stands_for_the_group_it_leads() {
    assert(Foreground::of(5, 5, 2, false).leads);
    assert(!Foreground::of(5, 4, 2, false).leads);
    assert(!Foreground::of(0, 0, 0, false).leads); // init's: the servers'
    assert(!Foreground::of(5, -2, 2, false).leads); // it had ended
}

#[test]
fn keys_are_signals_for_a_foreground_that_takes_them() {
    let f = Foreground::of(5, 5, 2, false);
    assert(f.takes_signals());
    assert_eq(f.signal(CTRL_C), SIGINT);
    assert_eq(f.signal(CTRL_Z), SIGTSTP);
    assert_eq(f.signal('c'), 0);
    assert(Foreground::of(0, 0, 0, false).takes_signals());
    for f in [Foreground::of(5, 5, 2, true), Foreground::nobody()][..] {
        assert(!f.takes_signals());
        assert_eq(f.signal(CTRL_C), 0);
        assert_eq(f.signal(CTRL_Z), 0);
    }
}

#[test]
fn the_console_is_nobodys_once_its_foreground_or_namer_ends() {
    let member = Foreground::of(5, 4, 2, false);
    let leader = Foreground::of(5, 5, 2, false);
    assert(member.ends_with(5) && !leader.ends_with(5));
    assert(member.ends_with(2) && leader.ends_with(2)); // the namer
    assert(!member.ends_with(4) && !leader.ends_with(7)); // others
}
