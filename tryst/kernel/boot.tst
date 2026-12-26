// The boot report: what the kernel found, on its log, before it starts init,
// as BSD and Linux kernels say what they find as they boot. Each line starts
// "trylobite: ", like every other line of the kernel's.

use console::putc;
use console::putn;
use console::puts;
use console::puts_at;
use harts::harts_present;
use kdata;
use layout::DISK_BLOCKS;
use layout::IRQ_SOURCES;
use layout::LOCK_CLOCK;
use layout::NET_KA;
use layout::NET_LINK;
use layout::NET_MAC_HI;
use layout::NET_MAC_LO;
use layout::NPROC;
use layout::PAGE;
use layout::POWER_CLOCK;
use layout::P_CONSOLE;
use layout::P_DISK;
use layout::P_IRQ;
use layout::P_NET;
use layout::V_DISK;
use layout::V_IRQ;
use layout::V_POWER;
use lock;
use word::load;

// The version, then memory, harts, devices and the process table, one line
// each. Hart 0 calls it at boot, after page_init and before it spawns
// init, so the free pages are those init can have.
pub fn report() {
    // When it booted, by the real-time clock, for uptime (info).
    lock::take(kdata::clock_lk(), LOCK_CLOCK);
    kdata::set_booted(load(V_POWER + POWER_CLOCK));
    lock::give(kdata::clock_lk(), LOCK_CLOCK);
    puts("trylobite: version ");
    puts_at(kdata::version_at());
    puts(", a microkernel for detrytus, the balanced-ternary machine\n");

    puts("trylobite: memory: ");
    putn(kdata::ram_pages());
    puts(" pages (");
    putn(kdata::ram_pages() * PAGE);
    puts(" trytes), ");
    putn(kdata::free_count());
    puts(" free\n");

    puts("trylobite: harts: ");
    putn(harts_present());
    putc('\n');

    // The devices, each on its page.
    puts("trylobite: irq0: interrupt controller, ");
    putn(load(V_IRQ + IRQ_SOURCES));
    puts(" sources");
    at_page(P_IRQ);
    puts("trylobite: cons0: console");
    at_page(P_CONSOLE);
    puts("trylobite: disk0: block device, ");
    let blocks = load(V_DISK + DISK_BLOCKS);
    if blocks == 0 {
        puts("no disk");
    } else {
        putn(blocks);
        puts(" blocks");
    }
    at_page(P_DISK);
    puts("trylobite: net0: network device, ");
    if load(NET_KA + NET_LINK) <= 0 {
        puts("no link");
    } else {
        // Its address, as BSD's ifconfig shows it.
        octets(load(NET_KA + NET_MAC_HI));
        putc(':');
        octets(load(NET_KA + NET_MAC_LO));
    }
    at_page(P_NET);

    // The process table, and the programs the image brings.
    puts("trylobite: process table: ");
    putn(NPROC);
    puts(" slots, ");
    putn(kdata::nprog());
    puts(" programs in the image\n");
    puts("trylobite: starting init\n");
}

// Print `v`, 24 bits, as three octets in hexadecimal with colons between.
fn octets(v: Word) {
    octet(v / 65536);
    putc(':');
    octet(v / 256 % 256);
    putc(':');
    octet(v % 256);
}

fn octet(v: Word) {
    hex(v / 16);
    hex(v % 16);
}

// Print `d`, 0 to 15, as a hexadecimal digit.
fn hex(d: Word) {
    putc(if d < 10 { '0' + d } else { 'a' + d - 10 });
}

// ", at page " `page` and the end of the line.
fn at_page(page: Word) {
    puts(", at page ");
    putn(page);
    putc('\n');
}
