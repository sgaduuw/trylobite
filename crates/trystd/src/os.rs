//! The machine and its processes, as the kernel reports them: what a
//! platform's `std::os` module adds to std, here for the system tools
//! (bin/ps, bin/free, bin/uptime, bin/uname, bin/dmesg, bin/top).
//!
//! The kernel only reports (`SYS_INFO`, `SYS_PROC`, `SYS_HARTINFO`,
//! `SYS_LOG`); these types read its words and leave the formatting to
//! the program. Times are ticks of the clock, its two words (`time` and
//! `timeh`) as one i64, one per step of the machine (detrytus
//! platform.md, Time), except `booted`, which is Unix seconds.

use alloc::vec::Vec;

use trynum::{DWord, Word};

use crate::io;
use crate::sys::{self, Words, index};

/// What `info` reports about the machine as a whole (SYS_INFO).
pub struct SysInfo {
    words: Words<{ sys::SYSINFO as usize + 4 }>,
}

/// The machine as it is now.
pub fn info() -> SysInfo {
    let words = Words::new();
    // info fails only for a bad buffer, and this one is good.
    sys::call(sys::SYS_INFO, &[words.ptr() as i32]);
    SysInfo { words }
}

impl SysInfo {
    /// The clock, both its words, when the kernel read the rest: ticks
    /// since boot.
    pub fn time(&self) -> i64 {
        self.words.time_i64(sys::SI_TIME, sys::SI_TIMEH)
    }

    /// Timer interrupts taken since boot.
    pub fn timer_interrupts(&self) -> i64 {
        self.words.word_i64(sys::SI_TICKS)
    }

    /// Pages of memory the kernel uses.
    pub fn pages(&self) -> i32 {
        self.words.word(sys::SI_PAGES)
    }

    /// Pages of them free.
    pub fn free_pages(&self) -> i32 {
        self.words.word(sys::SI_FREE)
    }

    /// Slots in the process table.
    pub fn slots(&self) -> i32 {
        self.words.word(sys::SI_NPROC)
    }

    /// Slots in use, zombies and threads included.
    pub fn processes(&self) -> i32 {
        self.words.word(sys::SI_PROCS)
    }

    /// Harts present.
    pub fn harts(&self) -> i32 {
        self.words.word(sys::SI_HARTS)
    }

    /// The kernel's version, such as "0.1.0".
    pub fn release(&self) -> &str {
        let bytes = self.words.trytes(sys::SI_RELEASE, sys::RELEASE_MAX as usize);
        let n = bytes.iter().position(|&c| c == 0).unwrap_or(bytes.len());
        core::str::from_utf8(&bytes[..n]).unwrap_or("?")
    }

    /// The time of day at boot, in Unix seconds.
    pub fn booted(&self) -> i64 {
        self.words.word_i64(sys::SI_BOOTED)
    }

    /// The load averages over 1, 5 and 15 minutes' worth of ticks, in
    /// `sys::LOAD_ONE` parts of a process.
    pub fn load(&self) -> [i64; 3] {
        [sys::SI_LOAD1, sys::SI_LOAD5, sys::SI_LOAD15].map(|at| self.words.word_i64(at))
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
    /// The process that started it; None for init.
    pub parent: Option<u32>,
    /// Pages it holds.
    pub pages: i32,
    /// Ticks it has run in user mode.
    pub cpu: i64,
    name: [u8; sys::PROC_NAME as usize],
}

impl ProcInfo {
    /// Its name, empty for none: a program of the kernel image names
    /// itself, a disk program is named after its argv[0].
    pub fn name(&self) -> &str {
        let n = self.name.iter().position(|&c| c == 0).unwrap_or(self.name.len());
        core::str::from_utf8(&self.name[..n]).unwrap_or("?")
    }
}

/// Process `pid` as it is now; None for a free slot or no such slot.
pub fn process(pid: u32) -> Option<ProcInfo> {
    let w: Words<{ sys::PROCINFO as usize + 4 }> = Words::new();
    if sys::call(sys::SYS_PROC, &[pid as i32, w.ptr() as i32]) < 0 {
        return None;
    }
    let mut name = [0u8; sys::PROC_NAME as usize];
    for (k, c) in name.iter_mut().enumerate() {
        *c = w.tryte(sys::PI_NAME + k as i32);
    }
    let parent = w.word(sys::PI_PARENT);
    Some(ProcInfo {
        state: State::from_raw(w.word(sys::PI_STATE)),
        parent: (parent >= 0).then_some(parent as u32),
        pages: w.word(sys::PI_PAGES),
        cpu: w.word_i64(sys::PI_CPU),
        name,
    })
}

/// Every slot in use, by number, from 0.
pub fn processes() -> impl Iterator<Item = (u32, ProcInfo)> {
    (0..sys::NPROC as u32).filter_map(|pid| process(pid).map(|p| (pid, p)))
}

/// What a hart has done with its time (SYS_HARTINFO).
#[derive(Clone, Copy)]
#[cfg_attr(test, derive(Debug))]
pub struct HartInfo {
    /// The clock, both its words, as the kernel read the rest.
    pub time: DWord,
    /// The clock, both its words, when the kernel started it.
    pub started: DWord,
    /// Ticks it has run processes in user mode.
    pub user: i64,
    /// Ticks it has waited for work; the rest since `started` it spent
    /// in the kernel.
    pub idle: i64,
}

/// Hart `hart`, -HART_MAX to HART_MAX; None if it is not present.
pub fn hart(hart: i32) -> Option<HartInfo> {
    let w: Words<{ sys::HARTINFO as usize + 4 }> = Words::new();
    if sys::call(sys::SYS_HARTINFO, &[hart, w.ptr() as i32]) < 0 {
        return None;
    }
    Some(HartInfo {
        time: w.time_w(index::HI_TIME, index::HI_TIMEH),
        started: w.time_w(index::HI_STARTED, index::HI_STARTEDH),
        user: w.word_i64(sys::HI_USER),
        idle: w.word_i64(sys::HI_IDLE),
    })
}

/// Read the kernel's log (SYS_LOG) into `buf` from the `from`th code
/// point it ever printed (the oldest it keeps, if that one is gone):
/// how many it gave, 0 once it has given all, and where the next read
/// starts.
pub fn read_log(buf: &mut [u8], from: i32) -> io::Result<(usize, i32)> {
    let n = sys::check(sys::call(
        sys::SYS_LOG,
        &[buf.as_mut_ptr() as i32, buf.len() as i32, from],
    ))?;
    Ok((n as usize, sys::more(0)))
}

/// The whole log the kernel keeps: its last `sys::LOG_SIZE` code points.
pub fn log() -> io::Result<Vec<u8>> {
    let mut all = Vec::new();
    let mut buf = [0u8; 243];
    let mut from = 0;
    loop {
        let (n, next) = read_log(&mut buf, from)?;
        if n == 0 {
            return Ok(all);
        }
        all.extend_from_slice(&buf[..n]);
        from = next;
    }
}

// --- words (#221) -------------------------------------------------------------
//
// The `_w` forms take and give trynum's types. They sit beside the forms
// above, whose bodies stay as they are until #223, so a program that
// uses none of them carries none of them. A clock reading is a double
// word; a count of ticks, a word, as the kernel keeps it.

impl SysInfo {
    /// `time` as a double word.
    pub fn time_w(&self) -> DWord {
        self.words.time_w(index::SI_TIME, index::SI_TIMEH)
    }

    pub fn timer_interrupts_w(&self) -> Word {
        self.words.word_w(index::SI_TICKS)
    }

    pub fn pages_w(&self) -> Word {
        self.words.word_w(index::SI_PAGES)
    }

    pub fn free_pages_w(&self) -> Word {
        self.words.word_w(index::SI_FREE)
    }

    pub fn slots_w(&self) -> Word {
        self.words.word_w(index::SI_NPROC)
    }

    pub fn processes_w(&self) -> Word {
        self.words.word_w(index::SI_PROCS)
    }

    pub fn harts_w(&self) -> Word {
        self.words.word_w(index::SI_HARTS)
    }

    pub fn booted_w(&self) -> Word {
        self.words.word_w(index::SI_BOOTED)
    }

    pub fn load_w(&self) -> [Word; 3] {
        [index::SI_LOAD1, index::SI_LOAD5, index::SI_LOAD15].map(|at| self.words.word_w(at))
    }
}

impl ProcInfo {
    pub fn parent_w(&self) -> Option<Word> {
        self.parent.map(|p| Word::new(p.into()))
    }

    pub fn pages_w(&self) -> Word {
        Word::new(self.pages.into())
    }

    /// A count of ticks, as the kernel keeps it in a word; MAX for a
    /// field set past one by hand. So are `HartInfo`'s.
    pub fn cpu_w(&self) -> Word {
        Word::from_i64(self.cpu).unwrap_or(Word::MAX)
    }
}

/// `process` with a word: None for a number no slot has, past an i32
/// or negative too, rather than the slot it would be cut to.
pub fn process_w(pid: Word) -> Option<ProcInfo> {
    // `process` passes its number on as an i32, as `cred_w`'s.
    process(pid.to_i32()?.try_into().ok()?)
}

/// `processes` with words.
pub fn processes_w() -> impl Iterator<Item = (Word, ProcInfo)> {
    processes().map(|(pid, p)| (Word::new(pid.into()), p))
}

impl HartInfo {
    /// The same as `time`.
    pub fn time_w(&self) -> DWord {
        self.time
    }

    /// The same as `started`.
    pub fn started_w(&self) -> DWord {
        self.started
    }

    pub fn user_w(&self) -> Word {
        Word::from_i64(self.user).unwrap_or(Word::MAX)
    }

    pub fn idle_w(&self) -> Word {
        Word::from_i64(self.idle).unwrap_or(Word::MAX)
    }
}

/// `hart` with a word: None past an i32 too.
pub fn hart_w(h: Word) -> Option<HartInfo> {
    hart(h.to_i32()?)
}

/// `read_log` with words. A `from` past an i32 is E_INVAL, as the start
/// code cannot take it.
pub fn read_log_w(buf: &mut [u8], from: Word) -> io::Result<(usize, Word)> {
    let from = from.to_i32().ok_or(io::Error::from_raw_w(sys::word::E_INVAL))?;
    read_log(buf, from).map(|(n, next)| (n, Word::new(next.into())))
}
