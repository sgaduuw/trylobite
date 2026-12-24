// The server's heap: where what it has taken ends. The kernel's break is
// in whole pages, so each thing taken goes on from the last, not from the
// break. What is taken is the taker's for good: the heap never gives it
// again, nor shrinks.
//
// A module of its own, not lib.tst's, so that frame.tst, whose rings come
// from it, has tests that need no kernel (tests.tst). Its one call, brk,
// answers in a0 alone, so it is builtin::sys, in place, rather than
// sys.tst's, whose leaves the test image has no host for.

use layout::BRK_QUERY;
use layout::E_NOMEM;
use layout::SYS_BRK;

pub struct Heap {
    end: Word, // the first tryte past what it has taken, an address
}

// Make the heap reach `end` (BRK_QUERY only asks): the break, or E_NOMEM.
fn brk(end: Word) -> Word {
    // SAFETY: names no memory the server holds; the kernel maps or refuses.
    unsafe { builtin::sys(SYS_BRK, end) }
}

impl Heap {
    // From the break; the server cannot serve without a heap, and ends if
    // the kernel gives none.
    pub fn new() -> Heap {
        let at = brk(BRK_QUERY);
        if at < 0 {
            trysrv::exit(E_NOMEM);
        }
        Heap { end: at }
    }

    // Room for a record of `size` trytes, word-aligned, at the heap's end,
    // which grows to hold it: the address of its first word's centre,
    // which is what a pointer to it holds (abi.md 1.2). At startup, which
    // ends the server if it cannot.
    pub fn record(inout self, size: Word) -> Word {
        // The least multiple of 3 above the end, a centre whose word's
        // first tryte, one below it, is at the end or past it: as fsd's
        // server() finds its own. The end is an address, so not negative,
        // and the division truncates.
        let at = (self.end + 3) / 3 * 3;
        // The tryte past the record: `size` is its stride, the trytes
        // from its first, one below the centre, on.
        let end = at - 1 + size;
        if brk(end) < 0 {
            trysrv::exit(E_NOMEM);
        }
        self.end = end;
        at
    }

    // Room for `n` trytes from the start of a word, as the assembly
    // server's windows were (the kernel's memcpy once took words only
    // when both ends started one; its tmove does not care): the address of
    // the first; None, taking nothing, if the heap cannot grow to hold
    // them.
    pub fn words(inout self, n: Word) -> Option[Word] {
        // A word starts at 3k - 1: on to the next such tryte. The heap's
        // end is an address, so not negative, and its remainders are the
        // machine's rem on it.
        let at = self.end + (3 - (self.end + 1) % 3) % 3;
        let end = at + n;
        if brk(end) < 0 {
            return None;
        }
        self.end = end;
        Some(at)
    }
}
