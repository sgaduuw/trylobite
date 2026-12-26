// Memory: what a process's addresses are in the kernel (space.tst maps
// them).

use layout::DMAP;
use layout::LEAF_HALF;
use layout::PAGE;
use layout::PCB_LEAFPG;
use layout::PCB_USERPG;
use layout::USER_FLAGS;
use layout::USER_LOW;
use layout::USER_TOP;
use layout::V_USER;
use proc::Proc;
use space::grow_stack;
use word::copy;
use word::load;

// Half a page: a page's first tryte is this far below its centre.
const HALF: Word = PAGE / 2;

// Where address `a` of process or thread `p` is in the kernel, through the
// direct map, or 0 when it has nothing there. Its own page is the common case
// and needs no table; any other is whatever its leaf table maps there, if
// that is a page of RAM it owns (a device's registers, at a negative page, are
// not). An address in the stack's reach that it has no page for yet gets one,
// as a fault there would.
pub fn user_at(p: Proc, a: Word) -> Word {
    lookup(p, a, true)
}

// user_at, but an address with no page yet stays 0: what a copy made without
// the kernel lock uses, as growing a stack takes pages (ipc.tst, copy_call).
pub fn user_have(p: Proc, a: Word) -> Word {
    lookup(p, a, false)
}

fn lookup(p: Proc, a: Word, grows: bool) -> Word {
    let p = p.space(); // a thread's memory is its process's
    let own = a - (V_USER - HALF); // trytes from its own page's first
    if own >= 0 && own < PAGE {
        return page_at(p.get(PCB_USERPG)) + own - HALF;
    }
    let above = a - USER_LOW; // trytes from its lowest page's first
    if above < 0 || above >= USER_TOP - USER_LOW {
        return 0;
    }
    let leaf = above / PAGE - LEAF_HALF; // its page's leaf entry
    let at = page_at(p.get(PCB_LEAFPG)) + 3 * leaf;
    let mut entry = load(at);
    // grow_stack refuses what is below the stack's reach.
    if entry == 0 && grows && leaf < 0 && grow_stack(p, -leaf) {
        entry = load(at);
    }
    let centre = entry - USER_FLAGS; // of the physical page
    if centre <= 0 || centre % PAGE != 0 {
        return 0; // nothing there, or not RAM of its own
    }
    centre + DMAP + above % PAGE - HALF
}

// How many trytes the page of user address `a` has from `a` on, for an
// address user_at found.
pub fn page_left(a: Word) -> Word {
    PAGE - (a - USER_LOW) % PAGE
}

// Physical page `page`'s centre, through the direct map.
pub fn page_at(page: Word) -> Word {
    page * PAGE + DMAP
}

// Physical page `page`'s first tryte.
pub fn first(page: Word) -> Word {
    page_at(page) - HALF
}

// A call's record in the caller's memory, as its offsets see it: the caller's
// `a + off` is at `low + off` below `cut`, and at `high + off` from it on.
#[derive(Copy, Clone)]
pub struct Span {
    cut: Word,
    low: Word,
    high: Word,
}

impl Span {
    // The caller's `n` trytes from `a + first`, `n` at most a page, on one
    // page of its own or across two (#256); None if any of them is not its
    // own. An aligned word never crosses a page: every page starts 2 above a
    // multiple of 3, as V_USER - 9841 does.
    pub fn of(p: Proc, a: Word, first: Word, n: Word) -> Option[Span] {
        let low = user_at(p, a + first);
        if low == 0 {
            return None;
        }
        let left = page_left(a + first);
        let cut = first + left;
        let high = if left < n { user_at(p, a + cut) } else { low };
        if high == 0 {
            return None;
        }
        Some(Span { cut: cut, low: low - first, high: high - cut })
    }

    // Where the caller's `a + off` is in the kernel.
    pub fn at(self, off: Word) -> Word {
        if off < self.cut { self.low + off } else { self.high + off }
    }

    // Copy the kernel's `n` trytes at `src` to the caller's `a + off` on, all of
    // them within the span, in at most two pieces: a record that is as the caller
    // gets it costs half the steps of its words one by one.
    pub fn put(self, off: Word, src: Word, n: Word) {
        let m = builtin::max(builtin::min(self.cut - off, n), 0);
        copy(self.at(off), src, m);
        copy(self.at(off + m), src + m, n - m);
    }
}

// The caller's record of `n` trytes at `a`, words all but its first field's
// lead: None unless `a` is a word's address and all of it the caller's.
pub fn record(p: Proc, a: Word, n: Word) -> Option[Span] {
    if a % 3 != 0 {
        return None;
    }
    Span::of(p, a, -1, n)
}
