// Memory: what a process's addresses are in the kernel (the Rust's mm.rs has
// the pages themselves).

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
use word::load;

extern fn rk_grow_stack(p: Word, pages: Word) -> Word;

// Half a page: a page's first tryte is this far below its centre.
const HALF: Word = PAGE / 2;

// Where address `a` of process or thread `p` is in the kernel, through the
// direct map, or 0 when it has nothing there. Its own page is the common case
// and needs no table; any other is whatever its leaf table maps there, if
// that is a page of RAM it owns (a device's registers, at a negative page, are
// not). An address in the stack's reach that it has no page for yet gets one,
// as a fault there would.
pub fn user_at(p: Proc, a: Word) -> Word {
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
    // SAFETY: the Rust's grow_stack (mm.rs), under the kernel lock. It
    // refuses what is below the stack's reach.
    if entry == 0 && leaf < 0 && unsafe { rk_grow_stack(p.addr(), -leaf) } != 0 {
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
}

// The caller's record of `n` trytes at `a`, words all but its first field's
// lead: None unless `a` is a word's address and all of it the caller's.
pub fn record(p: Proc, a: Word, n: Word) -> Option[Span] {
    if a % 3 != 0 {
        return None;
    }
    Span::of(p, a, -1, n)
}
