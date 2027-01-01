// Address spaces: a process's page tables, and the pages it gets as it goes: its
// stack, block windows and heap (docs/kernel.md, Memory). mem.tst reads them.
//
// PAGES guards the leaf tables' entries and PCB_STACK, PCB_HEAP and PCB_MAPPED
// (design 3.2). A leaf entry goes only from 0 to a page while the process
// lives, so a reader that takes no lock (mem.tst, lookup) and finds one non-
// zero has found it for good; put stores it in release order, after the page it
// maps was cleared, and the reader's use of it as an address is ordered after
// its load (detrytus isa.md 5.5, rule 7). The root and mid entries and the
// other fields are set once, by make, and the three cleared by spawn's claim,
// before anything else can see the process. Pages are cleared outside PAGES:
// threads of one process growing the same part at once each clear a page, and
// the one whose entry lands second gives its page back.

use layout::BRK_QUERY;
use layout::CAUSE_DIV_ZERO;
use layout::CAUSE_LOAD_PAGE;
use layout::CAUSE_STORE_PAGE;
use layout::DMAP;
use layout::DMAP_PTE;
use layout::DMAP_SUPERS;
use layout::E_FAULT;
use layout::E_INVAL;
use layout::E_NOMEM;
use layout::E_PERM;
use layout::KLEAF_PTR;
use layout::LEAF_HALF;
use layout::NWIN;
use layout::PAGE;
use layout::PCB_A1;
use layout::PCB_HEAP;
use layout::PCB_IMAGE;
use layout::PCB_LEAFPG;
use layout::PCB_MAPPED;
use layout::PCB_MIDPG;
use layout::PCB_PTBR;
use layout::PCB_ROOTPG;
use layout::PCB_STACK;
use layout::PCB_USERPG;
use layout::PTE_PTR;
use layout::STACK_LEAF;
use layout::SUPER;
use layout::USER_FLAGS;
use layout::USER_LOW;
use layout::USER_TOP;
use layout::V_USER;
use lock;
use kdata;
use mem::page_at;
use mem::user_at;
use pages;
use proc::Proc;
use signal;
use wait;
use word::load;
use word::store;
use word::store_release;

// Physical page `page` as a page table entry holds it, with `flags`, and the
// page an entry of a process's own holds.
fn entry_of(page: Word, flags: Word) -> Word {
    page * PAGE + flags
}

fn page_of(entry: Word) -> Word {
    debug_assert((entry - USER_FLAGS) % PAGE == 0 && entry > PAGE);
    (entry - USER_FLAGS) / PAGE
}

// Where leaf entry `e` of process `own` is: 0 is its own page's, at V_USER.
fn leaf(own: Proc, e: Word) -> Word {
    debug_assert(e >= -LEAF_HALF && e <= LEAF_HALF);
    page_at(own.get(PCB_LEAFPG)) + 3 * e
}

// Store `entry` at leaf entry `e` of process `own`, under PAGES, unless one is
// there already: true if it was stored.
fn put(own: Proc, e: Word, entry: Word) -> bool {
    debug_assert(lock::held(kdata::pages_lk()));
    let at = leaf(own, e);
    if load(at) != 0 {
        return false; // another thread's, first
    }
    store_release(at, entry);
    true
}

// Map `page`, which the caller took, at leaf entry `e` of process `own`, or give
// it back if another of its threads mapped one there first.
fn map(own: Proc, e: Word, page: Word) {
    pages::lock();
    let mapped = put(own, e, entry_of(page, USER_FLAGS));
    if mapped {
        own.set(PCB_MAPPED, own.get(PCB_MAPPED) + 1);
    } else {
        lock::count(kdata::pages_back()); // for tests: the race was run
    }
    pages::unlock();
    if !mapped {
        pages::free(page);
    }
}

// Map a device's registers, `entry`, at leaf entry `e` of driver `own`, which
// has none there (devices.tst, drive).
pub fn map_device(own: Proc, e: Word, entry: Word) {
    pages::lock();
    let mapped = put(own, e, entry);
    pages::unlock();
    debug_assert(mapped);
}

// Raise field `f` of process `own` to `n`, under PAGES, and give what it is
// now: another of its threads may have raised it further. Every entry below
// `n` is mapped.
fn raise(own: Proc, f: Word, n: Word) -> Word {
    pages::lock();
    let now = builtin::max(own.get(f), n);
    own.set(f, now);
    pages::unlock();
    now
}

// The tables of new process `s`, and its image's pages, `above` of them past its
// own: copies of the build's, from page `image` on, or with `image` 0 zeroed, for
// what loads it to fill. The caller has reserved the pages (pages.tst).
pub fn make(s: Proc, image: Word, above: Word) {
    let root = pages::alloc();
    let mid = pages::alloc();
    s.set(PCB_ROOTPG, root);
    s.set(PCB_MIDPG, mid);
    s.set(PCB_LEAFPG, pages::alloc());
    s.set(PCB_PTBR, ptbr(s, s));
    store(page_at(root), entry_of(mid, PTE_PTR)); // its entry 0
    // Mid entries: -16 to -1 the direct map, 0 the kernel, 1 the process.
    let m = page_at(mid);
    let mut e = DMAP_PTE;
    for k in -DMAP_SUPERS..0 {
        store(m + 3 * k, e);
        e += SUPER;
    }
    store(m, KLEAF_PTR);
    store(m + 3, entry_of(s.get(PCB_LEAFPG), PTE_PTR));
    for k in 0..above + 1 {
        map(s, k, if image != 0 { pages::copy_of(image + k) } else { pages::alloc() });
    }
    s.set(PCB_USERPG, page_of(load(leaf(s, 0))));
    s.set(PCB_IMAGE, above + 1);
}

// The page table base for slot `t` in the address space of process `own`: its
// ASID is its slot plus 1, mode +.
pub fn ptbr(t: Proc, own: Proc) -> Word {
    own.get(PCB_ROOTPG) * PAGE + 3 * t.pid() + 4
}

// Give back the pages of process `own`, whose address space no hart uses: its
// image's and its heap's, leaf entries 0 on, its stack's, below them, and its
// block windows', from -LEAF_HALF.
pub fn free(own: Proc) {
    for e in -own.get(PCB_STACK)..own.get(PCB_IMAGE) + own.get(PCB_HEAP) {
        pages::free(page_of(load(leaf(own, e))));
    }
    for k in 0..NWIN {
        let page = window_page(own, k);
        if page != 0 {
            pages::free(page);
        }
    }
    pages::free(own.get(PCB_ROOTPG));
    pages::free(own.get(PCB_MIDPG));
    pages::free(own.get(PCB_LEAFPG));
}

// How many pages the stack takes below the process's own page to reach address
// `a`, any word: 0 when `a` is not below it, or not a process's at all.
pub fn stack_pages(a: Word) -> Word {
    let bottom = V_USER - PAGE / 2; // its own page's first tryte
    if a >= bottom || a < USER_LOW { 0 } else { (bottom - a + PAGE - 1) / PAGE }
}

// Map process `own`'s stack `need` pages down, zeroed pages from below the lowest
// it has; true if it reaches there now, false past STACK_LEAF or out of memory.
// Without K (C4b) another thread may grow it meanwhile. PCB_STACK is read under
// PAGES: the take is an acquire, so what the caller loads after a true comes
// after the maps that raise followed (mem::lookup reloads the entry; a plain
// load orders no later load, detrytus isa.md 5.5). And a refused reserve reads
// it again: if another thread grew the stack since, the need is smaller and
// is asked for again (PCB_STACK only rises, so this ends); if not, it looks at
// the page the caller wants, which the other may have mapped before its raise.
pub fn grow_stack(own: Proc, need: Word) -> bool {
    let mut have = stack_of(own);
    if need <= have {
        return true;
    }
    lock::hold_ticks(kdata::grow_hold()); // another thread's window, in tests
    if need > -STACK_LEAF {
        return false;
    }
    while !pages::reserve(need - have) {
        let now = stack_of(own);
        if now == have {
            // ponytail: a grower that reserved the last pages but has not
            // mapped this one yet still ends the caller; a count of growers
            // in flight in the PCB, waited on here, would close that.
            return load(leaf(own, -need)) != 0; // the caller reloads the same word
        }
        have = now;
        if need <= have {
            return true;
        }
    }
    stack_to(own, have, need);
    true
}

// Process `own`'s PCB_STACK, read under PAGES (grow_stack).
fn stack_of(own: Proc) -> Word {
    pages::lock();
    let have = own.get(PCB_STACK);
    pages::unlock();
    have
}

// Map process `own`'s stack from `have` pages down to `need`, from the
// `need - have` pages the caller reserved for that. `have` is what the caller
// read when it reserved, not PCB_STACK now: another thread may have grown the
// stack since, and each page reserved is then mapped or given back (map).
pub fn stack_to(own: Proc, have: Word, need: Word) {
    for k in have + 1..need + 1 {
        map(own, -k, pages::alloc());
    }
    raise(own, PCB_STACK, need);
}

// Thread `p` faulted at `a`: true if it goes on. A load or store fault on a page
// it has is spurious and goes on; one into a page of the stack's reach it does
// not have yet maps the pages down to there; and a division by zero the thread
// catches runs its SIGFPE handler. Anything else ends the process.
pub fn fault(p: Proc, cause: Word, a: Word) -> bool {
    if cause == CAUSE_DIV_ZERO {
        return signal::fault(p);
    }
    if !page_fault(cause) {
        return false;
    }
    let own = p.space();
    if mapped(own, a) {
        return true; // spurious: the access walks again
    }
    // Not `need > PCB_STACK`: without K (C4b) another thread may have mapped
    // this page and raised PCB_STACK since the look above, and a page under
    // it is mapped (raise comes after the maps), so grow_stack's true is a
    // walk again, not an end.
    let need = stack_pages(a);
    need != 0 && grow_stack(own, need)
}

// Whether a fault of `cause` is a load's or a store's on a page: the faults
// that run without K (kernel/trap.s, ktrap, which tests the same two causes;
// lib.tst's fault asserts each to the other, C4b).
pub fn page_fault(cause: Word) -> bool {
    cause == CAUSE_LOAD_PAGE || cause == CAUSE_STORE_PAGE
}

// Whether user address `a` of process `own` has a leaf entry. A page fault on
// one is spurious: a thread, this one or another, made it valid after this
// hart's walk missed it, which a walk may do finitely often (detrytus isa.md
// 9.7, since 0.19). Every user leaf entry lets user code load and store
// (USER_FLAGS, devices.tst's FLAGS), so no load or store fault on one is real.
// A fetch fault is not retried: code fetched from a page mapped since needs
// fence.i anyway, and no program runs any.
fn mapped(own: Proc, a: Word) -> bool {
    let e = leaf_of(a);
    e != NO_LEAF && load(leaf(own, e)) != 0
}

// No leaf entry: what leaf_of answers outside USER_LOW..USER_TOP.
pub const NO_LEAF: Word = LEAF_HALF + 1;

// The leaf entry of user address `a`, or NO_LEAF: the one decode for mapped and
// mem::lookup, which each decide what an entry they find is worth.
pub fn leaf_of(a: Word) -> Word {
    let above = a - USER_LOW;
    if above < 0 || above >= USER_TOP - USER_LOW { NO_LEAF } else { above / PAGE - LEAF_HALF }
}

// Window `w`'s page in process `own`, 0 for none, or no such window: `w` is any
// word.
pub fn window_page(own: Proc, w: Word) -> Word {
    if w < 0 || w >= NWIN {
        return 0;
    }
    let entry = load(leaf(own, w - LEAF_HALF));
    if entry == 0 { 0 } else { page_of(entry) }
}

// window(k): give the caller block window a1, a zeroed page at V_BLOCK + PAGE * a1,
// unless it has one there already.
pub fn window(p: Proc) -> Word {
    let k = p.get(PCB_A1);
    let own = p.space(); // a thread's windows are its process's
    if k < 0 || k >= NWIN {
        return E_INVAL;
    }
    if window_page(own, k) != 0 {
        return 0;
    }
    lock::hold_ticks(kdata::grow_hold()); // another thread's window, in tests
    if !pages::reserve(1) {
        return E_NOMEM;
    }
    map(own, k - LEAF_HALF, pages::alloc());
    0
}

// brk(end): make the caller's heap reach end, a page at a time from its start, the
// page after its image, and give back the break. It never shrinks: an end inside
// it, or BRK_QUERY, only asks. All the pages it needs, or none.
pub fn brk(p: Proc) -> Word {
    let own = p.space(); // a thread's heap is its process's
    let end = p.get(PCB_A1);
    let base = own.get(PCB_IMAGE); // its first leaf entry
    let start = V_USER - PAGE / 2 + base * PAGE;
    let have = own.get(PCB_HEAP);
    let mut need = have;
    if end != BRK_QUERY {
        // Compared, not subtracted: any word may be asked for.
        if end < start || end > USER_TOP {
            return E_INVAL;
        }
        need = builtin::max(have, (end - start + PAGE - 1) / PAGE);
    }
    if need > have {
        lock::hold_ticks(kdata::grow_hold()); // another thread's window, in tests
    }
    if !pages::reserve(need - have) {
        return E_NOMEM;
    }
    for k in have..need {
        map(own, base + k, pages::alloc());
    }
    start + raise(own, PCB_HEAP, need) * PAGE
}

// phys(address): the physical address of the caller's address a1, which only a
// driver needs: to give a device memory to move to or from.
pub fn phys(p: Proc) -> Word {
    if !wait::drives_any(p) {
        return E_PERM;
    }
    let at = user_at(p, p.get(PCB_A1));
    if at == 0 { E_FAULT } else { at - DMAP }
}
