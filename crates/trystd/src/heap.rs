//! The heap, trystd's global allocator, so that a program may use
//! `alloc` (`Vec`, `String`, `Box`, `format!`).
//!
//! The memory comes from the kernel's `brk` (crates/trysys), which
//! maps whole pages from the page after the program's image (where
//! `brk(BRK_QUERY)` says the heap starts) and never takes them back. Free
//! blocks are a list in address order, each starting with its size and
//! the next block's address; an allocation takes the first that fits
//! and leaves what is left over on the list. A block given back goes on
//! a second list, PENDING, in any order, at no cost; the next
//! allocation sorts those by address and merges them into the first in
//! one pass, each with the free blocks either side of it. The list it
//! finds is the one giving each back in its place would have made, but
//! N blocks freed together cost N log N, not a walk of the list each
//! (rsort's 10,000 strings, freed in sorted order, so scattered: about
//! a third of `make benchmark`). Sizes and addresses
//! are multiples of UNIT, so a free block always has room for its two
//! fields. Threads share the heap, so once there are any each call
//! holds LOCK.
//!
//! Every `unsafe fn` below is called with LOCK held, by GlobalAlloc's
//! methods: LIST, PENDING and TOP are then the caller's alone, and each
//! block on a list is free memory of the heap's, a unit or more.

use core::alloc::{GlobalAlloc, Layout};
use core::ptr::null_mut;

use trynum::Word;

use crate::sync::LibLock;
use crate::sys;

/// Bytes (trytes) per unit: room for a free block's size and link.
const UNIT: usize = 2 * core::mem::size_of::<usize>();

struct Free {
    size: usize,
    next: *mut Free,
}

struct Heap;

static mut LIST: *mut Free = null_mut();
/// Blocks given back since the last allocation, in no order.
static mut PENDING: *mut Free = null_mut();
/// The break, rounded up to a unit: where the heap ends; 0 before the
/// first allocation asks the kernel.
static mut TOP: usize = 0;
/// Held by the thread in an allocator call: LIST and TOP are its.
static LOCK: LibLock = LibLock::new();

fn round(n: usize, to: usize) -> usize {
    (n + to - 1) / to * to
}

/// Give the block at `at`, `size` bytes, back: on PENDING, for
/// `settle` to merge into the list.
/// SAFETY: the caller holds LOCK (the module's note).
/// `at` starts `size` bytes of the heap's that no one holds.
unsafe fn give(at: usize, size: usize) {
    unsafe {
        let block = at as *mut Free;
        (*block).size = size;
        (*block).next = PENDING;
        PENDING = block;
    }
}

/// Merge PENDING into the list: sorted by address, each block joined to
/// a free neighbour it touches. The walk stops at the last of them.
/// SAFETY: the caller holds LOCK (the module's note).
unsafe fn settle() {
    unsafe {
        if PENDING.is_null() {
            return;
        }
        let mut give = sort(PENDING);
        PENDING = null_mut();
        let mut list = LIST;
        let mut tail: *mut Free = null_mut();
        while !give.is_null() {
            let block = if list.is_null() || (give as usize) < (list as usize) {
                let b = give;
                give = (*b).next;
                b
            } else {
                let b = list;
                list = (*b).next;
                b
            };
            if tail.is_null() {
                LIST = block;
                tail = block;
            } else if tail as usize + (*tail).size == block as usize {
                (*tail).size += (*block).size;
            } else {
                (*tail).next = block;
                tail = block;
            }
        }
        // The rest of the list is in order already; only its first block
        // may touch the last one placed.
        if !list.is_null() && tail as usize + (*tail).size == list as usize {
            (*tail).size += (*list).size;
            list = (*list).next;
        }
        (*tail).next = list;
    }
}

/// The blocks from `head` on, sorted by address: a merge sort of the
/// links, taking no memory.
/// SAFETY: `head` starts a null-ended chain of free blocks, off both
/// lists, so this call alone links them.
unsafe fn sort(head: *mut Free) -> *mut Free {
    unsafe {
        if head.is_null() || (*head).next.is_null() {
            return head;
        }
        // Split after the middle: `slow` ends at the first half's end.
        let (mut slow, mut fast) = (head, (*head).next);
        while !fast.is_null() && !(*fast).next.is_null() {
            slow = (*slow).next;
            fast = (*(*fast).next).next;
        }
        let back = (*slow).next;
        (*slow).next = null_mut();
        let (mut a, mut b) = (sort(head), sort(back));
        let mut first: *mut Free = null_mut();
        let mut tail: *mut Free = null_mut();
        while !a.is_null() && !b.is_null() {
            let next = if (a as usize) < (b as usize) {
                let n = a;
                a = (*a).next;
                n
            } else {
                let n = b;
                b = (*b).next;
                n
            };
            if tail.is_null() {
                first = next;
            } else {
                (*tail).next = next;
            }
            tail = next;
        }
        (*tail).next = if a.is_null() { b } else { a };
        first
    }
}

/// Take `size` bytes at a multiple of `align` from the list, or null.
/// SAFETY: the caller holds LOCK (the module's note).
unsafe fn take(size: usize, align: usize) -> *mut u8 {
    unsafe {
        settle();
        let mut prev: *mut Free = null_mut();
        let mut cur = LIST;
        while !cur.is_null() {
            let at = cur as usize;
            let len = (*cur).size;
            let start = round(at, align);
            if start + size <= at + len {
                let next = (*cur).next;
                if prev.is_null() {
                    LIST = next;
                } else {
                    (*prev).next = next;
                }
                if start > at {
                    give(at, start - at);
                }
                if start + size < at + len {
                    give(start + size, at + len - start - size);
                }
                return start as *mut u8;
            }
            prev = cur;
            cur = (*cur).next;
        }
        null_mut()
    }
}

/// Ask the kernel for at least `more` bytes past the top, and put them
/// on the list: false if it has no more to give.
/// SAFETY: the caller holds LOCK (the module's note).
unsafe fn grow(more: usize) -> bool {
    unsafe {
        if TOP == 0 {
            TOP = round(trysys::brk(Word::ZERO).to_usize().unwrap_or(0), UNIT);
        }
        let end = match trysys::brk(sys::len(TOP + more)).to_usize() {
            Some(end) if end >= TOP + more => end / UNIT * UNIT,
            _ => return false,
        };
        give(TOP, end - TOP);
        TOP = end;
        true
    }
}

// SAFETY: each method holds LOCK around the functions below, which
// give a block of the layout's size and alignment to one holder.
unsafe impl GlobalAlloc for Heap {
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        LOCK.lock();
        // SAFETY: LOCK is held.
        let p = unsafe { alloc(l) };
        LOCK.unlock();
        p
    }

    // SAFETY: GlobalAlloc's own contract; `p` came from `alloc` with `l`.
    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        LOCK.lock();
        // SAFETY: LOCK is held.
        unsafe { dealloc(p, l) };
        LOCK.unlock();
    }

    // SAFETY: as `dealloc`'s.
    unsafe fn realloc(&self, p: *mut u8, l: Layout, new: usize) -> *mut u8 {
        LOCK.lock();
        // SAFETY: LOCK is held.
        let q = unsafe { realloc(p, l, new) };
        LOCK.unlock();
        q
    }
}

/// SAFETY: the caller holds LOCK (the module's note).
unsafe fn alloc(l: Layout) -> *mut u8 {
    let size = round(l.size().max(1), UNIT);
    let align = l.align().max(UNIT);
    // SAFETY: as this function's.
    unsafe {
        let p = take(size, align);
        if !p.is_null() || !grow(size + align) {
            return p;
        }
        take(size, align)
    }
}

/// SAFETY: the caller holds LOCK (the module's note).
/// `p` is a block this heap gave with `l`.
unsafe fn dealloc(p: *mut u8, l: Layout) {
    unsafe { give(p as usize, round(l.size().max(1), UNIT)) }
}

/// In place when it can be: shrinking gives the tail back, and growing
/// takes what follows the block if that is free, or more from the
/// kernel if the block ends the heap, so that a Vec growing at the top
/// of the heap is never copied. Else as GlobalAlloc's own.
/// SAFETY: the caller holds LOCK (the module's note).
/// `p` is a block this heap gave with `l`.
unsafe fn realloc(p: *mut u8, l: Layout, new: usize) -> *mut u8 {
    let at = p as usize;
    let old = round(l.size().max(1), UNIT);
    let want = round(new.max(1), UNIT);
    // SAFETY: as this function's.
    unsafe {
        if want <= old {
            if want < old {
                give(at + want, old - want);
            }
            return p;
        }
        if at + old == TOP && grow(want - old) {
            // The new pages are on the list now, next to the block.
        }
        if take_at(at + old, want - old) {
            return p;
        }
        let q = alloc(Layout::from_size_align_unchecked(new, l.align()));
        if !q.is_null() {
            core::ptr::copy_nonoverlapping(p, q, l.size());
            dealloc(p, l);
        }
        q
    }
}

/// Take exactly the `size` bytes at `at` from the list, if a free block
/// holds them all: true if it did.
/// SAFETY: the caller holds LOCK (the module's note).
unsafe fn take_at(at: usize, size: usize) -> bool {
    unsafe {
        settle();
        let mut prev: *mut Free = null_mut();
        let mut cur = LIST;
        while !cur.is_null() && (cur as usize) < at {
            prev = cur;
            cur = (*cur).next;
        }
        if cur as usize != at || (*cur).size < size {
            return false;
        }
        let (len, next) = ((*cur).size, (*cur).next);
        if prev.is_null() {
            LIST = next;
        } else {
            (*prev).next = next;
        }
        if len > size {
            give(at + size, len - size);
        }
        true
    }
}

// A host test has no brk to grow into: it keeps std's heap.
#[cfg(not(test))]
#[global_allocator]
static HEAP: Heap = Heap;
