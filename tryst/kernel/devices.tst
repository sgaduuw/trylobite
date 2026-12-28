// Devices: who drives each, and passing its interrupts on. A device belongs
// to the process that drives it (`drivers`, a record per source, 0 for none):
// its registers are mapped into that process, and the kernel only passes its
// interrupts on. The kernel keeps writing its own messages to the console's
// output, its log, whoever drives it. The driver arms a source when it
// expects an interrupt; the interrupt masks it again, and receive hands the
// driver a NOTE_IRQ notice. irq_armed counts the armed sources, so that pick
// waits for them instead of calling a client stuck while its server waits on
// the device. Every source is routed to hart 0 (the controller's reset value),
// and interrupts are taken there. All of it is DEV's, the entropy pool too
// (design Q-L): one lock, as interrupts are rare beside calls.

use kdata;
use layout::DMAP;
use layout::E_BUSY;
use layout::E_INVAL;
use layout::E_PERM;
use layout::IRQ_CLAIM;
use layout::IRQ_COMPLETE;
use layout::IRQ_ENABLE;
use layout::LEAF_HALF;
use layout::LOCK_DEV;
use layout::NSRC;
use layout::NWIN;
use layout::PAGE;
use layout::PCB_A1;
use layout::PCB_FILE;
use layout::PCB_IRQS;
use layout::PTE_A;
use layout::PTE_D;
use layout::PTE_LEAF;
use layout::PTE_R;
use layout::PTE_U;
use layout::PTE_W;
use layout::P_CONSOLE;
use layout::P_DISK;
use layout::P_NET;
use layout::V_IRQ;
use lock;
use proc::Proc;
use space;
use word::load;
use word::store;

extern fn device_reset(registers: Word);
extern fn rk_random_event(source: Word);
// kernel/rust/trykern/src/random.rs: 32 random bits, 0 to 2^32 - 1.
extern fn rk_random_u32() -> Word;

fn lock() {
    lock::take(kdata::dev_lk(), LOCK_DEV);
}

fn unlock() {
    lock::give(kdata::dev_lk(), LOCK_DEV);
}

// What a leaf entry adds to its device's page to map it into the driver, to
// read and write.
const FLAGS: Word = PTE_LEAF + PTE_R + PTE_W + PTE_U + PTE_A + PTE_D;

// Source `src`'s register page, its centre's physical address.
fn registers(src: Word) -> Word {
    let page = match src {
        1 => P_CONSOLE,
        2 => P_DISK,
        _ => P_NET,
    };
    page * PAGE
}

// Source `src`'s registers at the interrupt controller.
fn irq(src: Word) -> Word {
    V_IRQ + 9 * src
}

fn is_source(src: Word) -> bool {
    src >= 1 && src <= NSRC
}

// Mask source `src` if it is armed, and count it out, under DEV.
fn disarm(src: Word) {
    if load(irq(src) + IRQ_ENABLE) != 0 {
        store(irq(src) + IRQ_ENABLE, 0);
        kdata::set_irq_armed(kdata::irq_armed() - 1);
    }
}

// drive(source): make the caller source a1's driver, and map the device's
// registers at V_DEVICE + PAGE * (a1 - 1). A program file may not drive a
// device, and nor may a thread: the registers are mapped in the process's leaf
// table, and would stay there after the thread's end.
pub fn drive(p: Proc) -> Word {
    let src = p.get(PCB_A1);
    if !is_source(src) {
        return E_INVAL;
    }
    if p.get(PCB_FILE) != 0 || p.space() != p {
        return E_PERM;
    }
    lock();
    let driver = kdata::driver(src);
    let r = if driver == p.addr() {
        0 // its own already
    } else if driver != 0 {
        E_BUSY
    } else {
        kdata::set_driver(src, p.addr());
        // Leaf entry NWIN - LEAF_HALF + source - 1, at V_DEVICE + PAGE * (source - 1).
        let entry = NWIN - LEAF_HALF + src - 1;
        space::map_device(p, entry, registers(src) + FLAGS); // PAGES, after DEV
        0
    };
    unlock();
    r
}

// Whether `p` drives source `src` (1 to NSRC): its record, a process's
// first thread, is the one drive gave it to. Without DEV: only p's own
// drive and end change whether it is.
pub fn drives(p: Proc, src: Word) -> bool {
    kdata::driver(src) == p.addr()
}

// arm(source): let source a1, which the caller drives, interrupt once.
pub fn arm(p: Proc) -> Word {
    let src = p.get(PCB_A1);
    if !is_source(src) || !drives(p, src) {
        return E_PERM;
    }
    lock();
    if load(irq(src) + IRQ_ENABLE) == 0 {
        store(irq(src) + IRQ_ENABLE, 1);
        kdata::set_irq_armed(kdata::irq_armed() + 1);
    }
    unlock();
    0
}

// random(): 32 random bits, 0 to 2^32 - 1, from the entropy pool, for keys
// (trystd::random). It cannot fail.
pub fn random() -> Word {
    lock();
    // SAFETY: kernel/rust/trykern/src/random.rs's, under DEV: it changes its
    // own pool.
    let r = unsafe { rk_random_u32() };
    unlock();
    r
}

// Tell the driver of every device source that wants attention (on hart 0,
// from an external interrupt or idle): mask the source, flag it in its
// driver's PCB_IRQS and wake the driver if it sleeps in receive. A source
// nobody drives is only masked.
pub fn interrupts() {
    lock();
    loop {
        let src = load(V_IRQ + IRQ_CLAIM);
        if src == 0 {
            break;
        }
        disarm(src);
        // When it came is a little randomness.
        // SAFETY: kernel/rust/trykern/src/random.rs's, under DEV.
        unsafe { rk_random_event(src) };
        let driver = kdata::driver(src);
        if driver != 0 {
            let driver = Proc::at(driver);
            driver.lock();
            driver.set_tryte(PCB_IRQS - 1 + src, 1);
            driver.rouse();
            driver.unlock();
        }
        store(V_IRQ + IRQ_COMPLETE, src);
    }
    unlock();
}

// Process `p` has ended: it drives nothing now, what it armed is masked, and
// its devices are reset, so that none writes the pages it was given once they
// are someone else's. So its end calls this before it frees any page
// (wait::release). The console writes no RAM and ignores a reset. The
// mapping goes with the page tables.
pub fn ended(p: Proc) {
    lock();
    for src in 1..NSRC + 1 {
        if kdata::driver(src) == p.addr() {
            kdata::set_driver(src, 0);
            disarm(src);
            // SAFETY: the page is the device's registers, through the direct
            // map, and nothing in the kernel refers to them.
            unsafe { device_reset(registers(src) + DMAP) };
        }
    }
    unlock();
}
