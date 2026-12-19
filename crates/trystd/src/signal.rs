//! Signals, as POSIX has them (docs/kernel.md, Signals): `signal` sets
//! what a signal does to this process, `kill` sends one, `block` and
//! `unblock` change which ones the calling thread holds off, and
//! `alarm` sends SIGALRM after a time.
//!
//! ```ignore
//! static STOP: AtomicBool = AtomicBool::new(false);
//! fn on_int(_: Word) {
//!     STOP.store(true, Ordering::Relaxed);
//! }
//! signal::signal(sys::word::SIGINT, signal::Handler::Catch(on_int))?;
//! while !STOP.load(Ordering::Relaxed) { /* work */ }
//! ```
//!
//! A handler runs on the stack of whichever thread does not block the
//! signal, between two instructions of whatever that thread was doing,
//! so keep it to what is safe there: set an atomic, call `process::exit`.
//! Printing or allocating from a handler can wait forever on a lock the
//! interrupted code holds. A system call the signal cut short goes again
//! after the handler, as with SA_RESTART: trystd never shows E_INTR.
//!
//! SIGSTOP, and by default SIGTSTP (Ctrl-Z), SIGTTIN and SIGTTOU, stop
//! the process until SIGCONT; `kill_group` signals a process group, as
//! the shell does a job (`process::set_group`).
//!
//! Where trylobite differs: a fault is
//! not a signal (it ends the process, and its parent's wait says so),
//! but for SIGFPE, a division by zero, which a handler may catch in the
//! thread that divided; at its default, ignored or blocked, it is a
//! fault. Rust checks a divisor before it divides, so only `Word`'s
//! `wrapping_div` and `wrapping_rem` reach it. A SIGFPE handler that
//! returns runs the division again: it should end the process; `trap`
//! tells it the cause and the instruction word. And
//! `kill` reaches a whole process, never one of its threads alone.
//! A child started with `process::Command` keeps the signals this
//! process ignores and blocks, and its other signals do their default,
//! as across Unix's fork and exec.

use core::sync::atomic::{AtomicUsize, Ordering};

use trynum::{DWord, Word};

use crate::io;
use crate::sys::{self, word};

pub use crate::sys::{
    NSIG, SIGALRM, SIGCHLD, SIGCONT, SIGFPE, SIGHUP, SIGINT, SIGKILL, SIGPIPE, SIGQUIT, SIGSTOP,
    SIGTERM, SIGTSTP, SIGTTIN, SIGTTOU, SIGUSR1, SIGUSR2,
};

/// What a signal does.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub enum Handler {
    /// Its default: end the process, stop it (SIGSTOP, SIGTSTP, SIGTTIN,
    /// SIGTTOU), or nothing (SIGCHLD, SIGCONT).
    Default,
    /// Nothing: it is thrown away.
    Ignore,
    /// Run this function with the signal's number.
    Catch(fn(Word)),
}

/// The trap behind the signal a handler runs for, as the kernel's frame
/// keeps it (docs/kernel.md, Signals): the cause (detrytus isa.md 8.5:
/// 10 for SIGFPE's division by zero) and `tval`, the instruction word for
/// an illegal instruction or a division (causes 1 and 10), else the
/// address that failed.
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct Trap {
    pub cause: Word,
    pub tval: Word,
}

/// The frame of the handler each thread is running, by thread number;
/// 0 outside a handler. A nested handler's frame stands for the outer's
/// until it ends.
static FRAMES: [AtomicUsize; sys::index::NPROC] =
    [const { AtomicUsize::new(0) }; sys::index::NPROC];

/// This thread's slot in FRAMES.
fn frame_slot() -> Option<&'static AtomicUsize> {
    crate::thread::current_id().to_usize().and_then(|t| FRAMES.get(t))
}

/// Called in a handler: the trap the signal comes from, for a fault
/// such as SIGFPE; None for a signal sent (kill, raise, an alarm) and
/// outside a handler.
pub fn trap() -> Option<Trap> {
    let frame = frame_slot()?.load(Ordering::SeqCst);
    if frame == 0 {
        return None;
    }
    let cause = sys::word_at(frame + sys::index::SF_CAUSE);
    let tval = sys::word_at(frame + sys::index::SF_TVAL);
    if cause == Word::ZERO { None } else { Some(Trap { cause, tval }) }
}

/// Each signal's handler while it is caught, as a function address; 0
/// for none.
static HANDLERS: [AtomicUsize; NSIG as usize] = [const { AtomicUsize::new(0) }; NSIG as usize];

/// Every signal's name, by number, as `kill -l` lists them.
pub const NAMES: [(Word, &str); 16] = [
    (word::SIGHUP, "HUP"),
    (word::SIGINT, "INT"),
    (word::SIGQUIT, "QUIT"),
    (word::SIGFPE, "FPE"),
    (word::SIGKILL, "KILL"),
    (word::SIGUSR1, "USR1"),
    (word::SIGUSR2, "USR2"),
    (word::SIGPIPE, "PIPE"),
    (word::SIGALRM, "ALRM"),
    (word::SIGTERM, "TERM"),
    (word::SIGCHLD, "CHLD"),
    (word::SIGCONT, "CONT"),
    (word::SIGSTOP, "STOP"),
    (word::SIGTSTP, "TSTP"),
    (word::SIGTTIN, "TTIN"),
    (word::SIGTTOU, "TTOU"),
];

/// The signal a name gives, with or without "SIG", in any case: "INT",
/// "sigterm".
pub fn by_name(name: &str) -> Option<Word> {
    let n = name.as_bytes();
    let n = if n.len() > 3 && n[..3].eq_ignore_ascii_case(b"SIG") { &n[3..] } else { n };
    NAMES
        .iter()
        .find(|(_, s)| s.as_bytes().eq_ignore_ascii_case(n))
        .map(|&(sig, _)| sig)
}

/// The name of signal `sig`, without "SIG", if it has one.
pub fn name(sig: Word) -> Option<&'static str> {
    NAMES.iter().find(|&&(s, _)| s == sig).map(|&(_, n)| n)
}

/// Make `sig` do what `handler` says from now on: the handler it had.
/// SIGKILL and SIGSTOP can only have their default. A signal outside 1
/// to NSIG - 1 is E_INVAL.
pub fn signal(sig: Word, handler: Handler) -> io::Result<Handler> {
    let Some(at) = sig.to_usize().filter(|s| (1..NSIG as usize).contains(s)) else {
        return Err(io::Error::from_raw(word::E_INVAL));
    };
    let slot = &HANDLERS[at];
    let (action, f) = match handler {
        Handler::Default => (word::SIG_DFL, 0),
        Handler::Ignore => (word::SIG_IGN, 0),
        Handler::Catch(f) => (word::SIG_CATCH, f as usize),
    };
    // In place before the kernel can run it.
    let old_f = if f != 0 { slot.swap(f, Ordering::SeqCst) } else { slot.load(Ordering::SeqCst) };
    let was = sys::call(word::SYS_SIGACTION, &[sig, action, sys::len(entry as usize)]);
    if was < Word::ZERO {
        slot.store(old_f, Ordering::SeqCst);
        return Err(io::Error::from_raw(was));
    }
    if f == 0 {
        slot.store(0, Ordering::SeqCst);
    }
    Ok(if was == word::SIG_IGN {
        Handler::Ignore
    } else if was == word::SIG_CATCH && old_f != 0 {
        // SAFETY: a slot holds 0 or a fn(Word)'s address, stored above
        // from Handler::Catch, and this one is not 0.
        Handler::Catch(unsafe { core::mem::transmute::<usize, fn(Word)>(old_f) })
    } else {
        Handler::Default
    })
}

unsafe extern "C" {
    /// lib/rust-start.s: `run(sig, frame)` with tp at six words of its own.
    fn signal_words(sig: i32, frame: usize, run: extern "C" fn(i32, usize) -> !) -> !;
}

/// Where every caught signal starts (SYS_SIGACTION's entry): a0 is the
/// signal and a1 the frame the kernel pushed, below the interrupted sp.
/// The handler gets words of its own for its calls: the thread's still
/// hold the call the signal cut short, which goes again (#241).
extern "C" fn entry(sig: i32, frame: usize) -> ! {
    // Not an assembly-only entry that jumps to `run` by name: detrytus
    // ll keeps only what `main` reaches, and `run` is reached only
    // through the address passed here.
    // SAFETY: signal_words moves sp and tp down within this stack and
    // jumps to `run`, which never returns; sigreturn restores both.
    unsafe { signal_words(sig, frame, run) }
}

/// The handler, then back through sigreturn.
extern "C" fn run(sig: i32, frame: usize) -> ! {
    let f = HANDLERS.get(sig as usize).map_or(0, |s| s.load(Ordering::SeqCst));
    if f != 0 {
        // SAFETY: as in `signal`: a slot that is not 0 holds a fn(Word).
        let f = unsafe { core::mem::transmute::<usize, fn(Word)>(f) };
        let slot = frame_slot();
        let outer = slot.map_or(0, |s| s.swap(frame, Ordering::SeqCst));
        f(sys::from_i32(sig));
        if let Some(s) = slot {
            s.store(outer, Ordering::SeqCst);
        }
    }
    sys::call(word::SYS_SIGRETURN, &[sys::len(frame)]);
    trysys::exit(word::E_FAULT) // a frame it cannot go back through
}

/// Send signal `sig` to process `pid`, any but init (kill(pid,
/// KILL_ANY, sig)); signal 0 only checks it is there. Ok(true) if the
/// process will end, Ok(false) if it goes on (or stops). A process
/// past an i32 is E_NOPROC and a signal past one E_INVAL.
pub fn kill(pid: Word, sig: Word) -> io::Result<bool> {
    if pid.to_i32().is_none() {
        return Err(io::Error::from_raw(word::E_NOPROC));
    }
    let sig = small_signal(sig)?;
    let r = sys::check(sys::call(word::SYS_KILL, &[pid, word::KILL_ANY, sig]))?;
    Ok(r == Word::ZERO)
}

/// `sig` if an i32 holds it, E_INVAL if not, rather than the signal it
/// would be cut to.
fn small_signal(sig: Word) -> io::Result<Word> {
    sig.to_i32().map(|_| sig).ok_or(io::Error::from_raw(word::E_INVAL))
}

/// What signalling a group did (`kill_group`).
#[derive(Clone, Copy, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub enum Sent {
    /// Each process of it will end.
    Ended,
    /// One goes on: it caught, ignored or blocked the signal.
    Caught,
    /// One stopped.
    Stopped,
}

/// Send signal `sig` to each process of group `pgrp` that this process
/// started, or that those started (killpg(pgrp, FOR_SELF, sig)): how
/// it went, or E_NOPROC when there is no such process. A group below 0
/// or past an i32 is E_NOPROC, as for `process::group`, and a signal
/// past one E_INVAL.
pub fn kill_group(pgrp: Word, sig: Word) -> io::Result<Sent> {
    crate::process::process_number(pgrp)?;
    let sig = small_signal(sig)?;
    let r = sys::check(sys::call(word::SYS_KILLPG, &[pgrp, word::FOR_SELF, sig]))?;
    Ok(if r == word::KILL_STOPPED {
        Sent::Stopped
    } else if r == word::KILL_CAUGHT {
        Sent::Caught
    } else {
        Sent::Ended
    })
}

/// Send signal `sig` to this process.
pub fn raise(sig: Word) -> io::Result<()> {
    let sig = small_signal(sig)?;
    kill(sys::call(word::SYS_GETPID, &[]), sig).map(|_| ())
}

/// A set of signals.
#[derive(Clone, Copy, Default, PartialEq, Eq)]
#[cfg_attr(test, derive(Debug))]
pub struct SigSet(i32);

impl SigSet {
    /// No signals.
    pub const fn empty() -> SigSet {
        SigSet(0)
    }

    /// Every signal (the kernel leaves SIGKILL out of a mask).
    pub const fn all() -> SigSet {
        SigSet(((1i64 << NSIG) - 2) as i32)
    }

    // A signal outside 0..NSIG is in no set, rather than the one its
    // shift would wrap to (33 to 1, SIGHUP).

    /// The set of `sigs`.
    pub fn of(sigs: &[Word]) -> SigSet {
        sigs.iter().fold(SigSet::empty(), |s, &sig| s.with(sig))
    }

    /// This set and `sig`.
    pub fn with(self, sig: Word) -> SigSet {
        SigSet(self.0 | bit(sig))
    }

    /// This set without `sig`.
    pub fn without(self, sig: Word) -> SigSet {
        SigSet(self.0 & !bit(sig))
    }

    /// Whether it holds `sig`.
    pub fn contains(self, sig: Word) -> bool {
        self.0 & bit(sig) != 0
    }
}

/// Signal `sig`'s bit in a set, 0 for one outside 0..NSIG.
fn bit(sig: Word) -> i32 {
    sig.to_i32().filter(|s| (0..NSIG).contains(s)).map_or(0, |s| 1 << s)
}

fn mask(how: Word, set: SigSet) -> io::Result<SigSet> {
    let was = sys::check(sys::call(word::SYS_SIGMASK, &[how, sys::from_i32(set.0)]))?;
    Ok(SigSet(was.to_i32().unwrap_or(0)))
}

/// Hold off the signals of `set` in the calling thread, as well as
/// those it holds off already: they wait until it lets them in, or
/// another thread takes them. The set it had.
pub fn block(set: SigSet) -> io::Result<SigSet> {
    mask(word::SIG_BLOCK, set)
}

/// Let the signals of `set` in again; one waiting is taken before this
/// returns. The set it had.
pub fn unblock(set: SigSet) -> io::Result<SigSet> {
    mask(word::SIG_UNBLOCK, set)
}

/// Make the calling thread's blocked set `set`: the set it had.
pub fn set_mask(set: SigSet) -> io::Result<SigSet> {
    mask(word::SIG_SETMASK, set)
}

/// The calling thread's blocked set.
pub fn blocked() -> SigSet {
    mask(word::SIG_BLOCK, SigSet::empty()).unwrap_or_default()
}

/// Send this process SIGALRM in `ticks` ticks of the time CSR
/// (`time::Duration`'s clock); a later alarm replaces this one. A time
/// no u32 holds is E_INVAL, rather than the one it would be cut to (2^32
/// to 0: at once).
pub fn alarm(ticks: Word) -> io::Result<()> {
    if ticks.to_u32().is_none() {
        return Err(io::Error::from_raw(word::E_INVAL));
    }
    let (high, low) = (sys::ticks() + DWord::from(ticks)).words();
    sys::call(word::SYS_ALARM, &[low, high, word::ALARM_SIGNAL]);
    Ok(())
}

/// Cancel the alarm, if one is set.
pub fn cancel_alarm() {
    sys::call(word::SYS_ALARM, &[word::NO_ALARM, Word::ZERO, word::ALARM_SIGNAL]);
}
