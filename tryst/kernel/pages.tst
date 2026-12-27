// Physical pages: which are free, and what the build loaded into them.
//
// Free pages are those never handed out, fresh_page up to ram_pages, and a list
// of those given back, threaded through the pages themselves: each free page's
// centre word holds the next free page's number. Boot touches no page, so a
// machine of any size starts at once and costs the emulator only the pages used.
// Page 0 is the boot page and is never free, so 0 also means "none".
//
// PAGES guards the three words (kernel/lock.s). free_count counts the pages
// nobody has reserved: a caller reserves all it will take in one hold, so no
// other hart can take them between its check and its takes, then takes them.

use console::putc;
use console::putn;
use console::puts;
use kdata;
use layout::HALT_NOINIT;
use layout::IMAGE_PAGES;
use layout::LEAF_HALF;
use layout::LOCK_PAGES;
use layout::MEM_MAX;
use layout::NHART;
use layout::NPROC;
use layout::PAGE;
use layout::PAGES_PER_PROCESS;
use layout::PCB_SIZE;
use layout::POWER_RAM;
use layout::P_PROG0;
use layout::V_POWER;
use lock;
use mem::first;
use mem::page_at;
use word::copy;
use word::load;
use word::store;
use word::clear;

extern fn halt(code: Word);

// A program's image, as the build loaded it: its first page, and how many it
// takes above that one.
#[derive(Copy, Clone)]
pub struct Image {
    pub page: Word,
    pub above: Word,
}

// The trytes the process table, the slots' epochs, the harts' seen epochs, the
// sleepers' list and the run queue take, together.
const TABLES: Word = NPROC * PCB_SIZE + 3 * NPROC + 3 * NHART * NPROC + 2 * 3 * NPROC;

// Read how much RAM the machine has, as much of it as the direct map reaches,
// and make the pages after the program images and the tables free.
pub fn init() {
    let ram = builtin::min(load(V_POWER + POWER_RAM), MEM_MAX);
    kdata::set_ram_pages(ram);
    let last = image(kdata::nprog() - 1);
    let tables = last.page + last.above + 1;
    let free = tables + (TABLES + PAGE - 1) / PAGE;
    // Boot takes page `free` for the log (kernel/console.s, log_init), and then
    // what spawn asks for init, which has no arguments for its stack to hold.
    let need = free + PAGES_PER_PROCESS + image(0).above;
    if need > ram {
        // Nothing could start, so say why and power off with init's code for
        // not starting (kernel/entry.s).
        puts("trylobite: too little memory: ");
        putn(ram);
        puts(" pages of RAM, the kernel needs ");
        putn(need);
        no_start();
    }
    lock();
    kdata::set_fresh_page(free);
    kdata::set_free_count(ram - free + 1);
    unlock();
    // The tables, in pages of their own after the images (kernel/data.s): one run
    // of pages is one run of the direct map. Nothing has written them since
    // reset, which leaves RAM zero (detrytus docs/platform.md), so every slot
    // starts ST_EXITED, free; clearing its 32 pages here would cost boot millions
    // of steps.
    let procs = first(tables) + 1; // the first word's centre
    let epochs = procs + NPROC * PCB_SIZE;
    let seen = epochs + 3 * NPROC;
    let sleep = seen + 3 * NHART * NPROC;
    kdata::set_tables(procs, epochs, seen, sleep, sleep + 3 * NPROC);
}

// End the message, and stop: init cannot start.
fn no_start() {
    putc('\n');
    // SAFETY: kernel/sched.s's, which powers off and does not return.
    unsafe { halt(HALT_NOINIT) }
}

// Program `n`'s image. The images lie one after another from P_PROG0, each a page
// unless its first word says more (IMAGE_PAGES), so they are walked from the
// first.
pub fn image(n: Word) -> Image {
    let mut page = P_PROG0;
    let mut k = 0;
    loop {
        let says = load(page_at(page) + IMAGE_PAGES);
        if says < 0 || says > 1 + LEAF_HALF {
            // More than an address space holds, or fewer than none: walking on
            // from it would read wherever the garbage points.
            puts("trylobite: program image ");
            putn(k);
            puts(" has a bad size word: ");
            putn(says);
            no_start();
        }
        let above = builtin::max(says - 1, 0);
        if k >= n {
            return Image { page: page, above: above };
        }
        page += 1 + above;
        k += 1;
    }
}

// PAGES, for space.tst too: it guards every user page table.
pub fn lock() {
    lock::take(kdata::pages_lk(), LOCK_PAGES);
}

pub fn unlock() {
    lock::give(kdata::pages_lk(), LOCK_PAGES);
}

// Reserve `n` pages for the caller to take: true if that many are free, else
// false, and none reserved.
pub fn reserve(n: Word) -> bool {
    lock();
    let some = kdata::free_count() >= n;
    if some {
        kdata::set_free_count(kdata::free_count() - n);
    }
    unlock();
    some
}

// A page the caller reserved, not cleared: one given back if there is one, else
// the next never used. For a page about to be overwritten whole.
pub fn take() -> Word {
    lock();
    let head = kdata::free_head();
    let page = if head != 0 {
        kdata::set_free_head(load(page_at(head))); // unlink it
        head
    } else {
        let page = kdata::fresh_page();
        debug_assert(page <= kdata::ram_pages()); // more taken than reserved
        kdata::set_fresh_page(page + 1);
        page
    };
    unlock();
    page
}

// A zeroed page the caller reserved, cleared outside the lock.
pub fn alloc() -> Word {
    let page = take();
    clear(first(page), PAGE);
    page
}

// A page the caller reserved, holding what page `old` does.
pub fn copy_of(old: Word) -> Word {
    let page = take();
    copy(first(page), first(old), PAGE);
    page
}

// Give page `page` back.
pub fn free(page: Word) {
    lock();
    debug_assert(page > 0 && page < kdata::fresh_page());
    store(page_at(page), kdata::free_head()); // link it to the old head
    kdata::set_free_head(page);
    kdata::set_free_count(kdata::free_count() + 1);
    unlock();
}
