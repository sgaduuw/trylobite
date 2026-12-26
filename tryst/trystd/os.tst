// What the kernel reports about the machine, as crates/trystd's os has it.

use io::Out;
use layout::HARTINFO;
use layout::HI_IDLE;
use layout::HI_LOCK;
use layout::HI_STARTED;
use layout::HI_STARTEDH;
use layout::HI_TIME;
use layout::HI_TIMEH;
use layout::HI_USER;
use layout::PI_CALL;
use layout::PI_CPU;
use layout::PI_FUTEX;
use layout::PI_IDLE;
use layout::PI_LOCK;
use layout::PI_NAME;
use layout::PI_OTHER;
use layout::PI_PAGES;
use layout::PI_PARENT;
use layout::PI_READY;
use layout::PI_STATE;
use layout::PI_SYS;
use layout::PROCINFO;
use layout::SI_FREE;
use layout::SI_HARTS;
use layout::SI_LOAD15;
use layout::SI_LOAD1;
use layout::SI_LOAD5;
use layout::SI_PAGES;
use layout::SI_PROCS;
use layout::SI_RELEASE;
use layout::SI_TIME;
use layout::SI_TIMEH;
use layout::ST_CALL;
use layout::ST_DYING;
use layout::ST_FUTEX;
use layout::ST_JOIN;
use layout::ST_LOADING;
use layout::ST_LOOKUP;
use layout::ST_READY;
use layout::ST_RECEIVE;
use layout::ST_RECV;
use layout::ST_REPLY;
use layout::ST_RUNNING;
use layout::ST_SLEEP;
use layout::ST_STOPPED;
use layout::ST_WAIT;
use layout::ST_ZOMBIE;
use layout::SYSINFO;
use layout::SYS_HARTINFO;
use layout::SYS_INFO;
use layout::SYS_LOG;
use layout::SYS_PROC;
use sys::length;
use sys::tst_sys;
use sys::tst_sys2;

// The machine as it is at one moment.
pub struct Info { words: [Word; SYSINFO / 3] }

pub fn info() -> Info {
    let mut w: [Word; SYSINFO / 3] = [0; SYSINFO / 3];
    // SAFETY: the kernel writes SYSINFO trytes, from the first of the word
    // at this address: all of w, which is this call's alone. It fails
    // only for a bad address.
    unsafe { tst_sys(SYS_INFO, builtin::addr_mut(w[0]) as Word, 0, 0, 0, 0) };
    Info { words: w }
}

impl Info {
    // Ticks since boot.
    pub fn time(self) -> DWord {
        wide(self.words[SI_TIMEH / 3], self.words[SI_TIME / 3])
    }

    // Pages of memory the kernel uses, and those of them free.
    pub fn pages(self) -> Word { self.words[SI_PAGES / 3] }
    pub fn free_pages(self) -> Word { self.words[SI_FREE / 3] }

    // Processes there are, zombies and threads included.
    pub fn processes(self) -> Word { self.words[SI_PROCS / 3] }

    pub fn harts(self) -> Word { self.words[SI_HARTS / 3] }

    // The load averages over 1, 5 and 15 minutes' worth of ticks, in
    // LOAD_ONE parts of a process.
    pub fn load(self) -> [Word; 3] {
        [self.words[SI_LOAD1 / 3], self.words[SI_LOAD5 / 3], self.words[SI_LOAD15 / 3]]
    }

    // The kernel's version, such as 0.1.0.
    pub fn release(self) -> [Tryte] from self {
        // SAFETY: the kernel left a string there, of at most RELEASE_MAX code
        // points and its 0, all within words.
        unsafe {
            let at = builtin::addr(self.words[0]) as Word + SI_RELEASE;
            builtin::slice(at as *const Tryte, length(at))
        }
    }
}

// A clock reading: its high word counts 3^27s.
fn wide(high: Word, low: Word) -> DWord {
    high as DWord * 7625597484987 + low as DWord
}

// A hart's use of its time: the clock as it was read and when the hart
// started, and of the ticks between those, those in user mode and those
// it waited for work and those it waited for the kernel lock, each of
// which wraps as a word does.
#[derive(Copy, Clone)]
pub struct Hart { pub time: DWord, pub started: DWord, pub user: Word, pub idle: Word, pub lock: Word }

// Hart `h`, -HART_MAX to HART_MAX: None if it is not there.
pub fn hart(h: Word) -> Option[Hart] {
    let mut w: [Word; HARTINFO / 3] = [0; HARTINFO / 3];
    // SAFETY: the kernel writes HARTINFO trytes, from the first of the word
    // at this address: all of w, which is this call's alone.
    let got = unsafe { tst_sys(SYS_HARTINFO, h, builtin::addr_mut(w[0]) as Word, 0, 0, 0) };
    if got < 0 {
        return None;
    }
    Some(Hart {
        time: wide(w[HI_TIMEH / 3], w[HI_TIME / 3]),
        started: wide(w[HI_STARTEDH / 3], w[HI_STARTED / 3]),
        user: w[HI_USER / 3],
        idle: w[HI_IDLE / 3],
        lock: w[HI_LOCK / 3],
    })
}

// Read the kernel's log into `buf`, which is not empty, from the `start`th
// code point it ever printed (the oldest it keeps, if that one is gone):
// how many it gave, 0 once it has given all, and where the next read
// starts.
pub fn read_log(inout buf: [Tryte], start: Word) -> Result[(Word, Word), Word] {
    let most = buf.len();
    let mut more: [Word; 3] = [0; 3];
    // SAFETY: the kernel writes at most that many trytes from buf's first,
    // and the rest of its answer goes to all words of more; both are this
    // call's alone.
    let n = unsafe {
        let to = builtin::addr_mut(buf[0]) as Word;
        tst_sys2(SYS_LOG, to, most, start, builtin::addr_mut(more[0]) as Word)
    };
    if n < 0 { Err(n) } else { Ok((n, more[0])) }
}

// A process, or a thread, as it is at one moment.
pub struct Process { words: [Word; PROCINFO / 3] }

// Process `pid`: None if there is none.
pub fn process(pid: Word) -> Option[Process] {
    let mut w: [Word; PROCINFO / 3] = [0; PROCINFO / 3];
    // SAFETY: the kernel writes PROCINFO trytes, from the first of the word
    // at this address: all of w, which is this call's alone.
    let got = unsafe { tst_sys(SYS_PROC, pid, builtin::addr_mut(w[0]) as Word, 0, 0, 0) };
    if got < 0 { None } else { Some(Process { words: w }) }
}

impl Process {
    // The process that started it: None for init.
    pub fn parent(self) -> Option[Word] {
        let p = self.words[PI_PARENT / 3];
        if p < 0 { None } else { Some(p) }
    }

    // Pages it holds.
    pub fn pages(self) -> Word { self.words[PI_PAGES / 3] }

    // Ticks it has run in user mode.
    pub fn cpu(self) -> Word { self.words[PI_CPU / 3] }

    // Ticks it has spent in the kernel (its lock's waits included), ready
    // for a hart, waiting for work, waiting for its call's server, in a
    // futex or a join, and in any other state: with cpu, every tick since
    // it began.
    pub fn sys(self) -> Word { self.words[PI_SYS / 3] }
    pub fn ready(self) -> Word { self.words[PI_READY / 3] }
    pub fn idle(self) -> Word { self.words[PI_IDLE / 3] }
    pub fn call(self) -> Word { self.words[PI_CALL / 3] }
    pub fn futex(self) -> Word { self.words[PI_FUTEX / 3] }
    pub fn other(self) -> Word { self.words[PI_OTHER / 3] }

    // Of sys, the ticks it waited for the kernel lock, each wait once it
    // ended.
    pub fn lock(self) -> Word { self.words[PI_LOCK / 3] }

    // Its name, empty for none.
    pub fn name(self) -> [Tryte] from self {
        // SAFETY: the kernel left a string there, of at most PROC_NAME_MAX
        // code points and its 0, all within words.
        unsafe {
            let at = builtin::addr(self.words[0]) as Word + PI_NAME;
            builtin::slice(at as *const Tryte, length(at))
        }
    }

    // What it is doing: an ST_ number.
    pub fn state(self) -> Word { self.words[PI_STATE / 3] }

    // Add what it is doing, in at most seven letters.
    pub fn say_state(self, inout o: String) {
        match self.words[PI_STATE / 3] {
            ST_RUNNING => o.append("run"),
            ST_READY => o.append("ready"),
            ST_SLEEP => o.append("sleep"),
            ST_LOOKUP => o.append("lookup"),
            ST_RECEIVE => o.append("receive"),
            ST_REPLY => o.append("reply"),
            ST_CALL => o.append("call"),
            ST_RECV => o.append("recv"),
            ST_WAIT => o.append("wait"),
            ST_FUTEX => o.append("futex"),
            ST_JOIN => o.append("join"),
            ST_DYING => o.append("dying"),
            ST_ZOMBIE => o.append("zombie"),
            ST_STOPPED => o.append("stopped"),
            ST_LOADING => o.append("loading"),
            _ => o.append("?"),
        }
    }
}
