//! The machine and its processes, as the kernel reports them: what a
//! platform's `std::os` module adds to std. The system tools (bin/ps,
//! bin/top and others) have theirs in Tryst, tryst/trystd/os.tst.
//!
//! The kernel only reports (`SYS_INFO`, `SYS_PROC`, `SYS_HARTINFO`,
//! `SYS_LOG`); these types read its words and leave the formatting to
//! the program. Times are ticks of the clock, its two words (`time` and
//! `timeh`) as one double word, one per step of the machine (detrytus
//! platform.md, Time), except `booted`, which is Unix seconds.

use alloc::vec::Vec;

use trynum::{DWord, Word};

use crate::io;
use crate::sys::{self, Words, index, word};

/// What `info` reports about the machine as a whole (SYS_INFO).
pub struct SysInfo {
    time: DWord,
    timer_interrupts: Word,
    pages: Word,
    free_pages: Word,
    slots: Word,
    processes: Word,
    harts: Word,
    release: [u8; index::RELEASE_MAX],
    booted: Word,
    load: [Word; 3],
}

/// The machine as it is now.
pub fn info() -> SysInfo {
    let w: Words<{ sys::SYSINFO as usize + 4 }> = Words::new();
    // info fails only for a bad buffer, and this one is good.
    sys::call(word::SYS_INFO, &[w.ptr()]);
    let mut release = [0; index::RELEASE_MAX];
    release.copy_from_slice(w.trytes(index::SI_RELEASE, index::RELEASE_MAX));
    SysInfo {
        time: w.time(index::SI_TIME, index::SI_TIMEH),
        timer_interrupts: w.word(index::SI_TICKS),
        pages: w.word(index::SI_PAGES),
        free_pages: w.word(index::SI_FREE),
        slots: w.word(index::SI_NPROC),
        processes: w.word(index::SI_PROCS),
        harts: w.word(index::SI_HARTS),
        release,
        booted: w.word(index::SI_BOOTED),
        load: [index::SI_LOAD1, index::SI_LOAD5, index::SI_LOAD15].map(|at| w.word(at)),
    }
}

impl SysInfo {
    /// The clock, both its words, when the kernel read the rest: ticks
    /// since boot.
    pub fn time(&self) -> DWord {
        self.time
    }

    /// Timer interrupts taken since boot.
    pub fn timer_interrupts(&self) -> Word {
        self.timer_interrupts
    }

    /// Pages of memory the kernel uses.
    pub fn pages(&self) -> Word {
        self.pages
    }

    /// Pages of them free.
    pub fn free_pages(&self) -> Word {
        self.free_pages
    }

    /// Slots in the process table.
    pub fn slots(&self) -> Word {
        self.slots
    }

    /// Slots in use, zombies and threads included.
    pub fn processes(&self) -> Word {
        self.processes
    }

    /// Harts present.
    pub fn harts(&self) -> Word {
        self.harts
    }

    /// The kernel's version, such as "0.1.0".
    pub fn release(&self) -> &str {
        let n = self.release.iter().position(|&c| c == 0).unwrap_or(self.release.len());
        core::str::from_utf8(&self.release[..n]).unwrap_or("?")
    }

    /// The time of day at boot, in Unix seconds.
    pub fn booted(&self) -> Word {
        self.booted
    }

    /// The load averages over 1, 5 and 15 minutes' worth of ticks, in
    /// `sys::LOAD_ONE` parts of a process.
    pub fn load(&self) -> [Word; 3] {
        self.load
    }
}

/// What a process is doing, as `ProcInfo::state` reports it (the
/// kernel's ST_ values).
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub enum State {
    /// On a hart, or in the kernel for it.
    Running,
    /// Waiting for a hart.
    Ready,
    /// In SYS_SLEEP, until a time.
    Sleep,
    /// In SYS_LOOKUP, for a server to register.
    Lookup,
    /// A server in SYS_RECEIVE, waiting for a call.
    Receive,
    /// Its call was received: waiting for the reply.
    Reply,
    /// Its call waits for the server to receive it.
    Call,
    /// In SYS_RECV, for a message.
    Recv,
    /// In SYS_WAIT, for a child.
    Wait,
    /// A thread waiting on a futex.
    Futex,
    /// A thread in SYS_JOIN, for another.
    Join,
    /// Ended, waiting for its last thread to go.
    Dying,
    /// Ended, until its parent waits.
    Zombie,
    /// Stopped by a signal, until SIGCONT.
    Stopped,
    /// Started by spawnw, its image still coming (loadw).
    Loading,
    /// A state this library does not know.
    Other(i32),
}

impl State {
    pub fn from_raw(st: i32) -> State {
        match st {
            sys::ST_RUNNING => State::Running,
            sys::ST_READY => State::Ready,
            sys::ST_SLEEP => State::Sleep,
            sys::ST_LOOKUP => State::Lookup,
            sys::ST_RECEIVE => State::Receive,
            sys::ST_REPLY => State::Reply,
            sys::ST_CALL => State::Call,
            sys::ST_RECV => State::Recv,
            sys::ST_WAIT => State::Wait,
            sys::ST_FUTEX => State::Futex,
            sys::ST_JOIN => State::Join,
            sys::ST_DYING => State::Dying,
            sys::ST_ZOMBIE => State::Zombie,
            sys::ST_STOPPED => State::Stopped,
            sys::ST_LOADING => State::Loading,
            other => State::Other(other),
        }
    }

    /// The name ps and top show: at most seven letters.
    pub fn name(&self) -> &'static str {
        match self {
            State::Running => "run",
            State::Ready => "ready",
            State::Sleep => "sleep",
            State::Lookup => "lookup",
            State::Receive => "receive",
            State::Reply => "reply",
            State::Call => "call",
            State::Recv => "recv",
            State::Wait => "wait",
            State::Futex => "futex",
            State::Join => "join",
            State::Dying => "dying",
            State::Zombie => "zombie",
            State::Stopped => "stopped",
            State::Loading => "loading",
            State::Other(_) => "?",
        }
    }
}

/// A process (or thread) of the table, as `process` reports it
/// (SYS_PROC).
#[derive(Clone, Copy)]
#[cfg_attr(test, derive(Debug))]
pub struct ProcInfo {
    pub state: State,
    parent: Word,
    pages: Word,
    cpu: Word,
    name: [u8; sys::PROC_NAME as usize],
}

impl ProcInfo {
    /// Its name, empty for none: a program of the kernel image names
    /// itself, a disk program is named after its argv[0].
    pub fn name(&self) -> &str {
        let n = self.name.iter().position(|&c| c == 0).unwrap_or(self.name.len());
        core::str::from_utf8(&self.name[..n]).unwrap_or("?")
    }

    /// The process that started it; None for init.
    pub fn parent(&self) -> Option<Word> {
        (self.parent >= Word::ZERO).then_some(self.parent)
    }

    /// Pages it holds.
    pub fn pages(&self) -> Word {
        self.pages
    }

    /// Ticks it has run in user mode, as the kernel keeps them in a word.
    pub fn cpu(&self) -> Word {
        self.cpu
    }
}

/// Process `pid` as it is now; None for a free slot or no such slot,
/// past an i32 or negative too, rather than the slot it would be cut to.
pub fn process(pid: Word) -> Option<ProcInfo> {
    crate::process::process_number(pid).ok()?;
    let w: Words<{ sys::PROCINFO as usize + 4 }> = Words::new();
    if sys::call(word::SYS_PROC, &[pid, w.ptr()]) < Word::ZERO {
        return None;
    }
    let mut name = [0u8; sys::PROC_NAME as usize];
    for (k, c) in name.iter_mut().enumerate() {
        *c = w.tryte(index::PI_NAME + k);
    }
    Some(ProcInfo {
        state: State::from_raw(w.word(index::PI_STATE).to_i32().unwrap_or(-1)),
        parent: w.word(index::PI_PARENT),
        pages: w.word(index::PI_PAGES),
        cpu: w.word(index::PI_CPU),
        name,
    })
}

/// Every slot in use, by number, from 0.
pub fn processes() -> impl Iterator<Item = (Word, ProcInfo)> {
    (0..index::NPROC).filter_map(|pid| {
        let pid = sys::len(pid);
        process(pid).map(|p| (pid, p))
    })
}

/// What a hart has done with its time (SYS_HARTINFO).
#[derive(Clone, Copy)]
#[cfg_attr(test, derive(Debug))]
pub struct HartInfo {
    time: DWord,
    started: DWord,
    user: Word,
    idle: Word,
}

impl HartInfo {
    /// The clock, both its words, as the kernel read the rest.
    pub fn time(&self) -> DWord {
        self.time
    }

    /// The clock, both its words, when the kernel started it.
    pub fn started(&self) -> DWord {
        self.started
    }

    /// Ticks it has run processes in user mode.
    pub fn user(&self) -> Word {
        self.user
    }

    /// Ticks it has waited for work; the rest since `started` it spent
    /// in the kernel.
    pub fn idle(&self) -> Word {
        self.idle
    }
}

/// Hart `h`, -HART_MAX to HART_MAX; None if it is not present, or past
/// an i32.
pub fn hart(h: Word) -> Option<HartInfo> {
    h.to_i32()?;
    let w: Words<{ sys::HARTINFO as usize + 4 }> = Words::new();
    if sys::call(word::SYS_HARTINFO, &[h, w.ptr()]) < Word::ZERO {
        return None;
    }
    Some(HartInfo {
        time: w.time(index::HI_TIME, index::HI_TIMEH),
        started: w.time(index::HI_STARTED, index::HI_STARTEDH),
        user: w.word(index::HI_USER),
        idle: w.word(index::HI_IDLE),
    })
}

/// Read the kernel's log (SYS_LOG) into `buf` from the `from`th code
/// point it ever printed (the oldest it keeps, if that one is gone):
/// how many it gave, 0 once it has given all, and where the next read
/// starts. A `from` past an i32 is E_INVAL.
pub fn read_log(buf: &mut [u8], from: Word) -> io::Result<(usize, Word)> {
    from.to_i32().ok_or(io::Error::from_raw(word::E_INVAL))?;
    let args = [sys::len(buf.as_mut_ptr() as usize), sys::len(buf.len()), from];
    let n = sys::check(sys::call(word::SYS_LOG, &args))?;
    Ok((n.to_usize().unwrap_or(0), sys::more(0)))
}

/// The whole log the kernel keeps: its last `sys::LOG_SIZE` code points.
pub fn log() -> io::Result<Vec<u8>> {
    let mut all = Vec::new();
    let mut buf = [0u8; 243];
    let mut from = Word::ZERO;
    loop {
        let (n, next) = read_log(&mut buf, from)?;
        if n == 0 {
            return Ok(all);
        }
        all.extend_from_slice(&buf[..n]);
        from = next;
    }
}
