// Devices: who drives each, and passing its interrupts on. A device belongs
// to the process that drives it (`drivers`, a record per source, 0 for none):
// its registers are mapped into that process, and the kernel only passes its
// interrupts on. The kernel keeps writing its own messages to the console's
// output, its log, whoever drives it. The driver arms a source when it
// expects an interrupt; the interrupt masks it again, and receive hands the
// driver a NOTE_IRQ notice. irq_armed counts the armed sources, so that pick
// waits for them instead of calling a client stuck while its server waits on
// the device. Every source is routed to hart 0 (the controller's reset value),
// and interrupts are taken there under the kernel lock.

use kdata;
use layout::DMAP;
use layout::E_BUSY;
use layout::E_INVAL;
use layout::E_PERM;
use layout::IRQ_CLAIM;
use layout::IRQ_COMPLETE;
use layout::IRQ_ENABLE;
use layout::LEAF_HALF;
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
use proc::Proc;
use space;
use word::load;
use word::store;

extern fn device_reset(registers: Word);
extern fn rk_random_event(source: Word);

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

// Mask source `src` if it is armed, and count it out.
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
    let driver = kdata::driver(src);
    if driver == p.addr() {
        return 0; // its own already
    }
    if driver != 0 {
        return E_BUSY;
    }
    kdata::set_driver(src, p.addr());
    // Leaf entry NWIN - LEAF_HALF + source - 1, at V_DEVICE + PAGE * (source - 1).
    let entry = NWIN - LEAF_HALF + src - 1;
    space::map_device(p, entry, registers(src) + FLAGS);
    0
}

// Whether `p` drives source `src` (1 to NSRC): its record, a process's
// first thread, is the one drive gave it to.
pub fn drives(p: Proc, src: Word) -> bool {
    kdata::driver(src) == p.addr()
}

// arm(source): let source a1, which the caller drives, interrupt once.
pub fn arm(p: Proc) -> Word {
    let src = p.get(PCB_A1);
    if !is_source(src) || !drives(p, src) {
        return E_PERM;
    }
    if load(irq(src) + IRQ_ENABLE) == 0 {
        store(irq(src) + IRQ_ENABLE, 1);
        kdata::set_irq_armed(kdata::irq_armed() + 1);
    }
    0
}

// Tell the driver of every device source that wants attention (on hart 0,
// from an external interrupt or idle): mask the source, flag it in its
// driver's PCB_IRQS and wake the driver if it sleeps in receive. A source
// nobody drives is only masked.
pub fn interrupts() {
    loop {
        let src = load(V_IRQ + IRQ_CLAIM);
        if src == 0 {
            return;
        }
        disarm(src);
        // When it came is a little randomness.
        // SAFETY: kernel/rust/trykern/src/random.rs's, under the kernel lock.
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
}

// Process `p` has ended: it drives nothing now, what it armed is masked, and
// its devices are reset, so that none writes the pages it was given once they
// are someone else's. So its end calls this before it frees any page
// (wait::release). The console writes no RAM and ignores a reset. The
// mapping goes with the page tables.
pub fn ended(p: Proc) {
    for src in 1..NSRC + 1 {
        if kdata::driver(src) == p.addr() {
            kdata::set_driver(src, 0);
            disarm(src);
            // SAFETY: the page is the device's registers, through the direct
            // map, and nothing in the kernel refers to them.
            unsafe { device_reset(registers(src) + DMAP) };
        }
    }
}
