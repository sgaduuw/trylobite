// The kernel's globals by name, defined in kernel/data.s, and two places in
// its code: for kdata.tst alone, whose functions are how the rest of the
// section reaches them.

use layout::NHART;
use layout::NSRC;

pub extern static sleepers: Word;
pub extern static next_wake: Word;
pub extern static next_wakeh: Word;
pub extern static next_load: Word;
pub extern static next_loadh: Word;
pub extern static load_avg: [Word; 3];
pub extern static nrun: Word;
pub extern static run_head: Word;
pub extern static run_at: Word;
pub extern static nsleep: Word;
pub extern static sleep_at: Word;
pub extern static irq_armed: Word;
pub extern static clock_secs: Word;
pub extern static clock_us: Word;
pub extern static down: Word;
pub extern static down_at: Word;
pub extern static down_ath: Word;
pub extern static procs_at: Word;
pub extern static ticks: Word;
pub extern static ram_pages: Word;
pub extern static free_count: Word;
pub extern static nprog: Word;
pub extern static free_head: Word;
pub extern static fresh_page: Word;
pub extern static next_slot: Word;
pub extern static epochs_at: Word;
pub extern static seen_at: Word;
pub extern static log_base: Word;
pub extern static log_pos: Word;
pub extern static booted: Word;
pub extern static nidle: Word;
pub extern static idle_harts: [Word; NHART];
pub extern static leaving: [Word; NHART];
pub extern static hart_started: [Word; NHART];
pub extern static hart_startedh: [Word; NHART];
pub extern static hart_user: [Word; NHART];
pub extern static hart_idle: [Word; NHART];
pub extern static hart_lock: [Word; NHART];
pub extern static hart_ran: [Word; NHART];
pub extern static hart_left: [Word; NHART];
pub extern static hart_seen: [Word; NHART];
pub extern static state_word: [Word; 16];
pub extern static hart_waits: [Word; NHART];
pub extern static hart_woke: [Word; NHART];
pub extern static hart_dozed: [Word; NHART];
pub extern static drivers: [Word; NSRC];
pub extern static names: Word;
pub extern static kversion: Tryte;
pub extern static boot: Word;
pub extern static ksecondary: Word;
