//! Memory: what a process's addresses are in the kernel (mm.rs has the
//! pages themselves).

use crate::layout::*;
use crate::proc::Proc;
use crate::word::{Word, addr, load_at};

/// Where address `a` of process `p` is in the kernel, through the direct
/// map, and how many trytes its page has from there; None when the
/// process has nothing there: no page of its own (image, block window,
/// heap) at that leaf entry.
pub fn uva(p: Proc, a: Word) -> Option<(*mut u8, Word)> {
    let at = user_at(p, a);
    (!at.is_null()).then(|| (at, page_left(a)))
}

/// uva's address alone, or null, for process or thread `p`: an Option of two values comes back
/// through memory, and copies between processes ask this for every page
/// they touch. Its own page is the common case and needs no table; any
/// other is whatever its leaf table maps there, if that is a page of RAM
/// it owns (a device's registers, at a negative page, are not). An
/// address in the stack's reach that it has no page for yet gets one
/// (mm::grow_stack), as a fault there would.
pub fn user_at(p: Proc, a: Word) -> *mut u8 {
    let p = p.space(); // a thread's memory is its process's
    let none = core::ptr::null_mut();
    let own = a - (V_USER - 9841); // trytes from its own page's first
    if own >= 0 && own < PAGE {
        // Its own page, where most of what the kernel reads is.
        return page_at(p.get(PCB_USERPG)).wrapping_offset((own - 9841) as isize);
    }
    let from = a - USER_LOW; // trytes from its lowest page's first
    if from < 0 || from >= USER_TOP - USER_LOW {
        return none;
    }
    // In 32 bits from here (below 3^17): a 64-bit division is a helper
    // call. Unsigned, the quotient and remainder are a `div` and a `rem`.
    // The remainder is of `from + PAGE`, the same number, so that LLVM
    // does not pair it with the division and make it `from - k * PAGE`,
    // a product that may wrap: about 16 instructions (detrytus
    // docs/rust.md), where the `add` is one.
    let from = from as u32;
    let k = (from / PAGE as u32) as i32; // the k-th page from its lowest
    // SAFETY: from < 3^17, far from u32's end.
    let off = (unsafe { from.unchecked_add(PAGE as u32) } % PAGE as u32) as i32;
    let leaf = page_at(p.get(PCB_LEAFPG));
    let mut entry = load_at(leaf, 3 * (k - LEAF_HALF as i32) as Word);
    if entry == 0 && k < LEAF_HALF as i32 && crate::mm::grow_stack(p, k - LEAF_HALF as i32) {
        // In the stack's reach (grow_stack refuses below it): its pages
        // come as anything reaches them, the kernel's copies included.
        entry = load_at(leaf, 3 * (k - LEAF_HALF as i32) as Word);
    }
    let page = ((entry - USER_FLAGS) as i32 / PAGE as i32) as Word;
    if page <= 0 || entry != pages(page) as Word + USER_FLAGS {
        return none; // nothing there, or not RAM of its own
    }
    page_at(page).wrapping_offset((off - 9841) as isize)
}

/// How many trytes the page of user address `a` has from `a` on, for an
/// address user_at found.
pub fn page_left(a: Word) -> Word {
    let off = (a - USER_LOW) as i32 % PAGE as i32;
    (PAGE as i32 - off) as Word
}

/// Physical page `page`'s centre, through the direct map. Every kernel
/// address is within ±2^31 (include/layout.s, MEM_MAX), so the product
/// is worked out in 32 bits.
#[inline(always)]
pub fn page_at(page: Word) -> *mut u8 {
    addr(pages(page).wrapping_add(DMAP as i32) as Word)
}

/// `n` pages' worth of trytes, for `n` from 0 to MEM_MAX: below 2^31.
/// A product that may not wrap (`mul nuw`) is one instruction, where
/// one that wraps at 32 bits is ten (detrytus docs/rust.md).
#[inline(always)]
pub fn pages(n: Word) -> i32 {
    unsafe { (n as u32).unchecked_mul(PAGE as u32) as i32 }
}
