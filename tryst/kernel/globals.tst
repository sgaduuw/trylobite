// The kernel's globals by name, defined in kernel/data.s: for kdata.tst
// alone, whose functions are how the rest of the section reaches them.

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
pub extern static down: Word;
pub extern static down_at: Word;
pub extern static down_ath: Word;
pub extern static procs_at: Word;
