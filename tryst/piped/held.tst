// The reads and writes that wait, one for each process at most, since a
// process has one call at a time, and the slots they may be in.
//
// The server looks through them each time it holds a call or an end closes,
// and nearly every slot holds nothing, so it looks only from `lowest` to
// `highest`, which hold every waiting call: `hold` widens them, and a pass
// (begin, then keep for each call still waiting) sets them to the calls it
// leaves waiting. Bounds too wide cost steps; too narrow, a call nobody
// answers, so nothing else narrows them.

use layout::NPROC;

// A descriptor's read or write: which pipe, and on which end.
#[derive(Copy, Clone)]
pub struct Call {
    pub length: Word, // 0 once it is over: answered, or its process ended
    pub writes: bool,
    pub pipe: Word,
    pub buffer: Word, // the caller's
    pub done: Word, // of a write, how much has gone in
}

pub struct Held {
    pub calls: [Call; NPROC], // each process's
    pub lowest: Word, // the slots to look in: none if this is past
    pub highest: Word, // this
}

impl Held {
    pub fn new() -> Held {
        let none = Call { length: 0, writes: false, pipe: 0, buffer: 0, done: 0 };
        Held { calls: [none; NPROC], lowest: NPROC, highest: -1 }
    }

    // Process `who`'s call waits.
    pub fn hold(inout self, who: Word, call: Call) {
        self.calls[who] = call;
        self.keep(who);
    }

    // Process `who` has ended, and its call, if it had one, with it.
    pub fn forget(inout self, who: Word) {
        self.calls[who].length = 0;
    }

    // Start a pass over the slots from `lowest` to `highest` as they were:
    // it is to keep those whose call still waits.
    pub fn begin(inout self) {
        self.lowest = NPROC;
        self.highest = -1;
    }

    // Process `who`'s call still waits: the next pass looks there too.
    pub fn keep(inout self, who: Word) {
        self.lowest = self.lowest.min(who);
        self.highest = self.highest.max(who);
    }
}

// Against a table of every slot, over calls that come, are answered by a
// pass and end outside one: a pass must look in every slot a call waits in.
#[test]
fn a_pass_looks_wherever_a_call_waits() {
    let mut h = Held::new();
    let mut waits: [bool; NPROC] = [false; NPROC];
    let ends: [Word; 4] = [0, NPROC - 1, 1, NPROC - 2];
    let mut seed = 7;
    let mut found = 0;
    let mut empty = 0;
    for step in 0..150 {
        seed = (seed * 1103 + 377) % 65537;
        // One in four at an end of the table.
        let who = if seed % 4 == 0 { ends[seed / 4 % 4] } else { seed % NPROC };
        let what = seed / NPROC % 5;
        if what < 2 {
            h.hold(who, Call { length: 1, writes: false, pipe: 0, buffer: 0, done: 0 });
            waits[who] = true;
        } else if what == 2 {
            h.forget(who);
            waits[who] = false;
        } else {
            let lowest = h.lowest;
            let highest = h.highest;
            h.begin();
            for slot in 0..NPROC {
                assert(!waits[slot] || (lowest <= slot && slot <= highest));
            }
            for slot in lowest..highest + 1 {
                assert_eq(h.calls[slot].length != 0, waits[slot]);
                if waits[slot] {
                    found += 1;
                    // Every other pass answers them all, the rest a few.
                    if step % 2 == 0 || slot % 3 == 0 {
                        h.forget(slot);
                        waits[slot] = false;
                    } else {
                        h.keep(slot);
                    }
                }
            }
            if lowest > highest {
                empty += 1;
            }
        }
    }
    assert(found > 50 && empty > 3); // the passes did find calls, and none
}

// The bounds are as narrow as the calls a pass leaves.
#[test]
fn a_pass_leaves_bounds_no_wider_than_its_calls() {
    let mut h = Held::new();
    for who in [2, 5, 240][..] {
        h.hold(who, Call { length: 1, writes: false, pipe: 0, buffer: 0, done: 0 });
    }
    let lowest = h.lowest;
    let highest = h.highest;
    h.begin();
    assert_eq(lowest, 2);
    assert_eq(highest, 240);
    h.keep(5); // the others are answered
    let lowest = h.lowest;
    let highest = h.highest;
    h.begin();
    assert_eq(lowest, 5);
    assert_eq(highest, 5);
    let lowest = h.lowest;
    let highest = h.highest;
    h.begin();
    assert(lowest > highest);
}
